import Foundation

/// Centralized policy that maps domain-level `FeedbackEvent` values to concrete
/// `FeedbackItem` presentation instructions (or `nil` when silence is preferred).
enum FeedbackPolicy {
  /// Returns whether a raw error message represents OS notification permission denial
  /// so it is never surfaced as a raw global error banner.
  static func isNotificationDenialMessage(_ message: String) -> Bool {
    let normalized = message.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return normalized.contains("notifications are not allowed")
      || normalized.contains("allow notifications")
      || normalized.contains("unerrordomain")
  }

  /// Converts a raw system or bridge error string into a concise, privacy-safe title and optional detail.
  /// Never makes claims about data integrity solely from matching raw error strings.
  static func sanitizeError(_ raw: String) -> (title: String, detail: String?) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return ("Something went wrong", "Please try again.")
    }
    if trimmed.hasPrefix("Unsaved changes.") {
      return ("Couldn't save changes", "Please try saving again.")
    }
    if trimmed.localizedCaseInsensitiveContains("save your drafts")
      || trimmed.localizedCaseInsensitiveContains("save drafts")
    {
      return ("Finish editing first", trimmed)
    }
    if trimmed.localizedCaseInsensitiveContains("couldn't be completed")
      || trimmed.localizedCaseInsensitiveContains("nscocoaerrordomain")
      || trimmed.localizedCaseInsensitiveContains("ckerrordomain")
    {
      return ("Couldn't complete operation", "Please try again.")
    }
    return (trimmed, nil)
  }

  /// Detects an Apple Account change report so it is routed to persistent synchronization
  /// status instead of a generic, unscoped error toast or board banner.
  static func isSyncAccountChangeMessage(_ raw: String) -> Bool {
    let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return normalized.contains("apple account changed")
      || normalized.contains("apple account has changed")
      || (normalized.contains("account changed") && normalized.contains("sync"))
  }

  /// Detects a sync availability problem reported through the generic error channel.
  /// The sync/account protection itself remains active; only its presentation is scoped.
  static func isSyncUnavailableMessage(_ raw: String) -> Bool {
    if isSyncAccountChangeMessage(raw) { return false }
    let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return normalized.hasPrefix("icloud:")
      || normalized.contains("sync paused")
      || normalized.contains("sync unavailable")
      || normalized.contains("sync is unavailable")
      || normalized.contains("sync temporarily unavailable")
      || normalized.contains("internet connection appears to be offline")
      || normalized.contains("network connection was lost")
      || normalized.contains("not connected to the internet")
      || normalized.contains("couldn't connect to the server")
  }

  /// Stable dedupe identity for an inline property validation message.
  static func inlinePropertyKey(documentID: UUID?, field: String?) -> String {
    "inline.property.\(documentID?.uuidString ?? "workspace").\(field ?? "value")"
  }

  /// Stable dedupe identity for a document-scoped recovery notice.
  static func documentRecoveryKey(_ documentID: UUID) -> String {
    "notice.recovery.\(documentID.uuidString)"
  }

  private static func nonEmpty(_ value: String?) -> String? {
    guard let value else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  private static func strippedSyncDetail(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if trimmed.lowercased().hasPrefix("icloud:") {
      return nonEmpty(String(trimmed.dropFirst("icloud:".count)))
    }
    return trimmed
  }

  private static func syncStatusItem(
    operationID: String? = nil,
    dedupeKey: String,
    title: String,
    detail: String?,
    symbol: String,
    action: FeedbackAction? = nil
  ) -> FeedbackItem {
    FeedbackItem(
      operationID: operationID,
      dedupeKey: dedupeKey,
      presentation: .persistentStatus,
      severity: .warning,
      scope: .synchronization,
      lifetime: .persistent,
      symbol: symbol,
      title: title,
      detail: detail,
      action: action,
      dismissible: false
    )
  }

  /// Resolves a semantic event into a presentation item, or `nil` when the UI change itself is sufficient.
  static func resolve(_ event: FeedbackEvent) -> FeedbackItem? {
    switch event {
    // Routine changes stay quiet: the interface itself is feedback.
    case .taskCreatedVisibly, .taskPropertyChanged, .noteEdited, .journalAutosaved, .focusStarted:
      return nil

    case .taskCreatedOutsideView(let destination, let filtered, let open):
      return FeedbackItem(
        dedupeKey: "task.created.\(destination)",
        presentation: .toast,
        severity: .success,
        lifetime: .confirmation,
        symbol: "checkmark.circle.fill",
        title: "Task created in \(destination)",
        detail: filtered ? "Outside the current filtered view." : nil,
        action: FeedbackAction(id: "open", title: "Open", handler: open),
        dismissible: false
      )

    case .tasksBulkCompleted(let count, let undo, let receipt):
      let safeCount = max(1, count)
      let title = safeCount == 1 ? "Task completed" : "\(safeCount) tasks completed"
      return FeedbackItem(
        dedupeKey: "tasks.bulk.completed",
        presentation: .toast,
        severity: .success,
        lifetime: .undoable,
        symbol: "checkmark.circle.fill",
        title: title,
        action: FeedbackAction(id: "undo", title: "Undo", handler: undo),
        undoReceipt: receipt,
        dismissible: false
      )

    case .tasksBulkReopened(let count, let undo, let receipt):
      let safeCount = max(1, count)
      let title = safeCount == 1 ? "Task reopened" : "\(safeCount) tasks reopened"
      return FeedbackItem(
        dedupeKey: "tasks.bulk.reopened",
        presentation: .toast,
        severity: .neutral,
        lifetime: .undoable,
        symbol: "arrow.uturn.backward.circle",
        title: title,
        action: FeedbackAction(id: "undo", title: "Undo", handler: undo),
        undoReceipt: receipt,
        dismissible: false
      )

    case .itemsTrashed(let count, let singular, let plural, let undo, let receipt):
      let safeCount = max(1, count)
      let title =
        safeCount == 1
        ? "\(singular.capitalized) moved to Trash"
        : "\(safeCount) \(plural) moved to Trash"
      return FeedbackItem(
        dedupeKey: "items.trashed.\(singular)",
        presentation: .toast,
        severity: .neutral,
        lifetime: .undoable,
        symbol: "trash",
        title: title,
        action: FeedbackAction(id: "undo", title: "Undo", handler: undo),
        undoReceipt: receipt,
        dismissible: false
      )

    case .collectionTrashed(let label, let undo, let receipt):
      return FeedbackItem(
        dedupeKey: "collection.trashed",
        presentation: .toast,
        severity: .neutral,
        lifetime: .undoable,
        symbol: "trash",
        title: "\(label) moved to Trash",
        action: FeedbackAction(id: "undo", title: "Undo", handler: undo),
        undoReceipt: receipt,
        dismissible: false
      )

    case .itemsMoved(let count, let singular, let plural, let destination, let undo, let receipt):
      let safeCount = max(1, count)
      let subject = safeCount == 1 ? singular.capitalized : "\(safeCount) \(plural)"
      let title: String
      if let destination, !destination.isEmpty {
        title = "\(subject) moved to \(destination)"
      } else {
        title = "\(subject) moved"
      }
      return FeedbackItem(
        dedupeKey: "items.moved.\(singular).\(destination ?? "")",
        presentation: .toast,
        severity: .neutral,
        lifetime: .undoable,
        symbol: "folder",
        title: title,
        action: FeedbackAction(id: "undo", title: "Undo", handler: undo),
        undoReceipt: receipt,
        dismissible: false
      )

    case .linkCopied(let count):
      let safeCount = max(1, count)
      let title = safeCount > 1 ? "\(safeCount) links copied" : "Link copied"
      return FeedbackItem(
        dedupeKey: "clipboard.link",
        presentation: .toast,
        severity: .info,
        lifetime: .information,
        symbol: "link",
        title: title,
        dismissible: false
      )

    case .documentExported(let title, let showInFinder):
      return FeedbackItem(
        dedupeKey: "document.exported",
        presentation: .toast,
        severity: .success,
        lifetime: .confirmation,
        symbol: "arrow.up.doc",
        title: title,
        action: showInFinder.map {
          FeedbackAction(id: "show-in-finder", title: "Show in Finder", handler: $0)
        },
        dismissible: false
      )

    case .focusSessionFinished(let title):
      return FeedbackItem(
        dedupeKey: "focus.finished",
        presentation: .toast,
        severity: .success,
        lifetime: .confirmation,
        symbol: "checkmark.circle",
        title: title,
        dismissible: false
      )

    case .taskOperationSucceeded(let title, let detail, let undo, let receipt):
      return FeedbackItem(
        dedupeKey: "task.operation.succeeded.\(title)",
        presentation: .toast,
        severity: .success,
        lifetime: undo == nil ? .confirmation : .undoable,
        symbol: "checkmark.circle.fill",
        title: title,
        detail: nonEmpty(detail),
        action: undo.map { FeedbackAction(id: "undo", title: String(localized: "Undo"), handler: $0) },
        undoReceipt: receipt,
        dismissible: false
      )

    case .attachmentUploadFailed(let id, let detail, let retry):
      return FeedbackItem(
        operationID: id,
        dedupeKey: "error.\(id)",
        presentation: .actionableError,
        severity: .error,
        lifetime: .persistent,
        symbol: "exclamationmark.circle",
        title: "Couldn't upload attachment",
        detail: detail,
        action: retry.map { FeedbackAction(id: "retry", title: "Retry", handler: $0) },
        dismissible: true
      )

    case .recoverableError(let id, let title, let detail, let retry):
      let opID = id ?? "error.\(title)"
      return FeedbackItem(
        operationID: opID,
        dedupeKey: "error.\(opID)",
        presentation: .actionableError,
        severity: .error,
        lifetime: .persistent,
        symbol: "exclamationmark.circle",
        title: title,
        detail: detail,
        action: retry.map { FeedbackAction(id: "retry", title: "Retry", handler: $0) },
        dismissible: true
      )

    case .rawSystemError(let id, let raw, let retry):
      guard !isNotificationDenialMessage(raw) else { return nil }
      let sanitized = sanitizeError(raw)
      return FeedbackItem(
        operationID: id,
        dedupeKey: "error.\(id)",
        presentation: .actionableError,
        severity: .error,
        lifetime: .persistent,
        symbol: "exclamationmark.circle",
        title: sanitized.title,
        detail: sanitized.detail,
        action: retry.map { FeedbackAction(id: "retry", title: "Retry", handler: $0) },
        dismissible: true
      )

    case .taskMoveFailed(let operationID, let count, let detail, let retry):
      let opID = operationID ?? "task.move"
      let safeCount = max(1, count)
      let title =
        safeCount == 1
        ? String(localized: "Couldn't move task")
        : String(localized: "Couldn't move \(safeCount) tasks")
      return FeedbackItem(
        operationID: opID,
        dedupeKey: "error.\(opID)",
        presentation: .actionableError,
        severity: .error,
        scope: .operation(opID),
        lifetime: .persistent,
        symbol: "exclamationmark.circle",
        title: title,
        detail: nonEmpty(detail),
        action: retry.map {
          FeedbackAction(id: "retry", title: String(localized: "Retry"), handler: $0)
        },
        dismissible: true
      )

    case .invalidPropertyInput(let documentID, let field, let message):
      let scope: FeedbackScope = documentID.map { .document($0) } ?? .workspace
      let title =
        field.map { String(localized: "Check the \($0) value") }
        ?? String(localized: "Check this value")
      return FeedbackItem(
        dedupeKey: inlinePropertyKey(documentID: documentID, field: field),
        presentation: .inline,
        severity: .error,
        scope: scope,
        lifetime: .persistent,
        symbol: "exclamationmark.circle",
        title: title,
        detail: nonEmpty(message),
        dismissible: false
      )

    case .notificationsDenied(let feature, let openSettings):
      let detail: String
      let actionTitle: String
      switch feature {
      case .focus:
        detail = "You won't receive a notification when the timer ends."
        actionTitle = "Enable in System Settings"
      default:
        detail = "Allow notifications in System Settings to receive reminders."
        actionTitle = "Open System Settings"
      }
      return FeedbackItem(
        dedupeKey: "notice.notifications.\(feature.rawValue)",
        presentation: .contextualNotice,
        severity: .warning,
        scope: .feature(feature),
        lifetime: .persistent,
        symbol: "bell.slash",
        title: "Notifications disabled",
        detail: detail,
        action: FeedbackAction(title: actionTitle, handler: openSettings),
        dismissible: false
      )

    case .syncConflict(let detail, let resolve):
      return FeedbackItem(
        dedupeKey: "notice.sync.conflict",
        presentation: .contextualNotice,
        severity: .warning,
        scope: .feature(.sync),
        lifetime: .persistent,
        symbol: "exclamationmark.triangle",
        title: "Sync conflict",
        detail: detail,
        action: resolve.map { FeedbackAction(title: "Review", handler: $0) },
        dismissible: false
      )

    case .documentRecoveryRequired(let documentID, let detail, let recover):
      return FeedbackItem(
        dedupeKey: documentRecoveryKey(documentID),
        presentation: .contextualNotice,
        severity: .warning,
        scope: .document(documentID),
        lifetime: .persistent,
        symbol: "exclamationmark.triangle",
        title: String(localized: "Document needs review"),
        detail: nonEmpty(detail)
          ?? String(
            localized:
              "This document is temporarily read-only. Review recovery options to continue."
          ),
        action: recover.map {
          FeedbackAction(id: "recovery.review", title: String(localized: "Review…"), handler: $0)
        },
        dismissible: false
      )

    case .syncAccountChanged(let detail, let action):
      return syncStatusItem(
        dedupeKey: "status.sync.accountChanged",
        title: String(localized: "Sync paused"),
        detail: nonEmpty(detail)
          ?? String(
            localized:
              "Sync paused because the Apple Account changed. Switch back to the account this library used to sync, then choose Sync Now."
          ),
        symbol: "person.icloud",
        action: action
      )

    case .syncUnavailable(let detail, _, let retry):
      return syncStatusItem(
        dedupeKey: "status.sync.unavailable",
        title: String(localized: "Sync unavailable"),
        detail: nonEmpty(detail)
          ?? String(
            localized:
              "Sync is temporarily unavailable. Haru will keep your changes on this device and try again."
          ),
        symbol: "wifi.slash",
        action: retry.map {
          FeedbackAction(id: "retry", title: String(localized: "Retry"), handler: $0)
        }
      )

    // Handled directly by FeedbackCenter state mutations
    case .notificationsAllowed, .syncConflictResolved, .statusChanged,
      .syncAvailable, .invalidPropertyResolved, .documentRecoveryResolved,
      .encryptionKeyUnavailable, .confirmDestructive, .progressStarted, .progressFinished:
      return nil
    }
  }
}
