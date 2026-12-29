import XCTest

final class TouchDrops: XCTestCase {
  @MainActor func testMatrix() { drag("matrix", from: CGPoint(x: 277, y: 297), to: CGPoint(x: 88, y: 158)) }
  @MainActor func testBoard() { drag("board", from: CGPoint(x: 167, y: 319), to: CGPoint(x: 135, y: 185)) }
  @MainActor func testCanvas() { drag("canvas", from: CGPoint(x: 180, y: 332), to: CGPoint(x: 260, y: 332)) }
  @MainActor func testTimeline() { drag("timeline", from: CGPoint(x: 244, y: 200), to: CGPoint(x: 340, y: 200)) }

  @MainActor private func drag(_ name: String, from a: CGPoint, to b: CGPoint) {
    let app = XCUIApplication(bundleIdentifier: "dev.haru.bench." + (name == "canvas" ? "Notes" : "Tasks"))
    app.launchArguments = [name]
    app.launch()
    defer { app.terminate() }
    let origin = app.coordinate(withNormalizedOffset: .zero)
    func point(_ p: CGPoint) -> XCUICoordinate {
      origin.withOffset(CGVector(dx: p.x, dy: p.y))
    }
    sleep(1)
    point(a).press(forDuration: 0.55, thenDragTo: point(b), withVelocity: .slow, thenHoldForDuration: 0.016)
    sleep(2)
  }
}
