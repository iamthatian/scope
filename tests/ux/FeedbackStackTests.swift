import Foundation
import SwiftUI

enum HaruSemantic {
  static let done = Color.green
  static let waiting = Color.orange
  static let overdue = Color.red
  static let divider = Color.secondary.opacity(0.2)
}

private func check(
  _ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line
) {
  if !condition {
    fputs("FAIL \(file):\(line): \(message)\n", stderr)
    exit(1)
  }
}

@main
@MainActor
struct FeedbackStackTests {
  static func main() {
    testSilentRoutineAndNotificationDenialPolicy()
    testSingleTransientReplacementNoStaleReplay()
    testExplicitBulkOperationSummary()
    testUndoReceiptIdentityAndInvalidation()
    testIndependentOperationErrorOwnership()
    testDuplicateOperationErrorConsolidation()
    testInPlaceProgressMorphingPreservesIdentity()
    testStableActionTargetsDuringInteraction()
    testTimersPauseOnInteractionAndWindowInactive()
    testHonestErrorSanitization()
    testMultiWindowRouting()
    print("PASS FeedbackStackTests")
  }

  static func makeCenter() -> FeedbackCenter {
    let center = FeedbackCenter()
    center.announcementsEnabled = false
    return center
  }

  // 1. Routine operations stay silent and notification denial never surfaces as a global error toast.
  static func testSilentRoutineAndNotificationDenialPolicy() {
    let center = makeCenter()
    center.post(.taskCreatedVisibly)
    center.post(.taskPropertyChanged)
    center.post(.noteEdited)
    center.post(.journalAutosaved)
    center.post(.focusStarted)
    center.post(.rawSystemError("Notifications are not allowed for this application"))

    check(center.transient == nil, "Routine events and notification denials must stay quiet")
    check(center.activeOperations.isEmpty, "No operation errors should be created for notification denial")
  }

  // 2. One transient toast at a time; newer routine toasts replace older ones with no backlog replay.
  static func testSingleTransientReplacementNoStaleReplay() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    let id1 = center.info("First", now: t0)
    let id2 = center.info("Second", now: t0.advanced(by: .milliseconds(100)))
    let id3 = center.info("Third", now: t0.advanced(by: .milliseconds(200)))

    check(center.transient?.id == id3, "Latest transient toast replaces previous ones")
    check(center.displayedToasts.count == 1, "Only one transient toast is displayed")
    check(!center.hasActiveTimer(for: id1) && !center.hasActiveTimer(for: id2), "Replaced timers are cancelled")
    check(center.hasActiveTimer(for: id3), "Active transient toast has timer")

    center.dismissToast(id: id3)
    check(center.transient == nil, "Dismissing active transient leaves no stale backlog replay")
    check(center.displayedToasts.isEmpty, "No queued historical messages appear")
  }

  // 3. Explicit bulk completion emits one concise single-line summary toast with Undo.
  static func testExplicitBulkOperationSummary() {
    let center = makeCenter()
    let t0 = ContinuousClock.now
    var undone = false
    let receipt = UndoReceipt(operationID: UUID(), affectedIDs: [UUID(), UUID(), UUID()], action: "complete")

    center.post(
      .tasksBulkCompleted(count: 3, undo: { undone = true }, receipt: receipt),
      now: t0
    )

    guard let toast = center.transient else {
      check(false, "Bulk completion must present one summary toast")
      return
    }
    check(toast.title == "3 tasks completed", "Bulk summary shows exact count")
    check(toast.description == nil, "Bulk summary stays compact and single-line")
    check(!toast.dismissible, "Routine undoable toast omits routine dismiss button")
    check(toast.undoReceipt == receipt, "Toast carries transaction UndoReceipt")
    check(toast.lifetime == .undoable, "Undoable toast uses 8s lifetime")

    guard let action = toast.action else {
      check(false, "Bulk summary must expose Undo action")
      return
    }
    center.performAction(action, for: toast)
    check(undone, "Undo action executes once for the bulk transaction")
    check(center.transient == nil, "Transient toast dismisses after Undo")
  }

  // 4. Undo receipts invalidate when a subsequent operation commits.
  static func testUndoReceiptIdentityAndInvalidation() {
    let center = makeCenter()
    let t0 = ContinuousClock.now
    let receiptA = UndoReceipt(operationID: UUID(), affectedIDs: [UUID()], action: "trash")
    let opB = UUID()

    center.post(
      .itemsTrashed(count: 1, singular: "task", plural: "tasks", undo: {}, receipt: receiptA),
      now: t0
    )
    check(center.transient?.undoReceipt == receiptA, "Trash toast tracks receipt A")

    // Keeping the same top operation preserves the toast.
    center.invalidateUndo(unlessTopOperationID: receiptA.operationID)
    check(center.transient?.undoReceipt == receiptA, "Top receipt remains valid")

    // An intervening mutation B invalidates receipt A's toast.
    center.invalidateUndo(unlessTopOperationID: opB)
    check(center.transient == nil, "Stale undo toast is invalidated once superseded")
  }

  // 5. Operation-scoped errors have independent ownership and are never evicted by routine toasts.
  static func testIndependentOperationErrorOwnership() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    center.post(.rawSystemError(id: "library.error", "Save failed"), now: t0)
    center.post(.rawSystemError(id: "phone.sync", "Sync failed"), now: t0.advanced(by: .milliseconds(50)))

    // Flood with routine transient messages; neither operation error may be evicted.
    for i in 0..<10 {
      _ = center.info("Copied \(i)", now: t0.advanced(by: .milliseconds(100 + i * 20)))
    }
    check(center.operations["library.error"] != nil, "library.error survives routine toasts")
    check(center.operations["phone.sync"] != nil, "phone.sync survives routine toasts")
    check(center.transient?.title == "Copied 9", "Transient toast still tracks latest routine message")

    // Clearing one operation clears only that failure.
    center.clearOperation(id: "phone.sync")
    check(center.operations["phone.sync"] == nil, "Cleared operation is removed")
    check(center.operations["library.error"] != nil, "Unrelated operation error remains intact")

    // Dismissing the remaining error removes its presentation cleanly.
    let libErrID = center.operations["library.error"]!.id
    center.dismissToast(id: libErrID)
    check(center.operations["library.error"] == nil, "Dismissed error presentation is removed")
  }

  // 6. Repeated identical failures for the same operation ID consolidate in place.
  static func testDuplicateOperationErrorConsolidation() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    for i in 0..<10 {
      center.post(
        .attachmentUploadFailed(id: "attachment.upload", detail: "Destination unavailable."),
        now: t0.advanced(by: .milliseconds(i * 50))
      )
    }

    check(center.activeOperations.count == 1, "Repeated identical errors consolidate into one operation entry")
    check(center.activeOperations[0].duplicateCount == 10, "Tracks exact duplicate count")
    check(
      center.activeOperations[0].displayTitle == "Couldn't upload attachment (10)",
      "Displays consolidated error count"
    )
    check(center.activeOperations[0].dismissible, "Persistent error remains dismissible")
  }

  // 7. Long-running operations morph in place while preserving identity.
  static func testInPlaceProgressMorphingPreservesIdentity() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    let handle = center.progress(id: "export.notebook", "Exporting notebook…", now: t0)
    check(center.activeOperations.count == 1, "Progress operation is active")
    check(center.activeOperations[0].id == handle.id, "Handle matches toast ID")
    check(center.activeOperations[0].progress == .indeterminate, "Starts indeterminate")
    check(!center.hasActiveTimer(for: handle.id), "Progress toast is persistent (no auto-dismiss)")

    handle.update(progress: 0.64)
    check(center.activeOperations[0].id == handle.id, "Same identity after progress update")
    check(center.activeOperations[0].progress == .determinate(0.64), "Updated determinate progress")

    handle.succeed("Notebook exported", action: FeedbackAction(title: "Show in Finder") {})
    check(center.activeOperations.count == 1, "Still single operation after completion morph")
    check(center.activeOperations[0].id == handle.id, "Same identity after completion morph")
    check(center.activeOperations[0].progress == nil, "Progress cleared on success")
    check(center.activeOperations[0].severity == .success, "Morphed to success severity")
    check(center.activeOperations[0].title == "Notebook exported", "Morphed title")
    check(center.hasActiveTimer(for: handle.id), "Expiration timer starts once morphed to success")
  }

  // 8. Hovering or focusing a toast keeps its action target stationary until interaction ends.
  static func testStableActionTargetsDuringInteraction() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    let id1 = center.success("4 tasks moved to Trash", undo: {}, now: t0)
    center.setInteraction(.hovered, active: true, now: t0.advanced(by: .milliseconds(50)))

    let id2 = center.info("Link copied", now: t0.advanced(by: .milliseconds(100)))
    check(center.transient?.id == id1, "Current toast does not jump while hovered")
    check(!center.hasActiveTimer(for: id2), "Deferred toast timer has not started yet")

    center.setInteraction(.hovered, active: false, now: t0.advanced(by: .milliseconds(300)))
    check(center.transient?.id == id2, "Latest deferred transient applies once hover ends")
    check(center.hasActiveTimer(for: id2), "Timer starts once applied")
  }

  // 9. Timers suspend during hover, keyboard focus, and window inactivity.
  static func testTimersPauseOnInteractionAndWindowInactive() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    let id = center.info("Link copied", now: t0)
    check(center.hasActiveTimer(for: id), "Visible toast timer starts")
    check(!center.isTimersPaused, "Timers running initially")

    center.setInteraction(.windowInactive, active: true, now: t0.advanced(by: .milliseconds(100)))
    check(center.isTimersPaused, "Timers pause when window becomes inactive")

    center.setInteraction(.windowInactive, active: false, now: t0.advanced(by: .milliseconds(500)))
    check(!center.isTimersPaused, "Timers resume when window becomes active")

    center.setInteraction(.focused, active: true, now: t0.advanced(by: .milliseconds(600)))
    check(center.isTimersPaused, "Timers pause while keyboard focused")

    center.setInteraction(.focused, active: false, now: t0.advanced(by: .milliseconds(900)))
    check(!center.isTimersPaused, "Timers resume when focus leaves")
  }

  // 10. Error sanitization does not promise unchanged local data from raw string matching.
  static func testHonestErrorSanitization() {
    let sanitized = FeedbackPolicy.sanitizeError("The operation couldn't be completed. (NSCocoaErrorDomain error 512.)")
    check(sanitized.title == "Couldn't complete operation", "Sanitizes NSCocoaErrorDomain title")
    check(
      !(sanitized.detail?.localizedCaseInsensitiveContains("unchanged") ?? false),
      "Does not claim local data is unchanged solely from string matching"
    )
  }

  // 11. Multi-window routing delivers feedback to the initiating secondary window when active.
  static func testMultiWindowRouting() {
    let main = makeCenter()
    let secondary = makeCenter()
    let t0 = ContinuousClock.now

    main.setActiveWindowCenter(secondary)
    let receipt = UndoReceipt(operationID: UUID(), affectedIDs: [UUID()], action: "trash")
    main.post(
      .itemsTrashed(count: 1, singular: "note", plural: "notes", undo: {}, receipt: receipt),
      now: t0
    )

    check(main.transient == nil, "Main window stays clear when secondary window initiated the action")
    check(secondary.transient?.title == "Note moved to Trash", "Secondary window receives the toast")

    // Undo invalidation propagates to the active secondary window.
    main.invalidateUndo(unlessTopOperationID: UUID())
    check(secondary.transient == nil, "Undo invalidation clears stale receipt in secondary window")

    main.clearActiveWindowCenter(secondary)
    main.post(.linkCopied(count: 1), now: t0.advanced(by: .milliseconds(100)))
    check(main.transient?.title == "Link copied", "Main window receives feedback once secondary resigns key")
    check(secondary.transient == nil, "Inactive secondary window does not receive main window feedback")
  }
}
