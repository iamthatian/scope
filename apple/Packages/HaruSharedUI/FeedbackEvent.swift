import Foundation

// MARK: - Presentation & Semantics

/// The standardized presentation mechanisms under HaruFeedback, plus progress and silence.
enum FeedbackPresentation: Equatable, Sendable {
  case none
  case toast
  case actionableError
  case contextualNotice
  case statusIndicator
  case nativeAlert
  case progress
}

/// Visual and semantic severity. Communicated primarily through icon and wording,
/// never loud full-bleed green/red surfaces.
enum FeedbackSeverity: Equatable, Sendable {
  case neutral
  case info
  case success
  case warning
  case error
}

/// Priority tier governing queue retention and overflow behavior.
/// Higher-priority items (e.g. actionable errors) are never evicted by routine confirmations.
enum ToastPriority: Int, Comparable, Equatable, Sendable {
  case routine = 0
  case normal = 1
  case important = 2
  case critical = 3

  static func < (lhs: ToastPriority, rhs: ToastPriority) -> Bool {
    lhs.rawValue < rhs.rawValue
  }
}

/// Feature surfaces that can host persistent contextual notices.
enum FeedbackFeature: String, Hashable, Sendable {
  case focus
  case reminders
  case sync
  case attachments
}

/// Presentation scope for a feedback item.
enum FeedbackScope: Equatable, Sendable {
  case window
  case feature(FeedbackFeature)
}

/// Standardized message lifetimes.
enum FeedbackLifetime: Equatable, Sendable {
  /// Brief informational confirmation (3 seconds).
  case information
  /// Standard confirmation (4 seconds).
  case confirmation
  /// Reversible operation with Undo (9 seconds; within the 8–10s window).
  case undoable
  /// Remains visible until dismissed or the underlying condition resolves.
  case persistent

  var duration: Duration? {
    switch self {
    case .information: .seconds(3)
    case .confirmation: .seconds(4)
    case .undoable: .seconds(9)
    case .persistent: nil
    }
  }
}

/// Passive background status for non-interruptive indicators.
enum FeedbackStatus: Equatable, Sendable {
  case idle
  case offline
  case syncing
  case synced

  var title: String {
    switch self {
    case .idle: ""
    case .offline: "Offline"
    case .syncing: "Syncing"
    case .synced: "Synced"
    }
  }

  var symbol: String {
    switch self {
    case .idle: ""
    case .offline: "wifi.slash"
    case .syncing: "arrow.triangle.2.circlepath"
    case .synced: "checkmark.circle"
    }
  }
}

// MARK: - Actions

struct FeedbackAction: Identifiable {
  enum Role: Equatable, Sendable {
    case normal
    case destructive
    case cancel
  }

  let id: String
  let title: String
  let role: Role
  let handler: @MainActor () -> Void

  init(
    id: String? = nil,
    title: String,
    role: Role = .normal,
    handler: @escaping @MainActor () -> Void
  ) {
    self.id = id ?? title
    self.title = title
    self.role = role
    self.handler = handler
  }

  /// Convenience action for opening a file in Finder on macOS.
  #if os(macOS)
    static func showInFinder(_ url: URL) -> FeedbackAction {
      FeedbackAction(id: "show-in-finder", title: "Show in Finder") {
        NSWorkspace.shared.activateFileViewerSelecting([url])
      }
    }
  #endif
}

#if os(macOS)
  import AppKit
#endif

// MARK: - Aggregation Metadata

/// Describes how rapid compatible operations within the aggregation window (600–1000 ms)
/// combine into a single summary toast with a merged action (e.g. "3 tasks completed" + Undo).
struct ToastAggregation {
  /// Operations sharing the same `key` within the aggregation window are eligible to merge.
  let key: String
  /// Number of domain items represented by this single event (default 1).
  let itemCount: Int
  /// Produces the aggregated title when `totalCount > 1`.
  let formatTitle: (Int) -> String
  /// Whether undo actions from merged toasts can be chained safely (LIFO order).
  let combineActions: Bool

  init(
    key: String,
    itemCount: Int = 1,
    combineActions: Bool = true,
    formatTitle: @escaping (Int) -> String
  ) {
    self.key = key
    self.itemCount = max(1, itemCount)
    self.combineActions = combineActions
    self.formatTitle = formatTitle
  }
}

// MARK: - Semantic Events

/// Domain-level semantic events emitted by Haru apps.
/// Views emit what happened; FeedbackPolicy decides whether and how to present it.
enum FeedbackEvent {
  // Silent by default (interface state is already feedback)
  case taskCreatedVisibly
  case taskPropertyChanged
  case noteEdited
  case journalAutosaved
  case focusStarted

  // Transient toasts & reversible confirmations
  case taskCreatedOutsideView(destination: String, filtered: Bool = false, open: @MainActor () -> Void)
  case taskCompleted(title: String, undo: @MainActor () -> Void)
  case taskReopened(title: String, undo: @MainActor () -> Void)
  case itemsTrashed(count: Int, singular: String, plural: String, undo: @MainActor () -> Void)
  case collectionTrashed(label: String, undo: @MainActor () -> Void)
  case itemsMoved(
    count: Int, singular: String, plural: String, destination: String?, undo: @MainActor () -> Void)
  case linkCopied(count: Int = 1)
  case documentExported(title: String, showInFinder: (@MainActor () -> Void)? = nil)
  case focusSessionFinished(title: String)

  // Actionable recoverable errors (persist until dismissed or resolved)
  case attachmentUploadFailed(detail: String? = nil, retry: (@MainActor () -> Void)? = nil)
  case recoverableError(title: String, detail: String? = nil, retry: (@MainActor () -> Void)? = nil)
  case rawSystemError(String, retry: (@MainActor () -> Void)? = nil)

  // Persistent contextual notices (inside the affected feature)
  case notificationsDenied(feature: FeedbackFeature, openSettings: @MainActor () -> Void)
  case notificationsAllowed(feature: FeedbackFeature)
  case syncConflict(detail: String, resolve: (@MainActor () -> Void)? = nil)
  case syncConflictResolved

  // Passive status indicators
  case statusChanged(FeedbackStatus)

  // Native modal alerts (irreversible or genuinely blocking)
  case encryptionKeyUnavailable(title: String, detail: String, action: FeedbackAction?)
  case confirmDestructive(
    title: String,
    detail: String,
    confirmTitle: String,
    onConfirm: @MainActor () -> Void
  )

  // Progress
  case progressStarted(id: String, title: String)
  case progressFinished(id: String)
}

// MARK: - Resolved Presentation Models

struct FeedbackItem: Identifiable {
  let id: UUID
  let dedupeKey: String
  let presentation: FeedbackPresentation
  let severity: FeedbackSeverity
  let priority: ToastPriority
  let scope: FeedbackScope
  let lifetime: FeedbackLifetime
  let symbol: String
  let title: String
  let detail: String?
  let action: FeedbackAction?
  let secondaryAction: FeedbackAction?
  let dismissible: Bool
  let announcement: String
  let aggregation: ToastAggregation?
  let consolidateDuplicates: Bool

  init(
    id: UUID = UUID(),
    dedupeKey: String,
    presentation: FeedbackPresentation,
    severity: FeedbackSeverity,
    priority: ToastPriority = .normal,
    scope: FeedbackScope = .window,
    lifetime: FeedbackLifetime,
    symbol: String,
    title: String,
    detail: String? = nil,
    action: FeedbackAction? = nil,
    secondaryAction: FeedbackAction? = nil,
    dismissible: Bool = true,
    announcement: String? = nil,
    aggregation: ToastAggregation? = nil,
    consolidateDuplicates: Bool = false
  ) {
    self.id = id
    self.dedupeKey = dedupeKey
    self.presentation = presentation
    self.severity = severity
    self.priority = priority
    self.scope = scope
    self.lifetime = lifetime
    self.symbol = symbol
    self.title = title
    self.detail = detail
    self.action = action
    self.secondaryAction = secondaryAction
    self.dismissible = dismissible
    self.aggregation = aggregation
    self.consolidateDuplicates = consolidateDuplicates
    if let announcement {
      self.announcement = announcement
    } else if let detail, !detail.isEmpty {
      self.announcement = "\(title). \(detail)"
    } else {
      self.announcement = title
    }
  }
}

struct FeedbackAlert: Identifiable {
  let id = UUID()
  let title: String
  let message: String
  let primaryAction: FeedbackAction
  let cancelTitle: String
}

struct FeedbackProgress: Identifiable, Equatable {
  let id: String
  let title: String
}
