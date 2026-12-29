import XCTest
import Clocks
import SwiftUI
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
    enter("cancel")
    await clock.advance(by: .milliseconds(499))
    XCTAssertTrue(expanded.isEmpty)
    controller.cancelHover()
    for id in ["parent", "child"] {
      enter(id)
      await clock.advance(by: .milliseconds(500))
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
    await clock.advance(by: .milliseconds(2900))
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
    for scheme in [ColorScheme.light, .dark] {
      let toast = ToastModel(dedupeKey: "save", severity: .success, lifetime: .confirmation,
        symbol: "checkmark.circle", title: scheme == .light ? "Saved to Notes" : "노트에 저장됨")
      let view = VStack(spacing: 8) {
        DropInsertionGapView()
        DropInsertionGapView(indentLevel: 2, isNestedChild: true)
        ToastCard(toast: toast, index: 0, isExpanded: true, reduceMotion: true,
          onAction: { _ in }, onDismiss: {}, onFocusChanged: { _ in },
          onDragStateChanged: { _ in }, onTapCollapsed: {})
      }.padding().frame(width: 360).background(scheme == .light ? Color.white : Color.black)
        .environment(\.colorScheme, scheme)
      let renderer = ImageRenderer(content: view)
      renderer.scale = 1
      let image = try XCTUnwrap(renderer.nsImage)
      assertSnapshot(of: image, as: .image, named: scheme == .light ? "light" : "dark")
    }
  }
  #endif
}
