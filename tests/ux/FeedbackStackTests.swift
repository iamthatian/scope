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
    testVisibleStackCapAndPendingPromotion()
    testPriorityPreventsErrorEviction()
    testStaleRoutinePendingExpiration()
    testRapidTaskCompletionAggregationAndCombinedUndo()
    testDuplicateErrorConsolidation()
    testInPlaceProgressMorphingPreservesIdentity()
    testDeferredInsertionDuringInteraction()
    testTimersStartOnlyWhenVisibleAndPauseOnInteraction()
    testSilenceAndNotificationDenialPolicy()
    print("PASS FeedbackStackTests")
  }

  static func makeCenter() -> FeedbackCenter {
    let center = FeedbackCenter()
    center.announcementsEnabled = false
    return center
  }

  // 1. Maximum 3 visible cards, newest at front (index 0), 4th enters pending and promotes on dismiss.
  static func testVisibleStackCapAndPendingPromotion() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    let id1 = center.info("First", now: t0)
    let id2 = center.info("Second", now: t0.advanced(by: .milliseconds(100)))
    let id3 = center.info("Third", now: t0.advanced(by: .milliseconds(200)))
    let id4 = center.info("Fourth", now: t0.advanced(by: .milliseconds(300)))

    check(center.visibleToasts.count == 3, "Visible stack must cap at 3 cards")
    check(center.visibleToasts.map(\.id) == [id3, id2, id1], "Newest toast must be at front (index 0)")
    check(center.pendingToastCount == 1, "Fourth toast must wait in pending queue")
    check(!center.hasActiveTimer(for: id4), "Pending toast timer must NOT start until visible")

    center.dismissToast(id: id3, now: t0.advanced(by: .milliseconds(400)))
    check(center.visibleToasts.count == 3, "Dismissing one card promotes next pending card")
    check(center.visibleToasts[0].id == id4, "Promoted toast enters front of stack")
    check(center.pendingToastCount == 0, "Pending queue is now empty")
    check(center.hasActiveTimer(for: id4), "Timer starts once promoted toast becomes visible")
  }

  // 2. Important/critical errors are never evicted by routine messages and surface ahead of routine cards.
  static func testPriorityPreventsErrorEviction() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    let _ = center.info("Copied 1", now: t0)
    let _ = center.info("Copied 2", now: t0.advanced(by: .milliseconds(50)))
    let _ = center.info("Copied 3", now: t0.advanced(by: .milliseconds(100)))

    let errID = center.error(
      "Couldn't upload attachment",
      description: "Your file is still available locally.",
      now: t0.advanced(by: .milliseconds(150))
    )

    check(center.visibleToasts.count == 3, "Stack stays capped at 3")
    check(center.visibleToasts[0].id == errID, "Critical error surfaces at front over routine toasts")
    check(center.pendingToastCount == 1, "Demoted routine toast moves to pending queue")

    // Flood with routine successes; the error must remain visible.
    for i in 0..<20 {
      _ = center.info("Routine \(i)", now: t0.advanced(by: .milliseconds(200 + i * 10)))
    }
    check(
      center.visibleToasts.contains(where: { $0.id == errID }),
      "Critical error must never be evicted by routine messages"
    )
    check(center.pendingToastCount <= ToastQueue.defaultMaxPending, "Pending queue stays bounded")
  }

  // 3. Routine messages in the pending queue expire when stale.
  static func testStaleRoutinePendingExpiration() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    let _ = center.error("Error 1", now: t0)
    let _ = center.error("Error 2", now: t0.advanced(by: .milliseconds(10)))
    let err3 = center.error("Error 3", now: t0.advanced(by: .milliseconds(20)))
    let _ = center.info("Stale link copied", now: t0.advanced(by: .milliseconds(30)))

    check(center.pendingToastCount == 1, "Routine toast queued behind 3 errors")

    // Advance beyond staleRoutineAge (15s) and dismiss an error.
    center.dismissToast(id: err3, now: t0.advanced(by: .seconds(20)))
    check(center.pendingToastCount == 0, "Stale routine message pruned from pending queue")
    check(center.visibleToasts.count == 2, "Stale routine message not promoted after expiration")
  }

  // 4. Compatible operations within 800 ms aggregate into one toast with combined LIFO Undo.
  static func testRapidTaskCompletionAggregationAndCombinedUndo() {
    let center = makeCenter()
    let t0 = ContinuousClock.now
    var undone: [String] = []

    center.post(.taskCompleted(title: "Alpha") { undone.append("Alpha") }, now: t0)
    let initialID = center.visibleToasts.first?.id
    check(initialID != nil, "First completion creates toast")
    check(center.visibleToasts[0].title == "Task completed", "Single completion title")
    check(center.visibleToasts[0].description == "Alpha", "Single completion subtitle")

    center.post(
      .taskCompleted(title: "Beta") { undone.append("Beta") },
      now: t0.advanced(by: .milliseconds(250))
    )
    center.post(
      .taskCompleted(title: "Gamma") { undone.append("Gamma") },
      now: t0.advanced(by: .milliseconds(500))
    )

    check(center.visibleToasts.count == 1, "Rapid completions aggregate into a single card")
    check(center.visibleToasts[0].id == initialID, "Aggregated toast keeps stable identity")
    check(center.visibleToasts[0].title == "3 tasks completed", "Aggregated title shows count")
    check(center.visibleToasts[0].description == nil, "Aggregated toast clears single-item subtitle")

    guard let action = center.visibleToasts[0].action else {
      check(false, "Aggregated toast must retain combined Undo action")
      return
    }
    center.performAction(action, for: center.visibleToasts[0])
    check(undone == ["Gamma", "Beta", "Alpha"], "Combined Undo unwinds in LIFO order")
    check(center.visibleToasts.isEmpty, "Transient toast dismisses after Undo")
  }

  // 5. Ten identical attachment upload failures consolidate into a single error toast.
  static func testDuplicateErrorConsolidation() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    for i in 0..<10 {
      center.post(
        .attachmentUploadFailed(detail: "Your file is still available locally."),
        now: t0.advanced(by: .milliseconds(i * 50))
      )
    }

    check(center.visibleToasts.count == 1, "Duplicate errors consolidate into one toast")
    check(center.pendingToastCount == 0, "No duplicate errors queued")
    check(center.visibleToasts[0].duplicateCount == 10, "Tracks exact duplicate count")
    check(
      center.visibleToasts[0].displayTitle == "Couldn't upload attachment (10)",
      "Displays consolidated error count"
    )
  }

  // 6. Long-running operations morph a single toast in place without changing its identity.
  static func testInPlaceProgressMorphingPreservesIdentity() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    let handle = center.progress("Exporting notebook…", now: t0)
    check(center.visibleToasts.count == 1, "Progress toast visible")
    check(center.visibleToasts[0].id == handle.id, "Handle matches toast ID")
    check(center.visibleToasts[0].progress == .indeterminate, "Starts indeterminate")
    check(!center.hasActiveTimer(for: handle.id), "Progress toast is persistent (no auto-dismiss)")

    handle.update(progress: 0.65)
    check(center.visibleToasts.count == 1, "Still single toast")
    check(center.visibleToasts[0].id == handle.id, "Same identity after progress update")
    check(center.visibleToasts[0].progress == .determinate(0.65), "Updated determinate progress")

    handle.succeed("Notebook exported", action: FeedbackAction(title: "Show in Finder") {})
    check(center.visibleToasts.count == 1, "Still single toast after completion morph")
    check(center.visibleToasts[0].id == handle.id, "Same identity after completion morph")
    check(center.visibleToasts[0].progress == nil, "Progress cleared on success")
    check(center.visibleToasts[0].severity == .success, "Morphed to success severity")
    check(center.visibleToasts[0].title == "Notebook exported", "Morphed title")
    check(center.hasActiveTimer(for: handle.id), "Expiration timer starts once morphed to success")
  }

  // 7. New toasts arriving during user interaction are deferred so action targets never jump.
  static func testDeferredInsertionDuringInteraction() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    let id1 = center.success("First", undo: {}, now: t0)
    center.setInteraction(.hovered, active: true, now: t0.advanced(by: .milliseconds(50)))

    let id2 = center.info("Arrived during hover", now: t0.advanced(by: .milliseconds(100)))
    check(center.visibleToasts.map(\.id) == [id1], "Visible stack does not shift during hover")
    check(center.pendingToastCount == 1, "Deferred toast counted as pending")
    check(!center.hasActiveTimer(for: id2), "Deferred toast timer has not started")

    center.setInteraction(.hovered, active: false, now: t0.advanced(by: .milliseconds(300)))
    check(center.visibleToasts.map(\.id) == [id2, id1], "Deferred toast flushes once hover ends")
    check(center.hasActiveTimer(for: id2), "Timer starts after flush into visible stack")
  }

  // 8. Whole-stack timer pause when expanded, focused, or window inactive.
  static func testTimersStartOnlyWhenVisibleAndPauseOnInteraction() {
    let center = makeCenter()
    let t0 = ContinuousClock.now

    let id1 = center.info("One", now: t0)
    let id2 = center.info("Two", now: t0.advanced(by: .milliseconds(50)))
    check(center.hasActiveTimer(for: id1) && center.hasActiveTimer(for: id2), "Visible timers active")
    check(!center.isTimersPaused, "Timers running initially")

    center.setInteraction(.windowInactive, active: true, now: t0.advanced(by: .milliseconds(100)))
    check(center.isTimersPaused, "Timers pause when window becomes inactive")

    center.setInteraction(.windowInactive, active: false, now: t0.advanced(by: .milliseconds(500)))
    check(!center.isTimersPaused, "Timers resume when window becomes active")

    center.isExpanded = true
    check(center.isTimersPaused, "Timers pause while stack is expanded")

    center.isExpanded = false
    check(!center.isTimersPaused, "Timers resume when stack collapses")
  }

  // 9. Routine operations stay silent and notification denial never surfaces as a global error toast.
  static func testSilenceAndNotificationDenialPolicy() {
    let center = makeCenter()
    center.post(.taskCreatedVisibly)
    center.post(.taskPropertyChanged)
    center.post(.noteEdited)
    center.post(.journalAutosaved)
    center.post(.focusStarted)
    center.post(.rawSystemError("Notifications are not allowed for this application"))

    check(center.visibleToasts.isEmpty, "Routine events and notification denials must stay quiet")
  }
}
