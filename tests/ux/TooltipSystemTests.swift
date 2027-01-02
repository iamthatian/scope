import AppKit
import CoreGraphics
import Foundation

enum Kind: String, CaseIterable {
  case tasks = "Tasks"
  case notes = "Notes"
  case journal = "Journal"
  var stamp: NSColor { .controlAccentColor }
}

private func check(
  _ condition: Bool, _ message: String, file: StaticString = #file, line: UInt = #line
) {
  if !condition {
    fputs("FAIL \(file):\(line): \(message)\n", stderr)
    exit(1)
  }
}

/// Deterministic virtual clock for testing exact tooltip delays, grace periods, and cancellation
/// without wall-clock sleeps or flakiness.
@MainActor
final class VirtualTooltipClock {
  private(set) var current: ContinuousClock.Instant = ContinuousClock.now
  private(set) var recordedDelays: [Duration] = []

  private struct Waiter {
    let deadline: ContinuousClock.Instant
    let continuation: CheckedContinuation<Void, Error>
  }

  private var waiters: [UUID: Waiter] = [:]
  private var waking = Set<UUID>()

  func now() -> ContinuousClock.Instant {
    current
  }

  func sleep(_ duration: Duration) async throws {
    recordedDelays.append(duration)
    let id = UUID()
    defer { waking.remove(id) }
    let deadline = current.advanced(by: duration)
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
        } else {
          waiters[id] = Waiter(deadline: deadline, continuation: continuation)
        }
      }
    } onCancel: {
      Task { @MainActor in
        if let waiter = self.waiters.removeValue(forKey: id) {
          waiter.continuation.resume(throwing: CancellationError())
        }
      }
    }
  }

  func advance(by duration: Duration) async {
    current = current.advanced(by: duration)
    let readyIDs = waiters.filter { $0.value.deadline <= current }.map(\.key)
    for id in readyIDs {
      if let waiter = waiters.removeValue(forKey: id) {
        waking.insert(id)
        waiter.continuation.resume()
      }
    }
    // A resumed sleep can still be queued behind this test on the MainActor.
    // Wait for the actual continuations before inspecting tooltip state.
    let limit = ContinuousClock.now.advanced(by: .seconds(2))
    while !waking.isEmpty && ContinuousClock.now < limit { await Task.yield() }
    check(waking.isEmpty, "virtual timer did not resume")
    await settle()
  }

  func settle() async {
    // Give already enqueued MainActor requests and timer continuations a
    // turn before advancing virtual time. Yielding can resume this same task.
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async { continuation.resume() }
    }
  }
}

@main
@MainActor
struct TooltipSystemTests {
  static func main() async {
    await testInitialAndSubsequentDelays()
    await testPendingCancellationOnExitAndRapidMovement()
    await testExitGraceAndBubbleHover()
    await testAnchorDeletionAndInvalidation()
    await testEligibilityAtDelivery()
    await testEscapeSuppressionAndReentry()
    await testActivationPopoverDragAndWindowDismissal()
    await testMultiWindowIndependence()
    testPlacementSolverFlippingAndClamping()
    testShortcutParsingAndLiveRemapping()
    testTruncationDetector()
    print("PASS TooltipSystemTests")
  }

  static func makeCoordinator(_ clock: VirtualTooltipClock) -> TooltipCoordinator {
    let coordinator = TooltipCoordinator(
      policy: .default,
      now: { clock.now() },
      sleep: { try await clock.sleep($0) }
    )
    coordinator.updateContainerBounds(CGRect(x: 0, y: 0, width: 1000, height: 700))
    return coordinator
  }

  static func testInitialAndSubsequentDelays() async {
    let clock = VirtualTooltipClock()
    let coordinator = makeCoordinator(clock)
    let rectA = CGRect(x: 40, y: 40, width: 28, height: 28)
    let rectB = CGRect(x: 74, y: 40, width: 28, height: 28)

    // 1. Initial hover uses 500 ms delay.
    coordinator.request(
      id: "A",
      content: HaruTooltipContent(title: "Toggle sidebar"),
      anchorRect: rectA,
      groupID: "toolbar"
    )
    await clock.settle()
    check(clock.recordedDelays.last == .milliseconds(500), "initial hover should wait 500 ms")
    check(!coordinator.phase.isVisible, "tooltip should not be visible before 500 ms")

    await clock.advance(by: .milliseconds(499))
    check(!coordinator.phase.isVisible, "tooltip should still be pending at 499 ms")

    await clock.advance(by: .milliseconds(1))
    check(coordinator.phase.visibleRequest?.id == AnyHashable("A"), "tooltip A should be visible at 500 ms")

    // 2. Moving to adjacent control B in the same group uses 100 ms delay.
    coordinator.request(
      id: "B",
      content: HaruTooltipContent(title: "Search"),
      anchorRect: rectB,
      groupID: "toolbar"
    )
    await clock.settle()
    check(clock.recordedDelays.last == .milliseconds(100), "adjacent hover should wait 100 ms")

    await clock.advance(by: .milliseconds(100))
    check(coordinator.phase.visibleRequest?.id == AnyHashable("B"), "tooltip B should be visible after 100 ms")

    // 3. Dismissing and re-hovering after the 600 ms grace period resets to 500 ms initial delay.
    coordinator.dismiss(reason: .pointerExit)
    await clock.advance(by: .milliseconds(700))
    coordinator.request(
      id: "A",
      content: HaruTooltipContent(title: "Toggle sidebar"),
      anchorRect: rectA,
      groupID: "toolbar"
    )
    await clock.settle()
    check(clock.recordedDelays.last == .milliseconds(500), "after 600 ms grace period, delay resets to 500 ms")
  }

  static func testPendingCancellationOnExitAndRapidMovement() async {
    let clock = VirtualTooltipClock()
    let coordinator = makeCoordinator(clock)
    let rectA = CGRect(x: 40, y: 40, width: 28, height: 28)
    let rectB = CGRect(x: 80, y: 40, width: 28, height: 28)

    // Pointer enters A, then exits before delay completes.
    coordinator.request(id: "A", content: HaruTooltipContent(title: "A"), anchorRect: rectA)
    await clock.settle()
    await clock.advance(by: .milliseconds(250))
    coordinator.pointerExited(id: "A")
    await clock.advance(by: .milliseconds(400))
    check(coordinator.phase == .idle, "cancelled pending tooltip A must never appear")

    // Rapid sweep across A -> B -> exit never leaves a queued tooltip.
    coordinator.request(id: "A", content: HaruTooltipContent(title: "A"), anchorRect: rectA)
    await clock.settle()
    await clock.advance(by: .milliseconds(100))
    coordinator.request(id: "B", content: HaruTooltipContent(title: "B"), anchorRect: rectB)
    await clock.settle()
    await clock.advance(by: .milliseconds(450))
    check(!coordinator.phase.isVisible, "A was cancelled and B has not reached 500 ms yet")
    await clock.advance(by: .milliseconds(50))
    check(coordinator.phase.visibleRequest?.id == AnyHashable("B"), "only B appears, never A")
  }

  static func testExitGraceAndBubbleHover() async {
    let clock = VirtualTooltipClock()
    let coordinator = makeCoordinator(clock)
    let rect = CGRect(x: 100, y: 100, width: 28, height: 28)

    coordinator.request(id: "A", content: HaruTooltipContent(title: "Info"), anchorRect: rect)
    await clock.settle()
    await clock.advance(by: .milliseconds(500))
    check(coordinator.phase.isVisible, "tooltip visible")

    // Leaving trigger starts 120 ms exit grace; hovering the bubble keeps it open (WCAG 1.4.13).
    coordinator.pointerExited(id: "A")
    await clock.settle()
    await clock.advance(by: .milliseconds(60))
    check(coordinator.phase.isVisible, "tooltip stays visible during 120 ms exit grace")

    coordinator.setBubbleHovered(true)
    await clock.advance(by: .milliseconds(200))
    check(coordinator.phase.isVisible, "tooltip remains open while pointer hovers bubble")

    coordinator.setBubbleHovered(false)
    await clock.settle()
    await clock.advance(by: .milliseconds(120))
    check(coordinator.phase == .idle, "tooltip dismisses after leaving bubble and grace period")
  }

  static func testAnchorDeletionAndInvalidation() async {
    let clock = VirtualTooltipClock()
    let coordinator = makeCoordinator(clock)
    let rect = CGRect(x: 100, y: 100, width: 28, height: 28)

    // Anchor disappears while pending -> tooltip must never appear.
    coordinator.request(id: "row-1", content: HaruTooltipContent(title: "Task"), anchorRect: rect)
    await clock.settle()
    await clock.advance(by: .milliseconds(200))
    coordinator.invalidateTrigger(id: "row-1")
    await clock.advance(by: .milliseconds(400))
    check(coordinator.phase == .idle, "deleted anchor must never present a tooltip")

    // Anchor scrolls outside container bounds -> dismisses immediately.
    coordinator.request(id: "row-2", content: HaruTooltipContent(title: "Task 2"), anchorRect: rect)
    await clock.settle()
    await clock.advance(by: .milliseconds(500))
    check(coordinator.phase.isVisible, "row-2 visible")
    coordinator.updateAnchor(id: "row-2", rect: CGRect(x: 100, y: -60, width: 28, height: 28))
    check(coordinator.phase == .idle, "anchor scrolled out of container bounds dismisses tooltip")
  }

  static func testEligibilityAtDelivery() async {
    let clock = VirtualTooltipClock()
    let coordinator = makeCoordinator(clock)
    let rect = CGRect(x: 80, y: 40, width: 28, height: 28)
    let content = HaruTooltipContent(title: "Expanded value")
    coordinator.request(id: "pending", content: content, anchorRect: rect)
    await clock.settle()
    coordinator.eligible = { false }
    await clock.advance(by: .milliseconds(500))
    check(coordinator.phase == .idle, "suspended scope cannot publish from a stale timer")
    coordinator.request(id: "pending", content: content, anchorRect: rect)
    check(coordinator.phase == .idle, "suspended scope cannot arm another timer")
    coordinator.eligible = { true }
    coordinator.request(id: "pending", content: content, anchorRect: rect)
    await clock.settle()
    await clock.advance(by: .milliseconds(500))
    check(coordinator.phase.isVisible, "new eligible lifetime can present again")
  }

  static func testEscapeSuppressionAndReentry() async {
    let clock = VirtualTooltipClock()
    let coordinator = makeCoordinator(clock)
    let rect = CGRect(x: 120, y: 120, width: 28, height: 28)

    coordinator.request(id: "btn", content: HaruTooltipContent(title: "Filter"), anchorRect: rect)
    await clock.settle()
    await clock.advance(by: .milliseconds(500))
    check(coordinator.phase.isVisible, "tooltip visible before Escape")

    coordinator.dismiss(reason: .escape)
    check(coordinator.phase == .idle, "Escape dismisses tooltip immediately")

    // Re-requesting the same trigger without exiting stays suppressed.
    coordinator.request(id: "btn", content: HaruTooltipContent(title: "Filter"), anchorRect: rect)
    await clock.settle()
    await clock.advance(by: .milliseconds(600))
    check(coordinator.phase == .idle, "Escape suppresses immediate reopening on same trigger")

    // Exiting and explicitly re-entering clears suppression.
    coordinator.pointerExited(id: "btn")
    coordinator.request(id: "btn", content: HaruTooltipContent(title: "Filter"), anchorRect: rect)
    await clock.settle()
    await clock.advance(by: .milliseconds(500))
    check(coordinator.phase.isVisible, "explicit re-entry after exit re-enables tooltip")
  }

  static func testActivationPopoverDragAndWindowDismissal() async {
    let clock = VirtualTooltipClock()
    let coordinator = makeCoordinator(clock)
    let rect = CGRect(x: 200, y: 200, width: 28, height: 28)

    for reason in [
      TooltipDismissReason.activated,
      .competingPresentation,
      .dragStarted,
      .windowInactive,
    ] {
      coordinator.request(id: "ctl", content: HaruTooltipContent(title: "Action"), anchorRect: rect)
      await clock.settle()
      await clock.advance(by: .milliseconds(500))
      check(coordinator.phase.isVisible, "tooltip visible before \(reason)")
      coordinator.dismiss(reason: reason)
      check(coordinator.phase == .idle, "\(reason) dismisses tooltip")
      check(coordinator.lastDismissReason == reason, "records dismiss reason \(reason)")
      if reason == .activated {
        coordinator.request(id: "ctl", content: HaruTooltipContent(title: "Action"), anchorRect: rect)
        check(coordinator.phase == .idle, "activation suppresses stationary re-entry")
      }
      coordinator.pointerExited(id: "ctl")
    }
  }

  static func testMultiWindowIndependence() async {
    let clockA = VirtualTooltipClock()
    let clockB = VirtualTooltipClock()
    let windowA = makeCoordinator(clockA)
    let windowB = makeCoordinator(clockB)
    let rect = CGRect(x: 100, y: 100, width: 28, height: 28)

    windowA.request(id: "A", content: HaruTooltipContent(title: "Window A"), anchorRect: rect)
    windowB.request(id: "B", content: HaruTooltipContent(title: "Window B"), anchorRect: rect)
    await clockA.settle()
    await clockB.settle()
    await clockA.advance(by: .milliseconds(500))
    await clockB.advance(by: .milliseconds(500))

    check(windowA.phase.visibleRequest?.content.title == "Window A", "window A shows its own tooltip")
    check(windowB.phase.visibleRequest?.content.title == "Window B", "window B shows its own tooltip")

    windowA.dismiss(reason: .windowInactive)
    check(windowA.phase == .idle, "window A dismissed")
    check(windowB.phase.isVisible, "window B remains unaffected when window A dismisses")
  }

  static func testPlacementSolverFlippingAndClamping() {
    let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    let tooltipSize = CGSize(width: 140, height: 28)

    // The editor extends under the title bar, while the overlay starts below it.
    let overlay = bounds.offsetBy(dx: 12, dy: 32)
    let button = CGRect(x: 340, y: 180, width: 29, height: 26)
    let tip = TooltipPlacementSolver.resolve(
      anchorRect: button, tooltipSize: tooltipSize, containerBounds: overlay
    )
    let local = tip.center(in: overlay)
    let toolbarBottom = button.maxY + 4
    check(local.x + overlay.minX == button.midX, "tooltip centers on the formatting button")
    check(local.y + overlay.minY - tooltipSize.height / 2 == toolbarBottom + 3,
      "tooltip clears the toolbar by three points regardless of title bar height")

    let row = CGRect(x: 12, y: 200, width: 180, height: 29)
    for size in [tooltipSize, CGSize(width: 280, height: 132)] {
      let preview = TooltipPlacementSolver.resolve(anchorRect: row, tooltipSize: size,
        containerBounds: bounds, preferred: .trailing)
      check(preview.edge == .trailing && preview.frame.minX == row.maxX + 7,
        "sidebar previews clear the entire row")
      check(preview.frame.midY == row.midY, "short and rich previews center on the same row")
    }
    let narrow = TooltipPlacementSolver.resolve(anchorRect: row, tooltipSize: CGSize(width: 260, height: 96),
      containerBounds: CGRect(x: 0, y: 0, width: 340, height: 500), preferred: .trailing)
    check(narrow.edge == .bottom && !narrow.frame.intersects(row), "narrow sidebar falls back below")
    let lower = CGRect(x: 500, y: 425, width: 32, height: 20)
    let auto = TooltipPlacementSolver.resolve(anchorRect: lower, tooltipSize: tooltipSize, containerBounds: bounds)
    check(auto.edge == .top && auto.frame.maxY == lower.minY - 7, "lower controls prefer above")

    // Near top edge preferring .top -> must flip to .bottom.
    let topAnchor = CGRect(x: 380, y: 8, width: 28, height: 28)
    let flippedDown = TooltipPlacementSolver.resolve(
      anchorRect: topAnchor,
      tooltipSize: tooltipSize,
      containerBounds: bounds,
      preferred: .top
    )
    check(flippedDown.edge == .bottom, "top-edge anchor flips from .top to .bottom")
    check(flippedDown.frame.minY >= topAnchor.maxY, "flipped tooltip sits below anchor")

    // Near bottom edge preferring .bottom -> must flip to .top.
    let bottomAnchor = CGRect(x: 380, y: 564, width: 28, height: 28)
    let flippedUp = TooltipPlacementSolver.resolve(
      anchorRect: bottomAnchor,
      tooltipSize: tooltipSize,
      containerBounds: bounds,
      preferred: .bottom
    )
    check(flippedUp.edge == .top, "bottom-edge anchor flips from .bottom to .top")
    check(flippedUp.frame.maxY <= bottomAnchor.minY, "flipped tooltip sits above anchor")

    // Near trailing edge -> frame clamps cleanly within usable bounds.
    let rightAnchor = CGRect(x: 766, y: 200, width: 28, height: 28)
    let clamped = TooltipPlacementSolver.resolve(
      anchorRect: rightAnchor,
      tooltipSize: tooltipSize,
      containerBounds: bounds,
      preferred: .bottom
    )
    check(clamped.frame.maxX <= bounds.maxX - TooltipPlacementSolver.defaultEdgeInset, "clamped inside right edge")
    check(clamped.frame.minX >= TooltipPlacementSolver.defaultEdgeInset, "clamped inside left edge")
  }

  static func testShortcutParsingAndLiveRemapping() {
    check(HaruKeyboardShortcut(parsing: "⌘K").tokens == ["⌘", "K"], "parses compact shortcut")
    check(HaruKeyboardShortcut(parsing: "⇧⌘F").tokens == ["⇧", "⌘", "F"], "parses multi-modifier shortcut")
    check(HaruKeyboardShortcut(parsing: "⌘ ⇧ O").tokens == ["⌘", "⇧", "O"], "parses spaced shortcut")
    check(HaruKeyboardShortcut(parsing: "M then R").tokens == ["M", "then", "R"], "parses chord shortcut")

    let registry = HaruCommandRegistry()
    let content = HaruTooltipContent.command(.newTask)
    let before = content.resolved(using: registry)
    check(before.title == "New task", "resolves command title")
    check(before.shortcut == HaruKeyboardShortcut("N", modifiers: ["⌘"]), "resolves default shortcut")

    // Remap command and verify tooltip immediately resolves the updated shortcut.
    registry.remap(.newTask, to: HaruKeyboardShortcut("T", modifiers: ["⌥", "⌘"]))
    let after = content.resolved(using: registry)
    check(after.shortcut == HaruKeyboardShortcut("T", modifiers: ["⌥", "⌘"]), "reflects remapped shortcut")
    check(after.nativeHelp.contains("New task (⌥⌘T)"), "native help follows remapped shortcuts")
    let help = HaruTooltipContent(title: "Move", description: "Choose a list")
    check(help.nativeHelp == "Move\nChoose a list", "native help preserves the action and description")
    check(HaruTooltipContent(title: "").nativeHelp.isEmpty, "empty buttons have no fallback text")
  }

  static func testTruncationDetector() {
    // Fits on single line -> not truncated.
    check(
      !HaruTruncationDetector.isTruncated(
        renderedSize: CGSize(width: 120, height: 16),
        idealSize: CGSize(width: 118, height: 16),
        lineLimit: 1
      ),
      "non-truncated single-line text returns false"
    )

    // Ideal width exceeds rendered width -> truncated.
    check(
      HaruTruncationDetector.isTruncated(
        renderedSize: CGSize(width: 120, height: 16),
        idealSize: CGSize(width: 240, height: 16),
        lineLimit: 1
      ),
      "clipped single-line text returns true"
    )

    // Multiline text clipped vertically -> truncated.
    check(
      HaruTruncationDetector.isTruncated(
        renderedSize: CGSize(width: 200, height: 48),
        idealSize: CGSize(width: 200, height: 72),
        lineLimit: 3
      ),
      "clipped multiline text returns true"
    )
  }
}
