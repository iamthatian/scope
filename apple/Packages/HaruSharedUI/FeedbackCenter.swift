import Accessibility
import Foundation
import Observation

/// Reasons why active toast expiration timers are currently paused.
struct ToastInteractionReasons: OptionSet, Sendable {
  let rawValue: Int

  static let hovered = ToastInteractionReasons(rawValue: 1 << 0)
  static let focused = ToastInteractionReasons(rawValue: 1 << 1)
  static let windowInactive = ToastInteractionReasons(rawValue: 1 << 2)

  /// Reasons where the user is actively interacting with a toast so action targets stay stationary.
  var defersReplacement: Bool {
    !intersection([.hovered, .focused]).isEmpty
  }

  /// Any active reason pauses expiration timers.
  var pausesTimers: Bool {
    !isEmpty
  }
}

/// Window-scoped feedback coordinator shared across Haru Tasks, Notes, and Journal.
/// Owns:
/// - At most one transient toast (`transient`) — new transient feedback replaces the previous one.
/// - Independent operation-scoped progress and recoverable errors (`operations`), keyed by operation ID
///   so routine feedback can never evict an ongoing operation or failure.
/// - Feature-scoped contextual notices (`notices`).
/// - Passive background status (`status`).
/// - Native modal alerts (`activeAlert`) and decision confirmations (`confirmation`).
@Observable @MainActor final class FeedbackCenter {
  /// The single active transient toast (informational or undoable).
  private(set) var transient: ToastModel?
  /// Operation-scoped persistent feedback (progress and recoverable errors), keyed by operation ID.
  private(set) var operations: [String: ToastModel] = [:]
  private var operationOrder: [String] = []
  /// Persistent non-toast feedback: contextual notices, inline validation, and synchronization status.
  private(set) var persistentItems: [FeedbackItem] = []
  /// Feature-scoped contextual notices (e.g. Focus notifications disabled, sync conflicts).
  var notices: [FeedbackFeature: FeedbackItem] {
    var result: [FeedbackFeature: FeedbackItem] = [:]
    for item in persistentItems {
      if case .feature(let feature) = item.scope {
        result[feature] = item
      }
    }
    return result
  }
  /// Passive background status indicator.
  private(set) var status: FeedbackStatus = .idle
  /// Native modal alert for irreversible or genuinely blocking conditions.
  var activeAlert: FeedbackAlert?
  /// Interactive confirmation prompt (e.g. completing or deleting a parent task with subtasks).
  var confirmation: FeedbackConfirmation?

  private let lifetime: ToastLifetimeController
  private let clock = ContinuousClock()
  private var interactionReasons: ToastInteractionReasons = []
  private var deferredTransient: ToastModel?
  private var progressHandles: [String: ToastHandle] = [:]
  private weak var activeWindowCenter: FeedbackCenter?
  /// Exposed for unit tests to disable AccessibilityNotification posting in headless runners.
  var announcementsEnabled: Bool = true

  /// Routes feedback emitted on this shared center to an initiating secondary window's center
  /// while that window is active/key.
  func setActiveWindowCenter(_ center: FeedbackCenter) {
    guard center !== self else { return }
    activeWindowCenter = center
  }

  /// Clears secondary-window routing when that window resigns key or closes.
  func clearActiveWindowCenter(_ center: FeedbackCenter) {
    if activeWindowCenter === center {
      activeWindowCenter = nil
    }
  }

  init() {
    self.lifetime = ToastLifetimeController()
    self.lifetime.onExpire = { [weak self] id in
      self?.handleExpiration(id: id)
    }
  }

  /// Ordered list of active operation-scoped toasts (progress & recoverable errors).
  var activeOperations: [ToastModel] {
    operationOrder.compactMap { operations[$0] }
  }

  /// All currently displayed toasts: independent active operations plus the single transient toast.
  var displayedToasts: [ToastModel] {
    var result = activeOperations
    if let transient {
      result.append(transient)
    }
    return result
  }

  // MARK: - Concise Public Toast API

  /// Presents a transient success confirmation toast, optionally with an Undo action.
  @discardableResult
  func success(
    _ title: String,
    description: String? = nil,
    undo: (@MainActor () -> Void)? = nil,
    receipt: UndoReceipt? = nil,
    action: FeedbackAction? = nil,
    dedupeKey: String? = nil,
    now: ContinuousClock.Instant? = nil
  ) -> UUID {
    let resolvedAction =
      action ?? undo.map { FeedbackAction(id: "undo", title: "Undo", handler: $0) }
    let toast = ToastModel(
      dedupeKey: dedupeKey ?? "success.\(title)",
      severity: .success,
      lifetime: resolvedAction != nil ? .undoable : .confirmation,
      symbol: "checkmark.circle.fill",
      title: title,
      description: description,
      action: resolvedAction,
      undoReceipt: receipt,
      dismissible: false
    )
    setTransient(toast, now: now)
    return toast.id
  }

  /// Presents a brief informational toast (2.5s default lifetime).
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
      lifetime: .information,
      symbol: "info.circle",
      title: title,
      description: description,
      action: action,
      dismissible: false
    )
    setTransient(toast, now: now)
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
      lifetime: lifetime,
      symbol: "exclamationmark.triangle",
      title: title,
      description: description,
      action: action,
      dismissible: lifetime == .persistent
    )
    setTransient(toast, now: now)
    return toast.id
  }

  /// Presents an operation-scoped persistent recoverable error.
  /// Stored independently of transient toasts so routine feedback never evicts it.
  @discardableResult
  func error(
    id operationID: String? = nil,
    _ title: String,
    description: String? = nil,
    retry: (@MainActor () -> Void)? = nil,
    action: FeedbackAction? = nil,
    now: ContinuousClock.Instant? = nil
  ) -> UUID {
    let resolvedOpID = operationID ?? "error.\(title)"
    let resolvedAction =
      action ?? retry.map { FeedbackAction(id: "retry", title: "Retry", handler: $0) }
    let toast = ToastModel(
      operationID: resolvedOpID,
      dedupeKey: "error.\(resolvedOpID)",
      severity: .error,
      lifetime: .persistent,
      symbol: "exclamationmark.circle",
      title: title,
      description: description,
      action: resolvedAction,
      dismissible: true,
      isError: true
    )
    return setOperation(toast, operationID: resolvedOpID, now: now)
  }

  /// Presents an operation-scoped progress toast and returns a handle to morph it in place.
  func progress(
    id operationID: String? = nil,
    _ title: String,
    description: String? = nil,
    cancel: (@MainActor () -> Void)? = nil,
    now: ContinuousClock.Instant? = nil
  ) -> ToastHandle {
    let resolvedOpID = operationID ?? "progress.\(UUID().uuidString)"
    let action = cancel.map {
      FeedbackAction(id: "cancel", title: "Cancel", role: .cancel, handler: $0)
    }
    let toast = ToastModel(
      operationID: resolvedOpID,
      dedupeKey: "progress.\(resolvedOpID)",
      severity: .info,
      lifetime: .persistent,
      symbol: "arrow.triangle.2.circlepath",
      title: title,
      description: description,
      progress: .indeterminate,
      action: action,
      dismissible: false
    )
    let id = setOperation(toast, operationID: resolvedOpID, now: now)
    return ToastHandle(id: id, operationID: resolvedOpID, center: self)
  }

  // MARK: - Semantic Event Pipeline

  /// Emits a domain-level semantic event into the feedback pipeline.
  func post(_ event: FeedbackEvent, now: ContinuousClock.Instant? = nil) {
    if let target = activeWindowCenter, target !== self {
      target.post(event, now: now)
      return
    }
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
      if newStatus == .syncing || newStatus == .synced {
        clearPersistentStatus(scope: .synchronization)
      }
      return

    case .syncAvailable:
      clearPersistentStatus(scope: .synchronization)
      if status == .offline { status = .idle }
      return

    case .syncAccountChanged:
      status = .offline
      guard let item = FeedbackPolicy.resolve(event) else { return }
      present(item, now: now)
      return

    case .syncUnavailable(let detail, let toast, let retry):
      status = .offline
      if toast {
        let action = retry.map {
          FeedbackAction(id: "retry", title: String(localized: "Retry"), handler: $0)
        }
        _ = warning(
          String(localized: "Sync unavailable"),
          description: detail,
          action: action,
          lifetime: .confirmation,
          dedupeKey: "sync.unavailable.toast",
          now: now
        )
      }
      guard let item = FeedbackPolicy.resolve(event) else { return }
      present(item, now: now)
      return

    case .invalidPropertyResolved(let documentID, let field):
      if let field {
        removePersistentItem(
          dedupeKey: FeedbackPolicy.inlinePropertyKey(documentID: documentID, field: field))
      } else {
        let scope: FeedbackScope = documentID.map { .document($0) } ?? .workspace
        persistentItems.removeAll { $0.scope == scope && $0.presentation == .inline }
      }
      return

    case .documentRecoveryResolved(let documentID):
      removePersistentItem(dedupeKey: FeedbackPolicy.documentRecoveryKey(documentID))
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
        progressHandles[id] = progress(id: id, title, now: now)
      }
      return

    case .progressFinished(let id):
      if let handle = progressHandles.removeValue(forKey: id) {
        handle.dismiss()
      } else {
        clearOperation(id: id)
      }
      return

    default:
      break
    }

    guard let item = FeedbackPolicy.resolve(event) else { return }
    present(item, now: now)
  }

  /// Routes a synchronization problem from CloudKit into typed synchronization status.
  /// Passing `nil` reports that sync is available again.
  func reportSyncProblem(
    _ message: String?,
    retry: (@MainActor () -> Void)? = nil,
    now: ContinuousClock.Instant? = nil
  ) {
    guard let message = message?.trimmingCharacters(in: .whitespacesAndNewlines),
      !message.isEmpty
    else {
      post(.syncAvailable, now: now)
      return
    }
    if FeedbackPolicy.isSyncAccountChangeMessage(message) {
      let action = retry.map {
        FeedbackAction(id: "retry", title: String(localized: "Retry"), handler: $0)
      }
      post(.syncAccountChanged(detail: message, action: action), now: now)
    } else {
      post(.syncUnavailable(detail: message, retry: retry), now: now)
    }
  }

  /// Presents a pre-resolved feedback item according to its presentation mechanism.
  func present(_ item: FeedbackItem, now: ContinuousClock.Instant? = nil) {
    if let target = activeWindowCenter, target !== self {
      target.present(item, now: now)
      return
    }
    switch item.presentation {
    case .none, .statusIndicator, .nativeAlert, .progress:
      return

    case .contextualNotice, .inline, .persistentStatus:
      if item.presentation == .persistentStatus, item.scope == .synchronization,
        status != .offline
      {
        status = .offline
      }
      storePersistent(item)

    case .blocking:
      let action = item.action ?? FeedbackAction(title: String(localized: "OK")) {}
      activeAlert = FeedbackAlert(
        title: item.title,
        message: item.detail ?? "",
        primaryAction: action,
        cancelTitle: String(localized: "Cancel")
      )

    case .actionableError:
      let toast = ToastModel(from: item)
      let opID = item.operationID ?? item.dedupeKey
      if item.operationID != nil {
        persistentItems.removeAll { $0.operationID == opID }
      }
      _ = setOperation(toast, operationID: opID, now: now)

    case .toast:
      let toast = ToastModel(from: item)
      setTransient(toast, now: now)
    }
  }

  // MARK: - Notices & Persistent Status

  func notice(for feature: FeedbackFeature) -> FeedbackItem? {
    persistentItems.last { $0.scope == .feature(feature) }
  }

  /// The latest contextual notice, inline validation, or persistent status for a scope.
  func notice(for scope: FeedbackScope) -> FeedbackItem? {
    persistentItems.last { $0.scope == scope }
  }

  /// Inline validation or correction attached to a field/document scope.
  func inlineNotice(for scope: FeedbackScope) -> FeedbackItem? {
    persistentItems.last { $0.scope == scope && $0.presentation == .inline }
  }

  /// Persistent status for a scope (defaults to synchronization status).
  func persistentStatus(for scope: FeedbackScope = .synchronization) -> FeedbackItem? {
    persistentItems.last { $0.scope == scope && $0.presentation == .persistentStatus }
  }

  var synchronizationStatus: FeedbackItem? {
    persistentStatus(for: .synchronization)
  }

  func clearNotice(for feature: FeedbackFeature) {
    clearNotice(for: .feature(feature))
  }

  func clearNotice(for scope: FeedbackScope) {
    persistentItems.removeAll { $0.scope == scope }
  }

  // MARK: - Dismissal & Operation Ownership

  /// Dismisses a specific toast (or the active transient toast if `id` is nil).
  /// Dismissing an error presentation never implies its underlying failure was resolved
  /// and never clears unrelated operation errors.
  func dismissToast(id: UUID? = nil) {
    if let targetID = id {
      if transient?.id == targetID {
        lifetime.cancel(id: targetID)
        transient = nil
        return
      }
      if let opID = operationOrder.first(where: { operations[$0]?.id == targetID }) {
        clearOperation(id: opID)
      }
    } else if let current = transient {
      lifetime.cancel(id: current.id)
      transient = nil
    }
  }

  /// Clears a specific operation-scoped progress or error by its operation ID.
  func clearOperation(id operationID: String) {
    if let target = activeWindowCenter, target !== self {
      target.clearOperation(id: operationID)
    }
    var removedSyncStatus = false
    persistentItems.removeAll { item in
      guard item.operationID == operationID else { return false }
      if item.presentation == .persistentStatus, item.scope == .synchronization {
        removedSyncStatus = true
      }
      return true
    }
    guard let removed = operations.removeValue(forKey: operationID) else {
      if removedSyncStatus, status == .offline, persistentStatus(for: .synchronization) == nil {
        status = .idle
      }
      return
    }
    operationOrder.removeAll { $0 == operationID }
    progressHandles.removeValue(forKey: operationID)
    lifetime.cancel(id: removed.id)
    if removedSyncStatus, status == .offline, persistentStatus(for: .synchronization) == nil {
      status = .idle
    }
  }

  /// Dismisses the transient toast and all active operation toasts.
  func dismissAllToasts() {
    lifetime.cancelAll()
    transient = nil
    deferredTransient = nil
    operations.removeAll()
    operationOrder.removeAll()
    progressHandles.removeAll()
  }

  /// Invalidates any active or deferred transient undo toast whose receipt is no longer
  /// at the top of the undo stack.
  func invalidateUndo(unlessTopOperationID topID: UUID?) {
    if let target = activeWindowCenter, target !== self {
      target.invalidateUndo(unlessTopOperationID: topID)
    }
    if let receipt = transient?.undoReceipt, receipt.operationID != topID {
      if let id = transient?.id {
        lifetime.cancel(id: id)
      }
      transient = nil
    }
    if let receipt = deferredTransient?.undoReceipt, receipt.operationID != topID {
      deferredTransient = nil
    }
  }

  /// Executes the action associated with a toast.
  /// Transient non-progress, non-error toasts dismiss automatically when their action is invoked.
  func performAction(_ action: FeedbackAction, for toast: ToastModel) {
    if !toast.isError && toast.progress == nil {
      dismissToast(id: toast.id)
    }
    action.handler()
  }

  // MARK: - In-Place Operation Morphing

  func morphOperation(
    id operationID: String,
    announceChange: Bool = false,
    restartTimer: Bool = false,
    now: ContinuousClock.Instant? = nil,
    _ mutate: (inout ToastModel) -> Void
  ) {
    guard var existing = operations[operationID] else { return }
    let current = now ?? clock.now
    mutate(&existing)
    operations[operationID] = existing
    if restartTimer {
      lifetime.start(id: existing.id, lifetime: existing.lifetime, now: current)
    } else if existing.lifetime.duration == nil {
      lifetime.cancel(id: existing.id)
    }
    if announceChange {
      announce(existing.announcement)
    }
  }

  // MARK: - Interaction & Lifecycle State

  /// Updates a specific interaction reason (hovered, focused, windowInactive).
  /// Pauses expiration timers while any reason is active, and applies any deferred
  /// transient replacement once hover/focus ends so action targets never jump.
  func setInteraction(
    _ reason: ToastInteractionReasons,
    active: Bool,
    now: ContinuousClock.Instant? = nil
  ) {
    let current = now ?? clock.now
    let wasDeferring = interactionReasons.defersReplacement

    if active {
      interactionReasons.insert(reason)
    } else {
      interactionReasons.remove(reason)
    }

    lifetime.setPaused(interactionReasons.pausesTimers, now: current)

    if wasDeferring && !interactionReasons.defersReplacement, let pending = deferredTransient {
      deferredTransient = nil
      installTransient(pending, now: current)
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

  private func storePersistent(_ item: FeedbackItem) {
    if let operationID = item.operationID, operations[operationID] != nil {
      clearOperation(id: operationID)
    }
    let previous = persistentItems.last { $0.dedupeKey == item.dedupeKey }
    persistentItems.removeAll { $0.dedupeKey == item.dedupeKey }
    persistentItems.append(item)
    if previous?.dedupeKey != item.dedupeKey || previous?.title != item.title {
      announce(item.announcement)
    }
  }

  private func removePersistentItem(dedupeKey: String) {
    persistentItems.removeAll { $0.dedupeKey == dedupeKey }
  }

  private func clearPersistentStatus(scope: FeedbackScope) {
    persistentItems.removeAll {
      $0.scope == scope && $0.presentation == .persistentStatus
    }
  }

  private func setTransient(_ incoming: ToastModel, now: ContinuousClock.Instant?) {
    let current = now ?? clock.now
    if interactionReasons.defersReplacement && transient != nil {
      // Keep the current toast stationary while hovered/focused; latest transient wins on exit.
      deferredTransient = incoming
      return
    }
    deferredTransient = nil
    installTransient(incoming, now: current)
  }

  private func installTransient(_ incoming: ToastModel, now: ContinuousClock.Instant) {
    if let existing = transient {
      lifetime.cancel(id: existing.id)
    }
    transient = incoming
    lifetime.start(id: incoming.id, lifetime: incoming.lifetime, now: now)
    announce(incoming.announcement)
  }

  @discardableResult
  private func setOperation(
    _ incoming: ToastModel,
    operationID: String,
    now: ContinuousClock.Instant?
  ) -> UUID {
    let current = now ?? clock.now
    if var existing = operations[operationID] {
      if existing.isError && incoming.isError
        && existing.title == incoming.title && existing.description == incoming.description
      {
        existing.duplicateCount += 1
        if let action = incoming.action {
          existing.action = action
        }
        operations[operationID] = existing
        return existing.id
      }
      lifetime.cancel(id: existing.id)
      var updated = incoming
      updated.operationID = operationID
      operations[operationID] = updated
      lifetime.start(id: updated.id, lifetime: updated.lifetime, now: current)
      announce(updated.announcement)
      return updated.id
    }

    var inserted = incoming
    inserted.operationID = operationID
    operations[operationID] = inserted
    operationOrder.append(operationID)
    lifetime.start(id: inserted.id, lifetime: inserted.lifetime, now: current)
    announce(inserted.announcement)
    return inserted.id
  }

  private func handleExpiration(id: UUID) {
    if transient?.id == id {
      transient = nil
      return
    }
    if let opID = operationOrder.first(where: { operations[$0]?.id == id }) {
      operations.removeValue(forKey: opID)
      operationOrder.removeAll { $0 == opID }
      progressHandles.removeValue(forKey: opID)
    }
  }

  private func announce(_ text: String) {
    guard announcementsEnabled, !text.isEmpty else { return }
    AccessibilityNotification.Announcement(text).post()
  }
}
