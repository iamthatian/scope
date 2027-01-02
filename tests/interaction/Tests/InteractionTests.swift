import XCTest
import Clocks
#if os(macOS)
  import AppKit
#endif
import SnapshotTesting
import AsyncAlgorithms
@testable import Interaction

final class InteractionTests: XCTestCase {
  @MainActor func testHoverCancellationAndRollback() async {
    let clock = TestClock()
    let controller = SpringLoadedController(clock: clock)
    var expanded = [String]()
    func enter(_ id: String) {
      controller.hover(id: id, delay: DragDropTuning.collapsedParentExpandDelay,
        expand: { expanded.append(id); return true },
        revert: { XCTAssertEqual(expanded.popLast(), id) })
    }
    let delay = Duration.seconds(DragDropTuning.collapsedParentExpandDelay)
    enter("cancel")
    await clock.advance(by: delay - .milliseconds(1))
    XCTAssertTrue(expanded.isEmpty)
    controller.cancelHover()
    for id in ["parent", "child"] {
      enter(id)
      await clock.advance(by: delay)
    }
    XCTAssertEqual(expanded, ["parent", "child"])
    controller.finish(committed: false)
    XCTAssertTrue(expanded.isEmpty)
    enter("committed")
    await clock.advance(by: .seconds(1))
    controller.finish(committed: true)
    XCTAssertEqual(expanded, ["committed"])
  }

  // Compare SpringLoadedController's real cancellation behavior with the
  // trailing-edge debounce of the same target stream, using virtual time.
  @MainActor func testRapidHoverMatchesDebounce() async {
    let clock = TestClock()
    let controller = SpringLoadedController(clock: clock)
    let events = AsyncStream<String>.makeStream()
    let expected = Task {
      var ids: [String] = []
      for await id in events.stream.debounce(for: .milliseconds(500), clock: clock) {
        ids.append(id)
      }
      return ids
    }
    var actual = [String]()
    for (id, milliseconds) in [("a", 100), ("b", 200), ("c", 700), ("d", 600)] {
      events.continuation.yield(id)
      controller.hover(id: id, delay: 0.5, expand: { actual.append(id); return true }, revert: {})
      await clock.advance(by: .milliseconds(milliseconds))
    }
    events.continuation.finish()
    let reference = await expected.value
    XCTAssertEqual(reference, ["c", "d"])
    XCTAssertEqual(actual, reference)
    controller.finish(committed: true)
  }

  @MainActor func testToastExpiration() async {
    let clock = TestClock()
    let timer = ToastTimer(clock: clock)
    let id = UUID()
    var expired = [UUID]()
    timer.onExpire = { expired.append($0) }
    timer.start(id: id, lifetime: .information)
    await clock.advance(by: .milliseconds(2400))
    timer.setPaused(true)
    await clock.advance(by: .seconds(30))
    timer.setPaused(false)
    await clock.advance(by: .milliseconds(599))
    XCTAssertTrue(expired.isEmpty)
    await clock.advance(by: .milliseconds(1))
    XCTAssertEqual(expired, [id])
    timer.start(id: id, lifetime: .confirmation)
    timer.start(id: id, lifetime: .persistent)
    await clock.advance(by: .seconds(10))
    XCTAssertEqual(expired, [id])
  }

  @MainActor func testToastReplacementAndPausedInsertion() async {
    let clock = TestClock()
    let timer = ToastTimer(clock: clock)
    let replaced = UUID(), inserted = UUID()
    var expired = [UUID]()
    timer.onExpire = { expired.append($0) }
    timer.start(id: replaced, lifetime: .information)
    await clock.advance(by: .seconds(2))
    timer.start(id: replaced, lifetime: .undoable)
    timer.setPaused(true)
    timer.start(id: inserted, lifetime: .confirmation)
    await clock.advance(by: .seconds(20))
    XCTAssertTrue(expired.isEmpty)
    timer.setPaused(false)
    await clock.advance(by: .seconds(4))
    XCTAssertEqual(expired, [inserted])
    timer.cancelAll()
    await clock.advance(by: .seconds(10))
    XCTAssertEqual(expired, [inserted])
  }

  #if os(macOS)
  @MainActor func testVisualStates() throws {
    _ = NSApplication.shared
    for (name, appearanceName, background, title) in [
      ("light", NSAppearance.Name.aqua, NSColor.white, "Saved to Notes"),
      ("dark", NSAppearance.Name.darkAqua, NSColor.black, "노트에 저장됨"),
    ] {
      let toast = ToastModel(dedupeKey: "save", severity: .success, lifetime: .confirmation,
        symbol: "checkmark.circle", title: title)
      let card = ToastCard(toast: toast,
        onAction: { _ in }, onDismiss: {}, onFocusChanged: { _ in })
      let container = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 100))
      container.wantsLayer = true
      container.layer?.backgroundColor = background.cgColor
      container.addSubview(card)
      NSLayoutConstraint.activate([
        card.centerXAnchor.constraint(equalTo: container.centerXAnchor),
        card.topAnchor.constraint(equalTo: container.topAnchor, constant: 16),
        card.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16),
        card.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 16),
        card.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16),
      ])
      container.layoutSubtreeIfNeeded()
      let fitted = container.fittingSize
      let rect = NSRect(x: 0, y: 0, width: 360, height: max(64, ceil(fitted.height)))
      container.frame = rect
      let window = NSWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: appearanceName)
      window.contentView = container
      window.display()
      container.layoutSubtreeIfNeeded()
      let bitmap = try XCTUnwrap(NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: Int(container.bounds.width),
        pixelsHigh: Int(container.bounds.height),
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
      ))
      bitmap.size = container.bounds.size
      container.cacheDisplay(in: container.bounds, to: bitmap)
      let image = NSImage(size: container.bounds.size)
      image.addRepresentation(bitmap)
      assertSnapshot(of: image, as: .image, named: name)
    }
  }
  #endif
}
