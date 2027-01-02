import Foundation
#if os(macOS)
  import AppKit
#endif

// MARK: - Presentation & Semantics

/// The standardized presentation mechanisms under HaruFeedback, plus progress and silence.
enum FeedbackPresentation: Equatable, Sendable {
  case none
  case toast
  case actionableError
  case contextualNotice
  /// Inline validation or correction inside the field or document being edited.
  case inline
  case statusIndicator
  /// Persistent synchronization status shown until the condition clears.
  case persistentStatus
  case nativeAlert
  /// Blocking condition requiring acknowledgement outside a feature view.
  case blocking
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

/// Feature surfaces that can host persistent contextual notices.
enum FeedbackFeature: String, Hashable, Sendable {
  case focus
  case reminders
  case sync
  case attachments
  case recovery
}

/// Presentation scope for a feedback item.
enum FeedbackScope: Hashable, Sendable {
  case window
  case feature(FeedbackFeature)
  case library
  case synchronization
  case workspace
  case document(UUID)
  case operation(String)
}

/// Standardized message lifetimes.
enum FeedbackLifetime: Equatable, Sendable {
  /// Brief informational confirmation (2.5 seconds).
  case information
  /// Standard confirmation (4 seconds).
  case confirmation
  /// Reversible operation with Undo (8 seconds).
  case undoable
  /// Remains visible until dismissed or the underlying condition resolves.
  case persistent

  var duration: Duration? {
    switch self {
    case .information: .milliseconds(2500)
    case .confirmation: .seconds(4)
    case .undoable: .seconds(8)
    case .persistent: nil
    }
  }
}

/// Stable identity for a committed undoable transaction.
/// Toasts reference a receipt rather than an arbitrary closure so an older toast
/// can never reverse an unrelated intervening mutation.
struct UndoReceipt: Equatable, Hashable, Sendable {
  let operationID: UUID
  let affectedIDs: Set<UUID>
  let action: String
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
    case .offline: String(localized: "Offline")
    case .syncing: String(localized: "Syncing")
    case .synced: String(localized: "Synced")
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
  case tasksBulkCompleted(count: Int, undo: @MainActor () -> Void, receipt: UndoReceipt? = nil)
  case tasksBulkReopened(count: Int, undo: @MainActor () -> Void, receipt: UndoReceipt? = nil)
  case itemsTrashed(
    count: Int, singular: String, plural: String,
    undo: @MainActor () -> Void, receipt: UndoReceipt? = nil
  )
  case collectionTrashed(
    label: String, undo: @MainActor () -> Void, receipt: UndoReceipt? = nil
  )
  case itemsMoved(
    count: Int, singular: String, plural: String, destination: String?,
    undo: @MainActor () -> Void, receipt: UndoReceipt? = nil
  )
  case linkCopied(count: Int = 1)
  case documentExported(title: String, showInFinder: (@MainActor () -> Void)? = nil)
  case focusSessionFinished(title: String)
  /// A committed task operation completed without a more specific event.
  case taskOperationSucceeded(
    title: String, detail: String? = nil, undo: (@MainActor () -> Void)? = nil,
    receipt: UndoReceipt? = nil
  )

  // Operation-scoped recoverable errors (persist until dismissed or resolved)
  case attachmentUploadFailed(
    id: String = "attachment.upload", detail: String? = nil, retry: (@MainActor () -> Void)? = nil
  )
  case recoverableError(
    id: String? = nil, title: String, detail: String? = nil, retry: (@MainActor () -> Void)? = nil
  )
  case rawSystemError(
    id: String = "system.error", String, retry: (@MainActor () -> Void)? = nil
  )
  /// A task move rejected or failed; scoped to the move operation rather than the board.
  case taskMoveFailed(
    operationID: String? = nil, count: Int = 1, detail: String? = nil,
    retry: (@MainActor () -> Void)? = nil
  )

  // Inline property validation
  case invalidPropertyInput(documentID: UUID? = nil, field: String? = nil, message: String)
  case invalidPropertyResolved(documentID: UUID? = nil, field: String? = nil)

  // Persistent contextual notices (inside the affected feature)
  case notificationsDenied(feature: FeedbackFeature, openSettings: @MainActor () -> Void)
  case notificationsAllowed(feature: FeedbackFeature)
  case syncConflict(detail: String, resolve: (@MainActor () -> Void)? = nil)
  case syncConflictResolved
  /// Document-scoped recovery notice; presented where the document is shown.
  case documentRecoveryRequired(
    documentID: UUID, detail: String? = nil, recover: (@MainActor () -> Void)? = nil
  )
  case documentRecoveryResolved(documentID: UUID)

  // Synchronization status
  /// An Apple Account change paused sync. Keep a persistent synchronization status visible.
  case syncAccountChanged(detail: String? = nil, action: FeedbackAction? = nil)
  /// Sync is temporarily unavailable; the status indicator is primary with an optional single toast.
  case syncUnavailable(
    detail: String? = nil, toast: Bool = false, retry: (@MainActor () -> Void)? = nil
  )
  case syncAvailable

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

  // Operation-scoped progress
  case progressStarted(id: String, title: String)
  case progressFinished(id: String)
}

// MARK: - Resolved Presentation Models

struct FeedbackItem: Identifiable {
  let id: UUID
  let operationID: String?
  let dedupeKey: String
  let presentation: FeedbackPresentation
  let severity: FeedbackSeverity
  let scope: FeedbackScope
  let lifetime: FeedbackLifetime
  let symbol: String
  let title: String
  let detail: String?
  let action: FeedbackAction?
  let undoReceipt: UndoReceipt?
  let dismissible: Bool
  let announcement: String

  init(
    id: UUID = UUID(),
    operationID: String? = nil,
    dedupeKey: String,
    presentation: FeedbackPresentation,
    severity: FeedbackSeverity,
    scope: FeedbackScope = .window,
    lifetime: FeedbackLifetime,
    symbol: String,
    title: String,
    detail: String? = nil,
    action: FeedbackAction? = nil,
    undoReceipt: UndoReceipt? = nil,
    dismissible: Bool = false,
    announcement: String? = nil
  ) {
    self.id = id
    self.operationID = operationID
    self.dedupeKey = dedupeKey
    self.presentation = presentation
    self.severity = severity
    self.scope = scope
    self.lifetime = lifetime
    self.symbol = symbol
    self.title = title
    self.detail = detail
    self.action = action
    self.undoReceipt = undoReceipt
    self.dismissible = dismissible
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

/// Interactive decision prompt (popover/sheet on macOS, confirmation dialog on iOS)
/// used when an operation requires a user choice before proceeding (e.g. completing
/// or deleting a parent task with unfinished subtasks).
struct FeedbackConfirmation: Identifiable {
  let id: UUID
  let kind: String
  let title: String
  let message: String
  let primaryAction: FeedbackAction
  let secondaryAction: FeedbackAction?
  let cancelTitle: String

  init(
    id: UUID = UUID(),
    kind: String,
    title: String,
    message: String,
    primaryAction: FeedbackAction,
    secondaryAction: FeedbackAction? = nil,
    cancelTitle: String = "Cancel"
  ) {
    self.id = id
    self.kind = kind
    self.title = title
    self.message = message
    self.primaryAction = primaryAction
    self.secondaryAction = secondaryAction
    self.cancelTitle = cancelTitle
  }
}

struct FeedbackProgress: Identifiable, Equatable {
  let id: String
  let title: String
}
