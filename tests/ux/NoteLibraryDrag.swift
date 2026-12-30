import XCTest

final class NoteLibraryDrag: XCTestCase {
  @MainActor func testList() { check(gallery: false) }
  @MainActor func testGallery() { check(gallery: true) }

  @MainActor private func check(gallery: Bool) {
    let app = XCUIApplication(bundleIdentifier: "dev.haru.phase5.notes.reuse")
    app.launchEnvironment = ["HARU_NOTE_DRAG": "1", "HARU_BENCH_COUNT": "1000",
                             "HARU_GALLERY_TEST": gallery ? "1" : "0"]
    app.launch()
    defer { app.terminate() }
    let probe = app.staticTexts["noteProbe"]
    guard probe.waitForExistence(timeout: 45) else { return XCTFail("Notes fixture did not finish scrolling") }
    print(probe.label)
    XCTAssertTrue(probe.label.hasPrefix("Ready 1000 notes"))
    let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'haru.row.'")).allElementsBoundByIndex
      .filter { $0.isHittable && $0.frame.minY > app.frame.minY + 60 && $0.frame.maxY < app.frame.maxY - 35 }
    guard rows.count >= 2 else { return XCTFail("Two complete note cells required") }
    let first = rows[0], last = rows[1]
    let expected = "Linked \(first.identifier.dropFirst(9)) to \(last.identifier.dropFirst(9))"
    let start = first.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 29, dy: gallery ? 20 : 14))
    start.press(forDuration: 0.8, thenDragTo: last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
                withVelocity: .slow, thenHoldForDuration: 0.4)
    XCTAssertTrue(probe.wait(for: \.label, toEqual: expected, timeout: 5), "Expected \(expected), got \(probe.label)")
  }
}
