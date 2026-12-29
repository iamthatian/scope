import Foundation

// MARK: - Progress State

/// Visual progress mode for in-place morphing toasts (e.g. exporting a notebook).
enum ToastProgressState: Equatable, Sendable {
  case indeterminate
  case determinate(Double)

  var fraction: Double? {
    switch self {
    case .indeterminate: nil
    case .determinate(let value): min(1, max(0, value))
    }
  }
}

// MARK: - Toast Model

/// Stable presentation model for a single card in Haru's collapsible toast stack.
/// Identity (`id`) remains stable across in-place progress/completion morphs and aggregation updates.
struct ToastModel: Identifiable {
  let id: UUID
  var dedupeKey: String
  var severity: FeedbackSeverity
  var priority: ToastPriority
  var lifetime: FeedbackLifetime
  var symbol: String
  var title: String
  var description: String?
  var progress: ToastProgressState?
  var action: FeedbackAction?
  var secondaryAction: FeedbackAction?
  var dismissible: Bool
  var announcement: String
  var aggregation: ToastAggregation?
  var consolidateDuplicates: Bool
  var aggregatedCount: Int
  var duplicateCount: Int
  var isError: Bool
  var createdAt: ContinuousClock.Instant
  var lastUpdatedAt: ContinuousClock.Instant

  init(
    id: UUID = UUID(),
    dedupeKey: String,
    severity: FeedbackSeverity,
    priority: ToastPriority = .normal,
    lifetime: FeedbackLifetime,
    symbol: String,
    title: String,
    description: String? = nil,
    progress: ToastProgressState? = nil,
    action: FeedbackAction? = nil,
    secondaryAction: FeedbackAction? = nil,
    dismissible: Bool = true,
    announcement: String? = nil,
    aggregation: ToastAggregation? = nil,
    consolidateDuplicates: Bool = false,
    isError: Bool = false,
    now: ContinuousClock.Instant = ContinuousClock.now
  ) {
    self.id = id
    self.dedupeKey = dedupeKey
    self.severity = severity
    self.priority = priority
    self.lifetime = lifetime
    self.symbol = symbol
    self.title = title
    self.description = description
    self.progress = progress
    self.action = action
    self.secondaryAction = secondaryAction
    self.dismissible = dismissible
    self.aggregation = aggregation
    self.consolidateDuplicates = consolidateDuplicates
    self.aggregatedCount = aggregation?.itemCount ?? 1
    self.duplicateCount = 1
    self.isError = isError
    self.createdAt = now
    self.lastUpdatedAt = now
    if let announcement {
      self.announcement = announcement
    } else if let description, !description.isEmpty {
      self.announcement = "\(title). \(description)"
    } else {
      self.announcement = title
    }
  }

  init(from item: FeedbackItem, now: ContinuousClock.Instant = ContinuousClock.now) {
    self.init(
      id: item.id,
      dedupeKey: item.dedupeKey,
      severity: item.severity,
      priority: item.priority,
      lifetime: item.lifetime,
      symbol: item.symbol,
      title: item.title,
      description: item.detail,
      progress: nil,
      action: item.action,
      secondaryAction: item.secondaryAction,
      dismissible: item.dismissible,
      announcement: item.announcement,
      aggregation: item.aggregation,
      consolidateDuplicates: item.consolidateDuplicates,
      isError: item.presentation == .actionableError || item.severity == .error,
      now: now
    )
  }

  /// Display title incorporating consolidated duplicate count when multiple identical errors occur.
  var displayTitle: String {
    if duplicateCount > 1 && isError {
      return "\(title) (\(duplicateCount))"
    }
    return title
  }
}

// MARK: - Mutable Handle for In-Place Transitions

/// Handle returned by `FeedbackCenter.progress(...)` that morphs an existing toast in place
/// without creating a separate notification for each stage of an asynchronous operation.
@MainActor final class ToastHandle {
  let id: UUID
  private weak var center: FeedbackCenter?

  init(id: UUID, center: FeedbackCenter) {
    self.id = id
    self.center = center
  }

  /// Updates determinate progress (0.0...1.0) on the existing toast.
  func update(progress: Double, title: String? = nil, description: String? = nil) {
    center?.morphToast(id: id) { toast in
      toast.progress = .determinate(progress)
      if let title { toast.title = title }
      if let description { toast.description = description }
    }
  }

  /// Updates the title or description while keeping the existing progress state.
  func update(title: String, description: String? = nil) {
    center?.morphToast(id: id) { toast in
      toast.title = title
      toast.description = description
    }
  }

  /// Morphs the in-progress toast into a success confirmation with the same identity.
  func succeed(
    _ title: String,
    description: String? = nil,
    action: FeedbackAction? = nil,
    lifetime: FeedbackLifetime = .confirmation
  ) {
    center?.morphToast(id: id, announceChange: true, restartTimer: true) { toast in
      toast.progress = nil
      toast.severity = .success
      toast.priority = .normal
      toast.isError = false
      toast.symbol = "checkmark.circle.fill"
      toast.title = title
      toast.description = description
      toast.action = action
      toast.lifetime = lifetime
      toast.dismissible = true
      toast.announcement =
        if let description, !description.isEmpty { "\(title). \(description)" } else { title }
    }
  }

  /// Morphs the in-progress toast into a persistent actionable error with the same identity.
  func fail(
    _ title: String,
    description: String? = nil,
    retry: (@MainActor () -> Void)? = nil
  ) {
    let action = retry.map { FeedbackAction(id: "retry", title: "Retry", handler: $0) }
    center?.morphToast(id: id, announceChange: true, restartTimer: true) { toast in
      toast.progress = nil
      toast.severity = .error
      toast.priority = .critical
      toast.isError = true
      toast.symbol = "exclamationmark.circle"
      toast.title = title
      toast.description = description
      toast.action = action
      toast.lifetime = .persistent
      toast.dismissible = true
      toast.announcement =
        if let description, !description.isEmpty { "\(title). \(description)" } else { title }
    }
  }

  /// Dismisses this toast immediately.
  func dismiss() {
    center?.dismissToast(id: id)
  }
}
