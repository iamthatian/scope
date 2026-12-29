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
  static func sanitizeError(_ raw: String) -> (title: String, detail: String?) {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return ("Something went wrong", "Please try again.")
    }
    if trimmed.hasPrefix("Unsaved changes.") {
      return ("Couldn't save changes", "Your edits are still available locally.")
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
      return ("Couldn't complete operation", "Your local data is unchanged.")
    }
    return (trimmed, nil)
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
        priority: .normal,
        lifetime: .confirmation,
        symbol: "checkmark.circle.fill",
        title: "Task created in \(destination)",
        detail: filtered ? "This task is outside the current filtered view." : nil,
        action: FeedbackAction(title: "Open", handler: open)
      )

    case .taskCompleted(let title, let undo):
      let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
      let display = cleanTitle.isEmpty ? "Task completed" : "Task completed"
      let detail = cleanTitle.isEmpty ? nil : cleanTitle
      return FeedbackItem(
        dedupeKey: "task.completed",
        presentation: .toast,
        severity: .success,
        priority: .normal,
        lifetime: .undoable,
        symbol: "checkmark.circle.fill",
        title: display,
        detail: detail,
        action: FeedbackAction(id: "undo", title: "Undo", handler: undo),
        aggregation: ToastAggregation(
          key: "task.completed",
          itemCount: 1,
          combineActions: true
        ) { count in
          count == 1 ? "Task completed" : "\(count) tasks completed"
        }
      )

    case .taskReopened(let title, let undo):
      let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
      let detail = cleanTitle.isEmpty ? nil : cleanTitle
      return FeedbackItem(
        dedupeKey: "task.reopened",
        presentation: .toast,
        severity: .neutral,
        priority: .normal,
        lifetime: .undoable,
        symbol: "arrow.uturn.backward.circle",
        title: "Task reopened",
        detail: detail,
        action: FeedbackAction(id: "undo", title: "Undo", handler: undo),
        aggregation: ToastAggregation(
          key: "task.reopened",
          itemCount: 1,
          combineActions: true
        ) { count in
          count == 1 ? "Task reopened" : "\(count) tasks reopened"
        }
      )

    case .itemsTrashed(let count, let singular, let plural, let undo):
      let safeCount = max(1, count)
      let title =
        safeCount == 1
        ? "\(singular.capitalized) moved to Trash"
        : "\(safeCount) \(plural) moved to Trash"
      return FeedbackItem(
        dedupeKey: "items.trashed.\(singular)",
        presentation: .toast,
        severity: .neutral,
        priority: .normal,
        lifetime: .undoable,
        symbol: "trash",
        title: title,
        action: FeedbackAction(id: "undo", title: "Undo", handler: undo),
        aggregation: ToastAggregation(
          key: "items.trashed.\(singular)",
          itemCount: safeCount,
          combineActions: true
        ) { total in
          total == 1
            ? "\(singular.capitalized) moved to Trash"
            : "\(total) \(plural) moved to Trash"
        }
      )

    case .collectionTrashed(let label, let undo):
      return FeedbackItem(
        dedupeKey: "collection.trashed",
        presentation: .toast,
        severity: .neutral,
        priority: .normal,
        lifetime: .undoable,
        symbol: "trash",
        title: "\(label) moved to Trash",
        action: FeedbackAction(id: "undo", title: "Undo", handler: undo)
      )

    case .itemsMoved(let count, let singular, let plural, let destination, let undo):
      let safeCount = max(1, count)
      let format: (Int) -> String = { total in
        let subject = total == 1 ? singular.capitalized : "\(total) \(plural)"
        if let destination, !destination.isEmpty {
          return "\(subject) moved to \(destination)"
        }
        return "\(subject) moved"
      }
      return FeedbackItem(
        dedupeKey: "items.moved.\(singular).\(destination ?? "")",
        presentation: .toast,
        severity: .neutral,
        priority: .normal,
        lifetime: .undoable,
        symbol: "folder",
        title: format(safeCount),
        action: FeedbackAction(id: "undo", title: "Undo", handler: undo),
        aggregation: ToastAggregation(
          key: "items.moved.\(singular).\(destination ?? "")",
          itemCount: safeCount,
          combineActions: true,
          formatTitle: format
        )
      )

    case .linkCopied(let count):
      let safeCount = max(1, count)
      let title = safeCount > 1 ? "\(safeCount) links copied" : "Link copied"
      return FeedbackItem(
        dedupeKey: "clipboard.link",
        presentation: .toast,
        severity: .info,
        priority: .routine,
        lifetime: .information,
        symbol: "link",
        title: title,
        consolidateDuplicates: true
      )

    case .documentExported(let title, let showInFinder):
      return FeedbackItem(
        dedupeKey: "document.exported",
        presentation: .toast,
        severity: .success,
        priority: .normal,
        lifetime: .confirmation,
        symbol: "arrow.up.doc",
        title: title,
        action: showInFinder.map { FeedbackAction(id: "show-in-finder", title: "Show in Finder", handler: $0) }
      )

    case .focusSessionFinished(let title):
      return FeedbackItem(
        dedupeKey: "focus.finished",
        presentation: .toast,
        severity: .success,
        priority: .important,
        lifetime: .confirmation,
        symbol: "checkmark.circle",
        title: title
      )

    case .attachmentUploadFailed(let detail, let retry):
      return FeedbackItem(
        dedupeKey: "attachment.upload.failed",
        presentation: .actionableError,
        severity: .error,
        priority: .critical,
        lifetime: .persistent,
        symbol: "exclamationmark.circle",
        title: "Couldn't upload attachment",
        detail: detail ?? "Your file is still available locally.",
        action: retry.map { FeedbackAction(id: "retry", title: "Retry", handler: $0) },
        consolidateDuplicates: true
      )

    case .recoverableError(let title, let detail, let retry):
      return FeedbackItem(
        dedupeKey: "error.\(title)",
        presentation: .actionableError,
        severity: .error,
        priority: .critical,
        lifetime: .persistent,
        symbol: "exclamationmark.circle",
        title: title,
        detail: detail,
        action: retry.map { FeedbackAction(id: "retry", title: "Retry", handler: $0) },
        consolidateDuplicates: true
      )

    case .rawSystemError(let raw, let retry):
      guard !isNotificationDenialMessage(raw) else { return nil }
      let sanitized = sanitizeError(raw)
      return FeedbackItem(
        dedupeKey: "error.raw.\(sanitized.title)",
        presentation: .actionableError,
        severity: .error,
        priority: .critical,
        lifetime: .persistent,
        symbol: "exclamationmark.circle",
        title: sanitized.title,
        detail: sanitized.detail,
        action: retry.map { FeedbackAction(id: "retry", title: "Retry", handler: $0) },
        consolidateDuplicates: true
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
        priority: .important,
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
        priority: .important,
        scope: .feature(.sync),
        lifetime: .persistent,
        symbol: "exclamationmark.triangle",
        title: "Sync conflict",
        detail: detail,
        action: resolve.map { FeedbackAction(title: "Review", handler: $0) },
        dismissible: false
      )

    // Handled directly by FeedbackCenter state mutations
    case .notificationsAllowed, .syncConflictResolved, .statusChanged,
      .encryptionKeyUnavailable, .confirmDestructive, .progressStarted, .progressFinished:
      return nil
    }
  }
}
