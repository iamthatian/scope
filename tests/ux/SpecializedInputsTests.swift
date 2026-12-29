import Foundation
import SwiftUI

enum Kind: String, CaseIterable {
  case tasks = "Tasks"
  case notes = "Notes"
  case journal = "Journal"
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
struct SpecializedInputsTests {
  static func main() {
    testNumericParser()
    testDurationParser()
    testDateInputParser()
    testCalendarMonthArithmetic()
    testCalendarSelectionState()
    testVisualPickersRegistry()
    print("PASS SpecializedInputsTests")
  }

  static func testNumericParser() {
    let us = Locale(identifier: "en_US")
    let de = Locale(identifier: "de_DE")

    check(HaruNumericParser.parse("", locale: us) == .empty, "empty string returns .empty")
    check(HaruNumericParser.parse("  ", locale: us) == .empty, "whitespace returns .empty")
    check(HaruNumericParser.parse("30", locale: us, allowsDecimals: false) == .valid(30), "integer parses")
    check(HaruNumericParser.parse("12.5", locale: us, allowsDecimals: true) == .valid(12.5), "US decimal parses")
    check(HaruNumericParser.parse("12,5", locale: de, allowsDecimals: true) == .valid(12.5), "DE decimal parses")

    if case .invalid = HaruNumericParser.parse("12.5", locale: us, allowsDecimals: false) {
      // expected
    } else {
      check(false, "decimal rejected when allowsDecimals is false")
    }

    if case .outOfRange(let v, _) = HaruNumericParser.parse("120", locale: us, range: 0...90) {
      check(v == 120, "out-of-range captures value")
    } else {
      check(false, "out-of-range should fail")
    }

    check(HaruNumericParser.format(42, locale: us, maxFractionDigits: 0) == "42", "format integer")
  }

  static func testDurationParser() {
    check(HaruDurationParser.parseMinutes("90m") == 90, "90m -> 90")
    check(HaruDurationParser.parseMinutes("1h 30m") == 90, "1h 30m -> 90")
    check(HaruDurationParser.parseMinutes("2h") == 120, "2h -> 120")
    check(HaruDurationParser.parseMinutes("1.5h") == 90, "1.5h -> 90")
    check(HaruDurationParser.parseMinutes("45") == 45, "plain integer -> minutes")
    check(HaruDurationParser.parseMinutes("45분") == 45, "Korean 45분 -> 45")
    check(HaruDurationParser.parseMinutes("1시간 30분") == 90, "Korean 1시간 30분 -> 90")
    check(HaruDurationParser.parseMinutes("2시간") == 120, "Korean 2시간 -> 120")
    check(HaruDurationParser.parseMinutes("") == nil, "empty duration invalid")
    check(HaruDurationParser.parseMinutes("0m") == nil, "zero duration invalid")
    check(HaruDurationParser.parseMinutes("1h foo") == nil, "trailing garbage rejected")

    check(HaruDurationParser.format(minutes: 45) == "45m", "format 45m")
    check(HaruDurationParser.format(minutes: 60) == "1h", "format 1h")
    check(HaruDurationParser.format(minutes: 90) == "1h 30m", "format 1h 30m")
  }

  static func testDateInputParser() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
    cal.firstWeekday = 2 // Monday-first
    let ref = cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 21, minute: 30))! // Monday

    let today = HaruDateInputParser.parse("today", reference: ref, calendar: cal)
    check(today != nil && cal.component(.day, from: today!) == 28 && cal.component(.hour, from: today!) == 0, "today is start of local day")

    let tmr = HaruDateInputParser.parse("내일", reference: ref, calendar: cal)
    check(tmr != nil && cal.component(.day, from: tmr!) == 29, "Korean 내일 -> Dec 29")

    let more = HaruDateInputParser.parse("모레", reference: ref, calendar: cal)
    check(more != nil && cal.component(.day, from: more!) == 30, "Korean 모레 -> Dec 30")

    let in3 = HaruDateInputParser.parse("in 3 days", reference: ref, calendar: cal)
    check(in3 != nil && cal.component(.day, from: in3!) == 31, "in 3 days -> Dec 31")

    let krIn3 = HaruDateInputParser.parse("3일 후", reference: ref, calendar: cal)
    check(krIn3 != nil && cal.component(.day, from: krIn3!) == 31, "Korean 3일 후 -> Dec 31")

    let nextMon = HaruDateInputParser.parse("next Monday", reference: ref, calendar: cal)
    check(nextMon != nil && cal.component(.year, from: nextMon!) == 2027 && cal.component(.month, from: nextMon!) == 1 && cal.component(.day, from: nextMon!) == 4, "next Monday -> Jan 4, 2027")

    let krNextMon = HaruDateInputParser.parse("다음 주 월요일", reference: ref, calendar: cal)
    check(krNextMon != nil && cal.component(.year, from: krNextMon!) == 2027 && cal.component(.month, from: krNextMon!) == 1 && cal.component(.day, from: krNextMon!) == 4, "Korean 다음 주 월요일 -> Jan 4, 2027")

    let dec31 = HaruDateInputParser.parse("December 31", reference: ref, calendar: cal)
    check(dec31 != nil && cal.component(.month, from: dec31!) == 12 && cal.component(.day, from: dec31!) == 31, "December 31 -> Dec 31")

    let krDec31 = HaruDateInputParser.parse("12월 31일", reference: ref, calendar: cal)
    check(krDec31 != nil && cal.component(.month, from: krDec31!) == 12 && cal.component(.day, from: krDec31!) == 31, "Korean 12월 31일 -> Dec 31")

    let krTimed = HaruDateInputParser.parseDetailed("내일 오전 9시", reference: ref, calendar: cal)
    check(
      krTimed != nil && krTimed!.precision == .minute && cal.component(.day, from: krTimed!.date) == 29
        && cal.component(.hour, from: krTimed!.date) == 9 && cal.component(.minute, from: krTimed!.date) == 0,
      "Korean 내일 오전 9시 -> Dec 29 09:00 with minute precision"
    )

    let enTimed = HaruDateInputParser.parseDetailed("tomorrow at 9am", reference: ref, calendar: cal)
    check(
      enTimed != nil && enTimed!.precision == .minute && cal.component(.day, from: enTimed!.date) == 29
        && cal.component(.hour, from: enTimed!.date) == 9 && cal.component(.minute, from: enTimed!.date) == 0,
      "English tomorrow at 9am -> Dec 29 09:00 with minute precision"
    )

    let iso = HaruDateInputParser.parse("2027-01-15", reference: ref, calendar: cal)
    check(iso != nil && cal.component(.year, from: iso!) == 2027 && cal.component(.month, from: iso!) == 1 && cal.component(.day, from: iso!) == 15, "ISO date parses in local calendar")

    let invalid = HaruDateInputParser.parse("2026-02-30", reference: ref, calendar: cal)
    check(invalid == nil, "Feb 30 rejected")
  }

  static func testCalendarMonthArithmetic() {
    // Leap year February 2024 (29 days) vs non-leap February 2026 (28 days)
    var monFirst = Calendar(identifier: .gregorian)
    monFirst.timeZone = TimeZone(identifier: "Asia/Seoul")!
    monFirst.locale = Locale(identifier: "en_US")
    monFirst.firstWeekday = 2 // Monday

    let feb2024 = CalendarMonth.month(year: 2024, month: 2, calendar: monFirst)!
    let feb2024Days = feb2024.days(fixedWeeks: false)
    let feb2024InMonth = feb2024Days.filter { feb2024.contains($0) }
    check(feb2024InMonth.count == 29, "Leap year Feb 2024 has 29 days")
    check(feb2024Days.count % 7 == 0, "Grid cell count is a multiple of 7")
    check(monFirst.component(.weekday, from: feb2024Days.first!) == 2, "Monday-first grid starts on Monday")
    check(feb2024.days(fixedWeeks: true).count == 42, "Fixed weeks always produces 42 cells")

    let feb2026 = CalendarMonth.month(year: 2026, month: 2, calendar: monFirst)!
    let feb2026InMonth = feb2026.days(fixedWeeks: false).filter { feb2026.contains($0) }
    check(feb2026InMonth.count == 28, "Non-leap Feb 2026 has 28 days")

    // Sunday-first vs Monday-first ordering and year boundary (Dec 2026 -> Jan 2027)
    var sunFirst = Calendar(identifier: .gregorian)
    sunFirst.timeZone = TimeZone(identifier: "Asia/Seoul")!
    sunFirst.locale = Locale(identifier: "ko_KR")
    sunFirst.firstWeekday = 1 // Sunday

    let dec2026 = CalendarMonth.month(year: 2026, month: 12, calendar: sunFirst)!
    let decDays = dec2026.days(fixedWeeks: false)
    check(sunFirst.component(.weekday, from: decDays.first!) == 1, "Sunday-first grid starts on Sunday")
    check(dec2026.orderedVeryShortWeekdaySymbols.first == "일", "Korean Sunday-first starts with 일")

    let jan2027 = dec2026.addingMonths(1)
    check(jan2027.year == 2027 && jan2027.month == 1, "Dec 2026 + 1 month -> Jan 2027")
  }

  static func testCalendarSelectionState() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
    let dec28 = cal.date(from: DateComponents(year: 2026, month: 12, day: 28))!

    var state = CalendarSelectionState(visibleMonth: dec28, selectedDate: dec28, calendar: cal)
    state.stepMonth(by: 1, calendar: cal)
    check(cal.component(.year, from: state.visibleMonth) == 2027 && cal.component(.month, from: state.visibleMonth) == 1, "Browsing updates visibleMonth")
    check(cal.isDate(state.selectedDate!, inSameDayAs: dec28), "Browsing months must not mutate selectedDate")

    state.moveFocus(byDays: 7, reference: dec28, calendar: cal)
    check(state.focusedDate != nil && cal.component(.day, from: state.focusedDate!) == 4 && cal.component(.month, from: state.focusedDate!) == 1, "Arrow navigation crosses month boundary cleanly")
    check(cal.isDate(state.selectedDate!, inSameDayAs: dec28), "Arrow navigation must not mutate selectedDate")
  }

  static func testVisualPickersRegistry() {
    check(HaruColorSwatch.resolve("green")?.title == "Green", "color swatch resolves by stable ID")
    check(HaruColorSwatch.resolve("unknown") == nil, "unknown color returns nil")

    check(HaruIconRegistry.resolve("sparkles")?.systemImage == "sparkles", "icon resolves by semantic ID")
    check(HaruIconRegistry.resolve("book.closed")?.id == "book", "icon resolves by SF Symbol fallback")
    check(!HaruIconRegistry.search("journal").isEmpty, "icon search matches keywords")
    check(HaruIconRegistry.search("nonexistent-xyz").isEmpty, "icon search returns empty for no match")
  }
}
