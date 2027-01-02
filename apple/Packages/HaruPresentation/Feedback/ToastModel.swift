import Foundation

// MARK: - Progress State

/// Visual progress mode for in-place morphing operation toasts (e.g. exporting a notebook).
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

/// Compact presentation model for Haru's four toast variants:
/// informational, reversible (Undo), asynchronous progress, and recoverable failure.
struct ToastModel: Identifiable {
  let id: UUID
  var operationID: String?
  var dedupeKey: String
  var severity: FeedbackSeverity
  var lifetime: FeedbackLifetime
  var symbol: String
  var title: String
  var description: String?
  var progress: ToastProgressState?
  var action: FeedbackAction?
  var undoReceipt: UndoReceipt?
  var dismissible: Bool
  var announcement: String
  var duplicateCount: Int
  var isError: Bool

  init(
    id: UUID = UUID(),
    operationID: String? = nil,
    dedupeKey: String,
    severity: FeedbackSeverity,
    lifetime: FeedbackLifetime,
    symbol: String,
    title: String,
    description: String? = nil,
    progress: ToastProgressState? = nil,
    action: FeedbackAction? = nil,
    undoReceipt: UndoReceipt? = nil,
    dismissible: Bool = false,
    announcement: String? = nil,
    isError: Bool = false
  ) {
    self.id = id
    self.operationID = operationID
    self.dedupeKey = dedupeKey
    self.severity = severity
    self.lifetime = lifetime
    self.symbol = symbol
    self.title = title
    self.description = description
    self.progress = progress
    self.action = action
    self.undoReceipt = undoReceipt
    self.dismissible = dismissible
    self.duplicateCount = 1
    self.isError = isError
    if let announcement {
      self.announcement = announcement
    } else if let description, !description.isEmpty {
      self.announcement = "\(title). \(description)"
    } else {
      self.announcement = title
    }
  }

  init(from item: FeedbackItem) {
    self.init(
      id: item.id,
      operationID: item.operationID,
      dedupeKey: item.dedupeKey,
      severity: item.severity,
      lifetime: item.lifetime,
      symbol: item.symbol,
      title: item.title,
      description: item.detail,
      progress: nil,
      action: item.action,
      undoReceipt: item.undoReceipt,
      dismissible: item.dismissible,
      announcement: item.announcement,
      isError: item.presentation == .actionableError || item.severity == .error
    )
  }

  /// Display title incorporating consolidated duplicate count when the same operation fails repeatedly.
  var displayTitle: String {
    if duplicateCount > 1 && isError {
      return "\(title) (\(duplicateCount))"
    }
    return title
  }
}

// MARK: - Mutable Handle for Operation Progress

/// Handle returned by `FeedbackCenter.progress(...)` that morphs an operation-owned
/// toast in place as the operation progresses, succeeds, or fails.
@MainActor final class ToastHandle {
  let id: UUID
  let operationID: String
  private weak var center: FeedbackCenter?

  init(id: UUID, operationID: String, center: FeedbackCenter) {
    self.id = id
    self.operationID = operationID
    self.center = center
  }

  /// Updates determinate progress (0.0...1.0) on the existing operation toast.
  func update(progress: Double, title: String? = nil, description: String? = nil) {
    center?.morphOperation(id: operationID) { toast in
      toast.progress = .determinate(progress)
      if let title { toast.title = title }
      if let description { toast.description = description }
    }
  }

  /// Updates the title or description while keeping the existing progress state.
  func update(title: String, description: String? = nil) {
    center?.morphOperation(id: operationID) { toast in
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
    center?.morphOperation(id: operationID, announceChange: true, restartTimer: true) { toast in
      toast.progress = nil
      toast.severity = .success
      toast.isError = false
      toast.symbol = "checkmark.circle.fill"
      toast.title = title
      toast.description = description
      toast.action = action
      toast.lifetime = lifetime
      toast.dismissible = false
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
    center?.morphOperation(id: operationID, announceChange: true, restartTimer: false) { toast in
      toast.progress = nil
      toast.severity = .error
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

  /// Dismisses this operation toast immediately.
  func dismiss() {
    center?.clearOperation(id: operationID)
  }
}
