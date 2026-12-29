import Observation
import SwiftUI

/// Reasons why the toast stack's timers and deferred insertions are currently paused.
struct ToastInteractionReasons: OptionSet, Sendable {
  let rawValue: Int

  static let hovered = ToastInteractionReasons(rawValue: 1 << 0)
  static let expanded = ToastInteractionReasons(rawValue: 1 << 1)
  static let focused = ToastInteractionReasons(rawValue: 1 << 2)
  static let dragging = ToastInteractionReasons(rawValue: 1 << 3)
  static let windowInactive = ToastInteractionReasons(rawValue: 1 << 4)

  /// Reasons where the user is actively interacting with cards and action targets must stay stationary.
  var defersInsertion: Bool {
    !intersection([.hovered, .expanded, .focused, .dragging]).isEmpty
  }

  /// Any active reason pauses expiration timers for the entire visible stack.
  var pausesTimers: Bool {
    !isEmpty
  }
}

/// Window-scoped feedback coordinator shared across Haru Tasks, Notes, and Journal.
/// Manages the collapsible toast stack, bounded pending queue, in-place progress morphs,
/// feature-scoped contextual notices, passive status indicators, and native modal alerts.
@Observable @MainActor final class FeedbackCenter {
  /// Visible stack of up to 3 cards. Index 0 is the front (newest) card.
  private(set) var visibleToasts: [ToastModel] = []
  /// Number of queued + deferred messages waiting behind the visible stack.
  private(set) var pendingToastCount: Int = 0
  /// Whether the stack is currently expanded into individually actionable cards.
  var isExpanded: Bool = false {
    didSet {
      guard isExpanded != oldValue else { return }
      setInteraction(.expanded, active: isExpanded)
    }
  }

  /// Feature-scoped persistent contextual notices (e.g. Focus notifications disabled, sync conflicts).
  private(set) var notices: [FeedbackFeature: FeedbackItem] = [:]
  /// Passive background status indicator.
  private(set) var status: FeedbackStatus = .idle
  /// Native modal alert for irreversible or genuinely blocking conditions.
  var activeAlert: FeedbackAlert?
  /// Callback invoked when the user dismisses an error toast so the model can clear its transient error string.
  var onErrorDismissed: (() -> Void)?

  private var queue: ToastQueue
  private let lifetime: ToastLifetimeController
  private let clock = ContinuousClock()
  private var interactionReasons: ToastInteractionReasons = []
  private var progressHandles: [String: ToastHandle] = [:]
  /// Exposed for unit tests to disable AccessibilityNotification posting in headless runners.
  var announcementsEnabled: Bool = true

  init(
    maxVisible: Int = ToastQueue.defaultMaxVisible,
    maxPending: Int = ToastQueue.defaultMaxPending,
    aggregationWindow: Duration = ToastQueue.defaultAggregationWindow,
    staleRoutineAge: Duration = ToastQueue.defaultStaleRoutineAge
  ) {
    self.queue = ToastQueue(
      maxVisible: maxVisible,
      maxPending: maxPending,
      aggregationWindow: aggregationWindow,
      staleRoutineAge: staleRoutineAge
    )
    self.lifetime = ToastLifetimeController()
    self.lifetime.onExpire = { [weak self] id in
      self?.handleExpiration(id: id)
    }
  }

  // MARK: - Concise Public Toast API

  /// Presents a success confirmation toast, optionally with an Undo action.
  @discardableResult
  func success(
    _ title: String,
    description: String? = nil,
    undo: (@MainActor () -> Void)? = nil,
    action: FeedbackAction? = nil,
    dedupeKey: String? = nil,
    aggregation: ToastAggregation? = nil,
    now: ContinuousClock.Instant? = nil
  ) -> UUID {
    let resolvedAction =
      action ?? undo.map { FeedbackAction(id: "undo", title: "Undo", handler: $0) }
    let toast = ToastModel(
      dedupeKey: dedupeKey ?? "success.\(title)",
      severity: .success,
      priority: .normal,
      lifetime: resolvedAction != nil ? .undoable : .confirmation,
      symbol: "checkmark.circle.fill",
      title: title,
      description: description,
      action: resolvedAction,
      aggregation: aggregation,
      now: now ?? clock.now
    )
    enqueueToast(toast, now: now)
    return toast.id
  }

  /// Presents a brief informational toast (3s default lifetime).
  @discardableResult
  func info(
    _ title: String,
    description: String? = nil,
    action: FeedbackAction? = nil,
    dedupeKey: String? = nil,
    now: ContinuousClock.Instant? = nil
  ) -> UUID {
    let toast = ToastModel(
      dedupeKey: dedupeKey ?? "info.\(title)",
      severity: .info,
      priority: .routine,
      lifetime: .information,
      symbol: "info.circle",
      title: title,
      description: description,
      action: action,
      consolidateDuplicates: true,
      now: now ?? clock.now
    )
    enqueueToast(toast, now: now)
    return toast.id
  }

  /// Presents a warning toast.
  @discardableResult
  func warning(
    _ title: String,
    description: String? = nil,
    action: FeedbackAction? = nil,
    lifetime: FeedbackLifetime = .confirmation,
    dedupeKey: String? = nil,
    now: ContinuousClock.Instant? = nil
  ) -> UUID {
    let toast = ToastModel(
      dedupeKey: dedupeKey ?? "warning.\(title)",
      severity: .warning,
      priority: .important,
      lifetime: lifetime,
      symbol: "exclamationmark.triangle",
      title: title,
      description: description,
      action: action,
      consolidateDuplicates: true,
      now: now ?? clock.now
    )
    enqueueToast(toast, now: now)
    return toast.id
  }

  /// Presents a persistent actionable error toast that consolidates duplicates and never gets evicted by routine messages.
  @discardableResult
  func error(
    _ title: String,
    description: String? = nil,
    retry: (@MainActor () -> Void)? = nil,
    action: FeedbackAction? = nil,
    dedupeKey: String? = nil,
    now: ContinuousClock.Instant? = nil
  ) -> UUID {
    let resolvedAction =
      action ?? retry.map { FeedbackAction(id: "retry", title: "Retry", handler: $0) }
    let toast = ToastModel(
      dedupeKey: dedupeKey ?? "error.\(title)",
      severity: .error,
      priority: .critical,
      lifetime: .persistent,
      symbol: "exclamationmark.circle",
      title: title,
      description: description,
      action: resolvedAction,
      consolidateDuplicates: true,
      isError: true,
      now: now ?? clock.now
    )
    enqueueToast(toast, now: now)
    return toast.id
  }

  /// Presents a persistent progress toast and returns a handle to morph it in place as the operation progresses and completes.
  func progress(
    _ title: String,
    description: String? = nil,
    cancel: (@MainActor () -> Void)? = nil,
    now: ContinuousClock.Instant? = nil
  ) -> ToastHandle {
    let action = cancel.map {
      FeedbackAction(id: "cancel", title: "Cancel", role: .cancel, handler: $0)
    }
    let toast = ToastModel(
      dedupeKey: "progress.\(UUID().uuidString)",
      severity: .info,
      priority: .important,
      lifetime: .persistent,
      symbol: "arrow.triangle.2.circlepath",
      title: title,
      description: description,
      progress: .indeterminate,
      action: action,
      dismissible: cancel == nil,
      now: now ?? clock.now
    )
    enqueueToast(toast, now: now)
    return ToastHandle(id: toast.id, center: self)
  }

  // MARK: - Semantic Event Pipeline

  /// Emits a domain-level semantic event into the feedback pipeline.
  func post(_ event: FeedbackEvent, now: ContinuousClock.Instant? = nil) {
    switch event {
    case .notificationsAllowed(let feature):
      clearNotice(for: feature)
      return

    case .syncConflictResolved:
      clearNotice(for: .sync)
      return

    case .statusChanged(let newStatus):
      if status != newStatus {
        status = newStatus
      }
      return

    case .encryptionKeyUnavailable(let title, let detail, let action):
      activeAlert = FeedbackAlert(
        title: title,
        message: detail,
        primaryAction: action ?? FeedbackAction(title: "OK") {},
        cancelTitle: "Cancel"
      )
      return

    case .confirmDestructive(let title, let detail, let confirmTitle, let onConfirm):
      activeAlert = FeedbackAlert(
        title: title,
        message: detail,
        primaryAction: FeedbackAction(title: confirmTitle, role: .destructive, handler: onConfirm),
        cancelTitle: "Cancel"
      )
      return

    case .progressStarted(let id, let title):
      if let existing = progressHandles[id] {
        existing.update(title: title)
      } else {
        progressHandles[id] = progress(title, now: now)
      }
      return

    case .progressFinished(let id):
      if let handle = progressHandles.removeValue(forKey: id) {
        handle.dismiss()
      }
      return

    default:
      break
    }

    guard let item = FeedbackPolicy.resolve(event) else { return }
    present(item, now: now)
  }

  /// Presents a pre-resolved feedback item according to its presentation mechanism.
  func present(_ item: FeedbackItem, now: ContinuousClock.Instant? = nil) {
    switch item.presentation {
    case .none, .statusIndicator, .nativeAlert, .progress:
      return

    case .contextualNotice:
      guard case .feature(let feature) = item.scope else { return }
      let previous = notices[feature]
      notices[feature] = item
      if previous?.dedupeKey != item.dedupeKey || previous?.title != item.title {
        announce(item.announcement)
      }

    case .actionableError, .toast:
      let toast = ToastModel(from: item, now: now ?? clock.now)
      enqueueToast(toast, now: now)
    }
  }

  // MARK: - Notices

  func notice(for feature: FeedbackFeature) -> FeedbackItem? {
    notices[feature]
  }

  func clearNotice(for feature: FeedbackFeature) {
    notices.removeValue(forKey: feature)
  }

  // MARK: - Stack Actions & Dismissal

  /// Dismisses a specific toast (or the front-most toast if `id` is nil).
  /// Dismissing a toast never cancels an operation or resolves its underlying error.
  func dismissToast(id: UUID? = nil, now: ContinuousClock.Instant? = nil) {
    let targetID = id ?? visibleToasts.first?.id
    guard let targetID else { return }
    let current = now ?? clock.now
    lifetime.cancel(id: targetID)
    let result = queue.dismiss(
      id: targetID,
      now: current,
      isInteracting: interactionReasons.defersInsertion
    )
    syncPublishedState()
    for promoted in result.promoted {
      lifetime.start(id: promoted.id, lifetime: promoted.lifetime, now: current)
    }
    if result.removed?.isError == true {
      onErrorDismissed?()
    }
    if visibleToasts.count <= 1 && isExpanded {
      isExpanded = false
    }
  }

  /// Dismisses every toast in the visible stack and pending queue.
  func dismissAllToasts() {
    let hadError = visibleToasts.contains(where: \.isError)
    lifetime.cancelAll()
    _ = queue.dismissAll()
    progressHandles.removeAll()
    syncPublishedState()
    if isExpanded {
      isExpanded = false
    }
    if hadError {
      onErrorDismissed?()
    }
  }

  /// Clears active error toasts (e.g. when the underlying error state resolves).
  func clearError(now: ContinuousClock.Instant? = nil) {
    let current = now ?? clock.now
    let result = queue.removeErrors(
      now: current,
      isInteracting: interactionReasons.defersInsertion
    )
    for id in result.removedIDs {
      lifetime.cancel(id: id)
    }
    syncPublishedState()
    for promoted in result.promoted {
      lifetime.start(id: promoted.id, lifetime: promoted.lifetime, now: current)
    }
  }

  /// Executes the action associated with an exact toast.
  /// Transient non-progress toasts dismiss automatically when their action is invoked.
  func performAction(_ action: FeedbackAction, for toast: ToastModel) {
    if !toast.isError && toast.progress == nil {
      dismissToast(id: toast.id)
    }
    action.handler()
  }

  // MARK: - In-Place Morphing

  func morphToast(
    id: UUID,
    announceChange: Bool = false,
    restartTimer: Bool = false,
    now: ContinuousClock.Instant? = nil,
    _ mutate: (inout ToastModel) -> Void
  ) {
    let current = now ?? clock.now
    guard let result = queue.update(id: id, now: current, mutate) else { return }
    syncPublishedState()
    if result.isVisible && restartTimer {
      lifetime.start(id: result.toast.id, lifetime: result.toast.lifetime, now: current)
    }
    if announceChange {
      announce(result.toast.announcement)
    }
  }

  // MARK: - Interaction & Lifecycle State

  /// Updates a specific interaction reason (hover, expand, focus, drag, windowInactive).
  /// Pauses all visible timers while any reason is active, and flushes deferred insertions once interaction ends.
  func setInteraction(
    _ reason: ToastInteractionReasons,
    active: Bool,
    now: ContinuousClock.Instant? = nil
  ) {
    let current = now ?? clock.now
    let wasDeferring = interactionReasons.defersInsertion

    if active {
      interactionReasons.insert(reason)
    } else {
      interactionReasons.remove(reason)
    }

    lifetime.setPaused(interactionReasons.pausesTimers, now: current)

    // When active user interaction ends, flush any deferred toasts into the visible stack.
    if wasDeferring && !interactionReasons.defersInsertion {
      let flushed = queue.flushDeferred(now: current)
      syncPublishedState()
      for id in flushed.demoted {
        lifetime.cancel(id: id)
      }
      for toast in flushed.becameVisible {
        lifetime.start(id: toast.id, lifetime: toast.lifetime, now: current)
      }
    }
  }

  /// Exposes timer status for unit testing.
  func hasActiveTimer(for id: UUID) -> Bool {
    lifetime.hasTimer(for: id)
  }

  var isTimersPaused: Bool {
    lifetime.isPaused
  }

  // MARK: - Private Helpers

  private func enqueueToast(_ toast: ToastModel, now: ContinuousClock.Instant?) {
    let current = now ?? clock.now
    let result = queue.enqueue(
      toast,
      now: current,
      isInteracting: interactionReasons.defersInsertion
    )
    syncPublishedState()

    for demotedID in result.demotedFromVisible {
      lifetime.cancel(id: demotedID)
    }
    for becameVisible in result.becameVisible {
      lifetime.start(id: becameVisible.id, lifetime: becameVisible.lifetime, now: current)
    }
    if let updated = result.updatedInPlace, visibleToasts.contains(where: { $0.id == updated.id }) {
      // Refresh timer on aggregated/consolidated visible toast so user has time to read & Undo.
      lifetime.start(id: updated.id, lifetime: updated.lifetime, now: current)
    }
    if let toAnnounce = result.shouldAnnounce {
      announce(toAnnounce.announcement)
    }
  }

  private func handleExpiration(id: UUID) {
    let current = clock.now
    let result = queue.dismiss(
      id: id,
      now: current,
      isInteracting: interactionReasons.defersInsertion
    )
    syncPublishedState()
    for promoted in result.promoted {
      lifetime.start(id: promoted.id, lifetime: promoted.lifetime, now: current)
    }
    if visibleToasts.count <= 1 && isExpanded {
      isExpanded = false
    }
  }

  private func syncPublishedState() {
    visibleToasts = queue.visible
    pendingToastCount = queue.pendingCount
  }

  private func announce(_ text: String) {
    guard announcementsEnabled, !text.isEmpty else { return }
    AccessibilityNotification.Announcement(text).post()
  }
}
