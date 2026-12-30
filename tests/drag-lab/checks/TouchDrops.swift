import XCTest

final class TouchDrops: XCTestCase {
  @MainActor func testDueRowsAndHours() throws {
    let app = XCUIApplication(bundleIdentifier: "dev.haru.draglab")
    app.launch()
    defer { app.terminate() }
    app.segmentedControls.buttons["Candidate"].tap()
    app.segmentedControls.buttons["Hours"].tap()
    let printRow = app.buttons["Print, Due"].firstMatch
    let ship = app.buttons["Ship, Due"].firstMatch
    XCTAssertTrue(printRow.waitForExistence(timeout: 3))
    let above = printRow.frame.midY < ship.frame.midY
    let first = above ? printRow : ship
    let second = above ? ship : printRow
    let origin = app.coordinate(withNormalizedOffset: .zero)
    func point(_ y: CGFloat) -> XCUICoordinate { origin.withOffset(CGVector(dx: app.frame.midX, dy: y)) }
    let center = CGVector(dx: 0.5, dy: 0.5)
    first.coordinate(withNormalizedOffset: center).press(forDuration: 0.65, thenDragTo: point(second.frame.midY), withVelocity: .slow, thenHoldForDuration: 0.25)
    XCTAssertGreaterThan(first.frame.midY, second.frame.midY)
    let review = app.buttons["Review, Due"].firstMatch
    XCTAssertTrue(review.waitForExistence(timeout: 2))
    let y = first.frame.midY
    first.coordinate(withNormalizedOffset: center).press(forDuration: 0.65, thenDragTo: point(review.frame.midY), withVelocity: .slow, thenHoldForDuration: 0.25)
    XCTAssertEqual(first.frame.midY, y, accuracy: 1)
    let event = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Studio visit'")).firstMatch
    XCTAssertTrue(event.waitForExistence(timeout: 2))
    if event.frame.minY > app.frame.maxY - 120 {
      point(review.frame.midY + 90).press(forDuration: 0.05, thenDragTo: point(review.frame.midY - 5),
        withVelocity: .slow, thenHoldForDuration: 0.35)
    }
    // Center of the 04:15 slot relative to the 05:00 event, away from the scroll edge.
    let target = point(event.frame.minY - 32.5)
    review.coordinate(withNormalizedOffset: center).press(forDuration: 0.65, thenDragTo: target,
      withVelocity: .slow, thenHoldForDuration: 1.5)
    let updated = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Review  '")).firstMatch
    XCTAssertTrue(updated.label.contains("4:15"))
    XCTAssertLessThan(review.frame.maxX, event.frame.minX)
  }

  @MainActor func testAgenda() throws {
    let app = XCUIApplication(bundleIdentifier: "dev.haru.draglab")
    app.launch()
    defer { app.terminate() }
    app.segmentedControls.buttons["Agenda"].tap()
    let readout = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Proofs  '")).firstMatch
    let chip = app.staticTexts["Proofs"].firstMatch
    let printRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Print'")).firstMatch
    let tray = app.buttons["Unscheduled tasks"].firstMatch
    for mode in ["Current", "Candidate"] {
      app.segmentedControls.buttons[mode].tap()
      XCTAssertTrue(printRow.waitForExistence(timeout: 2))
      chip.press(forDuration: 0.65, thenDragTo: printRow, withVelocity: .slow, thenHoldForDuration: 0.2)
      XCTAssertEqual(readout.label, "Proofs  Today", mode)
      XCTAssertTrue(tray.waitForExistence(timeout: 2))
      chip.press(forDuration: 0.65, thenDragTo: tray, withVelocity: .slow, thenHoldForDuration: 0.2)
      XCTAssertEqual(readout.label, "Proofs  Unscheduled", mode)
    }
  }

  @MainActor func testSavedCard() throws {
    let app = XCUIApplication(bundleIdentifier: "dev.haru.draglab")
    app.launchArguments = ["--candidate"]
    app.launch()
    defer { app.terminate() }
    app.segmentedControls.buttons["Views"].tap()
    let focus = app.buttons["Focus"].firstMatch
    let today = app.buttons["Today"].firstMatch
    let studio = app.buttons["Studio"].firstMatch
    XCTAssertTrue(studio.waitForExistence(timeout: 4))
    let top = focus.frame.midY
    let middle = today.frame.midY
    let bottom = studio.frame.midY
    focus.press(forDuration: 0.65, thenDragTo: studio, withVelocity: .slow, thenHoldForDuration: 3)
    XCTAssertEqual(today.frame.midY, top, accuracy: 1)
    XCTAssertEqual(studio.frame.midY, middle, accuracy: 1)
    XCTAssertEqual(focus.frame.midY, bottom, accuracy: 1)
  }

  @MainActor func testComparison() throws {
    let app = XCUIApplication(bundleIdentifier: "dev.haru.draglab")
    app.launch()
    defer { app.terminate() }
    func select(_ title: String) {
      let button = app.segmentedControls.buttons[title]
      XCTAssertTrue(button.waitForExistence(timeout: 5))
      button.tap()
    }
    func drag(_ source: XCUIElement, _ destination: XCUIElement) {
      XCTAssertTrue(source.waitForExistence(timeout: 3))
      XCTAssertTrue(destination.waitForExistence(timeout: 3))
      source.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)).press(forDuration: 0.65,
        thenDragTo: destination.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)),
        withVelocity: .slow, thenHoldForDuration: 0.15)
    }
    var baseline: String?
    let readout = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Proofs  '")).firstMatch
    let chip = app.staticTexts["Proofs"].firstMatch
    for mode in ["Current", "Candidate"] {
      select(mode)
      select("Month")
      let calendar = Calendar.current
      let month = try XCTUnwrap(calendar.dateInterval(of: .month, for: Date()))
      let day = try XCTUnwrap(calendar.date(byAdding: .day, value: 10, to: month.start))
      drag(chip, app.buttons[day.formatted(date: .complete, time: .omitted)].firstMatch)
      let expected = calendar.isDateInToday(day) ? "Today" : calendar.isDateInTomorrow(day) ? "Tomorrow"
        : day.formatted(.dateTime.month(.abbreviated).day())
      XCTAssertEqual(readout.label, "Proofs  " + expected, mode)
      select("Views")
      let focus = app.buttons["Focus"].firstMatch
      let studio = app.buttons["Studio"].firstMatch
      drag(focus, studio)
      XCTAssertGreaterThan(focus.frame.midY, studio.frame.midY, mode)
      drag(focus, app.buttons["Today"].firstMatch)
      XCTAssertLessThan(focus.frame.midY, app.buttons["Today"].firstMatch.frame.midY, mode)
      select("Hours")
      XCTAssertTrue(chip.waitForExistence(timeout: 3))
      let origin = app.coordinate(withNormalizedOffset: .zero)
      let clock = app.staticTexts.matching(NSPredicate(format: "label CONTAINS '07:00' OR label == '7 AM'")).firstMatch
      let y = min(app.frame.maxY - 120, clock.exists ? clock.frame.midY : chip.frame.maxY + 480)
      chip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.65,
        thenDragTo: origin.withOffset(CGVector(dx: app.frame.midX, dy: y + 7)),
        withVelocity: .fast, thenHoldForDuration: 0.15)
      XCTAssertTrue(readout.waitForExistence(timeout: 3))
      print(mode, readout.label)
      if let baseline { XCTAssertEqual(readout.label, baseline, "Same release point must yield the same time") }
      else { baseline = readout.label }
      XCTAssertFalse(readout.label.contains("Unscheduled"), mode)
      app.buttons["Reset"].tap()
      XCTAssertTrue(readout.label.contains("Unscheduled"))
    }
  }
}
