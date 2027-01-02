#if os(macOS)
import AppKit
#else
import UIKit
#endif


// MARK: - HaruCalendarGrid

/// Full-width 7-column native calendar grid backed by Foundation's `Calendar`.
/// Supports single-date and range selection, disabled date constraints, hover/focus states,
/// and optional feature-layer day decorations.
final class HaruCalendarGrid: CalendarButtons.Grid {
  let calendar: Calendar
  let visibleMonth: Date
  let referenceDate: Date
  let selectedDate: Date?
  let selectedRange: ClosedRange<Date>?
  let focusedDate: Date?
  let hoveredDate: Date?
  let allowedDates: ClosedRange<Date>?
  let fixedWeeks: Bool
  let dayDecoration: ((Date) -> CalendarDayDecoration?)?
  let onHoverDate: (Date?) -> Void
  let onSelect: (Date) -> Void

  init(calendar: Calendar, visibleMonth: Date, referenceDate: Date, selectedDate: Date?,
       selectedRange: ClosedRange<Date>?, focusedDate: Date?, hoveredDate: Date?,
       allowedDates: ClosedRange<Date>?, fixedWeeks: Bool, dayDecoration: ((Date) -> CalendarDayDecoration?)?,
       onHoverDate: @escaping (Date?) -> Void, onSelect: @escaping (Date) -> Void) {
    self.calendar = calendar
    self.visibleMonth = visibleMonth
    self.referenceDate = referenceDate
    self.selectedDate = selectedDate
    self.selectedRange = selectedRange
    self.focusedDate = focusedDate
    self.hoveredDate = hoveredDate
    self.allowedDates = allowedDates
    self.fixedWeeks = fixedWeeks
    self.dayDecoration = dayDecoration
    self.onHoverDate = onHoverDate
    self.onSelect = onSelect
    super.init(frame: .zero)
    configure()
  }
  required init?(coder: NSCoder) { nil }

  private var month: CalendarMonth {
    CalendarMonth(calendar: calendar, date: visibleMonth)
  }

  private func makeDay(for date: Date) -> CalendarDay {
    let dayNumber = calendar.component(.day, from: date)
    let isToday = calendar.isDate(date, inSameDayAs: referenceDate)
    let isOutsideMonth = !month.contains(date)
    let isDisabled = isDateDisabled(date)

    let isSelected: Bool
    let isInSelectedRange: Bool
    let isRangeStart: Bool
    let isRangeEnd: Bool

    if let range = selectedRange {
      let start = calendar.startOfDay(for: range.lowerBound)
      let end = calendar.startOfDay(for: range.upperBound)
      let current = calendar.startOfDay(for: date)
      isRangeStart = calendar.isDate(current, inSameDayAs: start)
      isRangeEnd = calendar.isDate(current, inSameDayAs: end)
      isSelected = isRangeStart || isRangeEnd
      isInSelectedRange = current > start && current < end
    } else if let selectedDate {
      isSelected = calendar.isDate(selectedDate, inSameDayAs: date)
      isInSelectedRange = false
      isRangeStart = false
      isRangeEnd = false
    } else {
      isSelected = false
      isInSelectedRange = false
      isRangeStart = false
      isRangeEnd = false
    }

    let isFocused = focusedDate.map { calendar.isDate($0, inSameDayAs: date) } ?? false

    return CalendarDay(
      date: date,
      dayNumber: dayNumber,
      isToday: isToday,
      isSelected: isSelected,
      isInSelectedRange: isInSelectedRange,
      isRangeStart: isRangeStart,
      isRangeEnd: isRangeEnd,
      isFocused: isFocused,
      isOutsideMonth: isOutsideMonth,
      isDisabled: isDisabled,
      decoration: dayDecoration?(date)
    )
  }

  private func isDateDisabled(_ date: Date) -> Bool {
    guard let allowedDates else { return false }
    let day = calendar.startOfDay(for: date)
    let lower = calendar.startOfDay(for: allowedDates.lowerBound)
    let upper = calendar.startOfDay(for: allowedDates.upperBound)
    return day < lower || day > upper
  }

  private func configure() {
    let onHoverDate = self.onHoverDate
    let onSelect = self.onSelect
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = calendar.locale ?? .current
    formatter.timeZone = calendar.timeZone
    formatter.dateStyle = .full
    let items = month.days(fixedWeeks: fixedWeeks).map { date -> CalendarButtons.Item in
      let day = makeDay(for: date)
      var parts = [String]()
      if day.isToday { parts.append(String(localized: "Today")) }
      if day.isRangeStart { parts.append(String(localized: "Range start")) }
      if day.isRangeEnd { parts.append(String(localized: "Range end")) }
      if day.isOutsideMonth { parts.append(String(localized: "Outside current month")) }
      return CalendarButtons.Item(title: String(day.dayNumber), label: formatter.string(from: date),
        value: parts.joined(separator: ", "), selected: day.isSelected, current: day.isToday,
        outside: day.isOutsideMonth, disabled: day.isDisabled, focused: day.isFocused,
        interior: day.isInSelectedRange, dots: day.decoration?.dotCount ?? 0,
        dotColor: day.decoration?.customColor, hover: { inside in
          if inside { onHoverDate(date) } else { onHoverDate(nil) }
        }, action: { onSelect(date) })
    }
    let grid = CalendarButtons(columns: 7, height: HaruCalendarMetrics.dayCellHeight,
      gap: HaruCalendarMetrics.cellSpacing, weekdays: month.orderedVeryShortWeekdaySymbols,
      names: month.orderedWeekdaySymbols, items: items)
    #if os(macOS)
      apply(grid, accent: HaruColors.nativeAccent, fill: HaruColors.nativeAccent, enabled: true,
            rightToLeft: userInterfaceLayoutDirection == .rightToLeft)
    #else
      apply(grid, accent: tintColor, fill: tintColor, enabled: true,
            rightToLeft: effectiveUserInterfaceLayoutDirection == .rightToLeft)
    #endif
  }
  #if os(iOS)
    override func tintColorDidChange() { super.tintColorDidChange(); configure() }
  #endif
}

class HaruCalendarView: DateSurface {
  let calendar: Calendar
  let referenceDate: Date
  let allowedDates: ClosedRange<Date>?
  let fixedWeeks: Bool
  let dayDecoration: ((Date) -> CalendarDayDecoration?)?
  var state: CalendarSelectionState {
    didSet {
      guard state != oldValue else { return }
      if state.visibleMonth != oldValue.visibleMonth || state.selectedDate != oldValue.selectedDate ||
        state.selectedRange != oldValue.selectedRange || state.focusedDate != oldValue.focusedDate ||
        state.isPickingMonthYear != oldValue.isPickingMonthYear { refresh() }
      changed?(state)
    }
  }
  private let changed: ((CalendarSelectionState) -> Void)?
  private let onSelectDate: (Date) -> Void
  private var navigating = false
  private var body: DateSurface?
  private lazy var header = HaruCalendarHeader { [weak self] action in
    guard let self else { return }
    switch action {
    case .toggle: state.isPickingMonthYear.toggle()
    case .previous: state.stepMonth(by: -1, calendar: calendar)
    case .today: state.jumpToToday(reference: referenceDate, calendar: calendar)
    case .next: state.stepMonth(by: 1, calendar: calendar)
    }
  }

  init(calendar: Calendar = .current, referenceDate: Date = Date(), allowedDates: ClosedRange<Date>? = nil,
       fixedWeeks: Bool = false, dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil,
       state: CalendarSelectionState, changed: ((CalendarSelectionState) -> Void)? = nil,
       onSelectDate: @escaping (Date) -> Void) {
    self.calendar = calendar
    self.referenceDate = referenceDate
    self.allowedDates = allowedDates
    self.fixedWeeks = fixedWeeks
    self.dayDecoration = dayDecoration
    self.state = state
    self.changed = changed
    self.onSelectDate = onSelectDate
    super.init(frame: .zero)
    addSubview(header)
    refresh()
  }
  required init?(coder: NSCoder) { nil }

  private func refresh() {
    let month = CalendarMonth(calendar: calendar, date: state.visibleMonth)
    header.configure(month: month, picking: state.isPickingMonthYear, today: referenceDate)
    body?.removeFromSuperview()
    let panel: DateSurface
    if state.isPickingMonthYear {
      panel = HaruMonthYearPicker(calendar: calendar, visibleMonth: state.visibleMonth, referenceDate: referenceDate,
        onSelectMonth: { [weak self] date in
          guard let self else { return }
          var next = state
          next.visibleMonth = date
          next.isPickingMonthYear = false
          state = next
        }, onReturnToCurrentMonth: { [weak self] in
          guard let self else { return }
          state.jumpToToday(reference: referenceDate, calendar: calendar)
        })
    } else {
      panel = HaruCalendarGrid(calendar: calendar, visibleMonth: state.visibleMonth,
        referenceDate: referenceDate, selectedDate: state.selectedDate, selectedRange: state.selectedRange,
        focusedDate: navigating ? state.focusedDate : nil, hoveredDate: state.hoveredDate, allowedDates: allowedDates,
        fixedWeeks: fixedWeeks, dayDecoration: dayDecoration,
        onHoverDate: { [weak self] in self?.state.hoveredDate = $0 },
        onSelect: { [weak self] in self?.select($0) })
    }
    body = panel
    addSubview(panel)
    invalidateIntrinsicContentSize()
    arrange()
  }

  private func select(_ date: Date) {
    if let allowedDates, !(calendar.startOfDay(for: allowedDates.lowerBound)...calendar.startOfDay(for: allowedDates.upperBound)).contains(calendar.startOfDay(for: date)) { return }
    navigating = false
    var next = state
    next.focusedDate = date
    next.visibleMonth = CalendarMonth(calendar: calendar, date: date).date
    if next.selectedRange == nil { next.selectedDate = date }
    state = next
    onSelectDate(date)
  }

  private var top: CGFloat { HaruCalendarMetrics.headerButtonSize + 8 }
  override var intrinsicContentSize: CGSize {
    CGSize(width: HaruCalendarMetrics.popoverWidth, height: top + (body?.intrinsicContentSize.height ?? 0))
  }
  private func arrange() {
    header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: top - 8)
    body?.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
  }
  private func move(_ delta: Int) {
    navigating = true
    state.moveFocus(byDays: delta, reference: referenceDate, allowedDates: allowedDates, calendar: calendar)
  }
  #if os(macOS)
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func layout() { super.layout(); arrange() }
    override func keyDown(with event: NSEvent) {
      switch event.keyCode {
      case 123: move(-1)
      case 124: move(1)
      case 125: move(7)
      case 126: move(-7)
      case 116, 121:
        let delta = event.keyCode == 116 ? -1 : 1
        if event.modifierFlags.contains(.shift) { state.stepYear(by: delta, calendar: calendar) }
        else { state.stepMonth(by: delta, calendar: calendar) }
      case 36, 49: if let date = state.focusedDate { select(date) }
      default: super.keyDown(with: event)
      }
    }
  #else
    override var canBecomeFirstResponder: Bool { true }
    override func layoutSubviews() { super.layoutSubviews(); arrange() }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      guard let key = presses.first?.key else { super.pressesBegan(presses, with: event); return }
      switch key.keyCode {
      case .keyboardLeftArrow: move(-1)
      case .keyboardRightArrow: move(1)
      case .keyboardUpArrow: move(-7)
      case .keyboardDownArrow: move(7)
      case .keyboardPageUp, .keyboardPageDown:
        let delta = key.keyCode == .keyboardPageUp ? -1 : 1
        if key.modifierFlags.contains(.shift) { state.stepYear(by: delta, calendar: calendar) }
        else { state.stepMonth(by: delta, calendar: calendar) }
      case .keyboardReturnOrEnter, .keyboardSpacebar: if let date = state.focusedDate { select(date) }
      default: super.pressesBegan(presses, with: event)
      }
    }
  #endif
}

final class HaruEmbeddedCalendar: HaruCalendarView {
  init(selection: Date, calendar: Calendar = .current, referenceDate: Date = Date(),
       allowedDates: ClosedRange<Date>? = nil, fixedWeeks: Bool = false,
       dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil, onSelect: ((Date) -> Void)? = nil) {
    super.init(calendar: calendar, referenceDate: referenceDate, allowedDates: allowedDates,
               fixedWeeks: fixedWeeks, dayDecoration: dayDecoration,
               state: CalendarSelectionState(selectedDate: selection, calendar: calendar)) { date in
      onSelect?(calendar.startOfDay(for: date))
    }
  }
  required init?(coder: NSCoder) { nil }
}
