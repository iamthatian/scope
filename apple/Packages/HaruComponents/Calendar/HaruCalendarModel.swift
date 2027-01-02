import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif


// MARK: - CalendarMonth

/// Foundation-backed calendar month arithmetic for a 7-column Gregorian calendar grid.
/// Respects `calendar.firstWeekday`, locale, and time zone without manual leap-year math.
struct CalendarMonth: Equatable, Sendable {
  let calendar: Calendar
  let date: Date

  init(calendar: Calendar = .current, date: Date) {
    self.calendar = calendar
    if let interval = calendar.dateInterval(of: .month, for: date) {
      self.date = interval.start
    } else {
      self.date = calendar.startOfDay(for: date)
    }
  }

  /// Returns all day start-of-day dates for the visible grid, starting on `calendar.firstWeekday`.
  /// When `fixedWeeks` is true, always returns 42 cells (6 rows) so popover height stays constant.
  func days(fixedWeeks: Bool = false) -> [Date] {
    guard
      let interval = calendar.dateInterval(of: .month, for: date),
      let range = calendar.range(of: .day, in: .month, for: date)
    else {
      return []
    }

    let firstDay = interval.start
    let weekday = calendar.component(.weekday, from: firstDay)
    let offset = (weekday - calendar.firstWeekday + 7) % 7

    guard let gridStart = calendar.date(byAdding: .day, value: -offset, to: firstDay) else {
      return []
    }

    let occupiedCells = offset + range.count
    let cellCount = fixedWeeks ? 42 : ((occupiedCells + 6) / 7) * 7
    return (0..<cellCount).compactMap { index in
      calendar.date(byAdding: .day, value: index, to: gridStart)
    }
  }

  /// Very short weekday labels (e.g. M, T, W, T, F, S, S) ordered from `calendar.firstWeekday`.
  var orderedVeryShortWeekdaySymbols: [String] {
    let symbols = calendar.veryShortStandaloneWeekdaySymbols
    guard symbols.count == 7 else { return symbols }
    let shift = max(0, min(6, calendar.firstWeekday - 1))
    return Array(symbols[shift...]) + Array(symbols[..<shift])
  }

  /// Full standalone weekday names ordered from `calendar.firstWeekday` (for accessibility).
  var orderedWeekdaySymbols: [String] {
    let symbols = calendar.standaloneWeekdaySymbols
    guard symbols.count == 7 else { return symbols }
    let shift = max(0, min(6, calendar.firstWeekday - 1))
    return Array(symbols[shift...]) + Array(symbols[..<shift])
  }

  /// Localized month + year title (e.g. "December 2026" or "2026년 12월").
  var title: String {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = calendar.locale ?? .current
    formatter.timeZone = calendar.timeZone
    formatter.setLocalizedDateFormatFromTemplate("yMMMM")
    return formatter.string(from: date)
  }

  var year: Int {
    calendar.component(.year, from: date)
  }

  var month: Int {
    calendar.component(.month, from: date)
  }

  func addingMonths(_ delta: Int) -> CalendarMonth {
    let next = calendar.date(byAdding: .month, value: delta, to: date) ?? date
    return CalendarMonth(calendar: calendar, date: next)
  }

  func addingYears(_ delta: Int) -> CalendarMonth {
    let next = calendar.date(byAdding: .year, value: delta, to: date) ?? date
    return CalendarMonth(calendar: calendar, date: next)
  }

  func contains(_ day: Date) -> Bool {
    calendar.isDate(day, equalTo: date, toGranularity: .month)
  }

  func isSameMonth(as other: Date) -> Bool {
    calendar.isDate(date, equalTo: other, toGranularity: .month)
  }

  static func month(year: Int, month: Int, calendar: Calendar = .current) -> CalendarMonth? {
    var comps = DateComponents()
    comps.year = year
    comps.month = month
    comps.day = 1
    guard let d = calendar.date(from: comps) else { return nil }
    return CalendarMonth(calendar: calendar, date: d)
  }
}

// MARK: - CalendarDay & Decoration

/// Optional feature-layer decoration rendered inside a day cell (e.g., task workload or journal entry presence).
/// The calendar component itself never queries domain stores.
enum CalendarDayDecoration: Equatable {
  /// A single subtle indicator dot (e.g. a journal entry exists on this day).
  case dot(color: HaruColors.Native? = nil)
  /// Up to 3 subtle workload dots reflecting scheduled item density.
  case workload(Int)

  var dotCount: Int {
    switch self {
    case .dot:
      return 1
    case .workload(let count):
      if count <= 0 { return 0 }
      if count == 1 { return 1 }
      if count <= 3 { return 2 }
      return 3
    }
  }

  var customColor: HaruColors.Native? {
    switch self {
    case .dot(let color):
      return color
    case .workload:
      return nil
    }
  }
}

/// Value model for a single rendered day cell in `HaruCalendarGrid`.
struct CalendarDay: Identifiable, Equatable {
  let date: Date
  let dayNumber: Int
  let isToday: Bool
  let isSelected: Bool
  let isInSelectedRange: Bool
  let isRangeStart: Bool
  let isRangeEnd: Bool
  let isFocused: Bool
  let isOutsideMonth: Bool
  let isDisabled: Bool
  let decoration: CalendarDayDecoration?

  var id: Date { date }
}

// MARK: - CalendarSelection

enum CalendarSelectionMode: Equatable, Sendable {
  case single
  case range
}

/// Independent calendar UI state so browsing months or moving keyboard focus
/// never mutates the committed selection.
struct CalendarSelectionState: Equatable {
  var visibleMonth: Date
  var selectedDate: Date?
  var selectedRange: ClosedRange<Date>?
  var focusedDate: Date?
  var hoveredDate: Date?
  var query: String = ""
  var isPickingMonthYear: Bool = false

  init(
    visibleMonth: Date = Date(),
    selectedDate: Date? = nil,
    selectedRange: ClosedRange<Date>? = nil,
    focusedDate: Date? = nil,
    hoveredDate: Date? = nil,
    query: String = "",
    isPickingMonthYear: Bool = false,
    calendar: Calendar = .current
  ) {
    let baseMonth = selectedDate ?? selectedRange?.lowerBound ?? visibleMonth
    self.visibleMonth = CalendarMonth(calendar: calendar, date: baseMonth).date
    self.selectedDate = selectedDate
    self.selectedRange = selectedRange
    self.focusedDate = focusedDate
    self.hoveredDate = hoveredDate
    self.query = query
    self.isPickingMonthYear = isPickingMonthYear
  }

  /// Navigates the visible month without changing `selectedDate`.
  mutating func stepMonth(by delta: Int, calendar: Calendar = .current) {
    visibleMonth = CalendarMonth(calendar: calendar, date: visibleMonth)
      .addingMonths(delta)
      .date
  }

  /// Navigates the visible year without changing `selectedDate`.
  mutating func stepYear(by delta: Int, calendar: Calendar = .current) {
    visibleMonth = CalendarMonth(calendar: calendar, date: visibleMonth)
      .addingYears(delta)
      .date
  }

  /// Moves keyboard focus by `dayOffset` days, updating `visibleMonth` when crossing month boundaries,
  /// without mutating `selectedDate`.
  mutating func moveFocus(
    byDays dayOffset: Int,
    reference: Date = Date(),
    allowedDates: ClosedRange<Date>? = nil,
    calendar: Calendar = .current
  ) {
    let anchor = focusedDate ?? selectedDate ?? calendar.startOfDay(for: reference)
    guard let next = calendar.date(byAdding: .day, value: dayOffset, to: anchor) else { return }
    let normalized = calendar.startOfDay(for: next)
    if let allowedDates {
      let minDay = calendar.startOfDay(for: allowedDates.lowerBound)
      let maxDay = calendar.startOfDay(for: allowedDates.upperBound)
      if normalized < minDay || normalized > maxDay { return }
    }
    focusedDate = normalized
    if !calendar.isDate(normalized, equalTo: visibleMonth, toGranularity: .month) {
      visibleMonth = CalendarMonth(calendar: calendar, date: normalized).date
    }
  }

  /// Jumps `visibleMonth` (and keyboard focus if already active) to today's month without changing `selectedDate`.
  mutating func jumpToToday(reference: Date = Date(), calendar: Calendar = .current) {
    let today = calendar.startOfDay(for: reference)
    visibleMonth = CalendarMonth(calendar: calendar, date: today).date
    if focusedDate != nil {
      focusedDate = today
    }
    isPickingMonthYear = false
  }
}

// MARK: - Presets & Configuration

/// A relative quick-date shortcut rendered as a menu row with its resolved date on the right.
struct HaruDatePreset: Identifiable {
  let id: String
  let title: String
  let systemImage: String
  let resolve: (Date, Calendar) -> Date?

  init(
    id: String,
    title: String,
    systemImage: String,
    resolve: @escaping (Date, Calendar) -> Date?
  ) {
    self.id = id
    self.title = title
    self.systemImage = systemImage
    self.resolve = resolve
  }

  static let today = HaruDatePreset(
    id: "today",
    title: "Today",
    systemImage: "sun.max"
  ) { reference, calendar in
    calendar.startOfDay(for: reference)
  }

  static let tomorrow = HaruDatePreset(
    id: "tomorrow",
    title: "Tomorrow",
    systemImage: "sunrise"
  ) { reference, calendar in
    calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: reference))
  }

  static let nextWeek = HaruDatePreset(
    id: "next-week",
    title: "Next week",
    systemImage: "calendar.badge.plus"
  ) { reference, calendar in
    calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: reference))
  }

  static let yesterday = HaruDatePreset(
    id: "yesterday",
    title: "Yesterday",
    systemImage: "arrow.uturn.backward"
  ) { reference, calendar in
    calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: reference))
  }

  static let standardTaskPresets: [HaruDatePreset] = [.today, .tomorrow, .nextWeek]
  static let journalPresets: [HaruDatePreset] = [.today, .yesterday]
}

/// Explicit configuration for `HaruDatePicker` so Tasks, Notes, and Journal share one calendar component.
struct HaruDatePickerConfiguration {
  var allowsClearing: Bool = true
  var allowsTime: Bool = false
  var allowsNaturalLanguage: Bool = true
  var selectionMode: CalendarSelectionMode = .single
  var allowedDates: ClosedRange<Date>? = nil
  var presets: [HaruDatePreset] = HaruDatePreset.standardTaskPresets
  var fixedWeeks: Bool = false
  var dismissOnSelect: Bool = true

  static let standard = HaruDatePickerConfiguration()

  static let journal = HaruDatePickerConfiguration(
    allowsClearing: false,
    allowsTime: false,
    allowsNaturalLanguage: true,
    presets: HaruDatePreset.journalPresets
  )

  static let calendarNavigation = HaruDatePickerConfiguration(
    allowsClearing: false,
    allowsTime: false,
    allowsNaturalLanguage: true,
    presets: [.today]
  )

  static let reminder = HaruDatePickerConfiguration(
    allowsClearing: true,
    allowsTime: true,
    allowsNaturalLanguage: true,
    presets: HaruDatePreset.standardTaskPresets,
    dismissOnSelect: false
  )
}

// MARK: - Structured Natural-Language Parse Result

struct HaruParsedDate: Equatable, Sendable {
  enum Precision: Equatable, Sendable {
    case day
    case minute
  }

  let date: Date
  let precision: Precision

  var hasTime: Bool { precision == .minute }
}
