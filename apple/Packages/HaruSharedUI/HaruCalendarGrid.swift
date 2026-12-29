import SwiftUI

// MARK: - HaruCalendarGrid

/// Full-width 7-column SwiftUI calendar grid backed by Foundation's `Calendar`.
/// Supports single-date and range selection, disabled date constraints, hover/focus states,
/// and optional feature-layer day decorations.
struct HaruCalendarGrid: View {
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

  private var columns: [GridItem] {
    Array(
      repeating: GridItem(.flexible(minimum: 0), spacing: HaruCalendarMetrics.cellSpacing),
      count: 7
    )
  }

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

  var body: some View {
    let weekdayLabels = month.orderedVeryShortWeekdaySymbols
    let weekdayFullNames = month.orderedWeekdaySymbols
    let days = month.days(fixedWeeks: fixedWeeks)

    VStack(spacing: 4) {
      // Weekday header row
      LazyVGrid(columns: columns, spacing: HaruCalendarMetrics.cellSpacing) {
        ForEach(Array(weekdayLabels.enumerated()), id: \.offset) { index, symbol in
          Text(symbol)
            .font(HaruCalendarMetrics.weekdayFont)
            .foregroundStyle(HaruColors.textTertiary)
            .frame(maxWidth: .infinity)
            .frame(height: 20)
            .accessibilityLabel(
              weekdayFullNames.indices.contains(index) ? weekdayFullNames[index] : symbol
            )
        }
      }

      // Day grid
      LazyVGrid(columns: columns, spacing: HaruCalendarMetrics.cellSpacing) {
        ForEach(days, id: \.self) { date in
          let day = makeDay(for: date)
          let isHovered = hoveredDate.map { calendar.isDate($0, inSameDayAs: date) } ?? false
          HaruCalendarDayCell(
            day: day,
            calendar: calendar,
            isHovered: isHovered,
            onHoverChanged: { hovering in
              if hovering {
                onHoverDate(date)
              } else if isHovered {
                onHoverDate(nil)
              }
            },
            onSelect: {
              onSelect(date)
            }
          )
        }
      }
    }
    .frame(maxWidth: .infinity)
  }
}

// MARK: - HaruCalendarView

/// Complete reusable calendar surface: interactive month/year header, inline month/year picker,
/// full-width 7-column day grid, and keyboard navigation.
/// Can be embedded directly (e.g., Journal sidebar, Calendar panel) or composed inside `HaruDatePicker`.
struct HaruCalendarView: View {
  let calendar: Calendar
  let referenceDate: Date
  var allowedDates: ClosedRange<Date>? = nil
  var fixedWeeks: Bool = false
  var dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil
  @Binding var state: CalendarSelectionState
  let onSelectDate: (Date) -> Void

  @FocusState private var isGridFocused: Bool
  #if os(macOS)
    @SwiftUI.State private var navigatingDays = false
  #endif

  private var highlightedDay: Date? {
    #if os(macOS)
      guard navigatingDays else { return nil }
    #endif
    return isGridFocused ? state.focusedDate : nil
  }

  init(
    calendar: Calendar = .current,
    referenceDate: Date = Date(),
    allowedDates: ClosedRange<Date>? = nil,
    fixedWeeks: Bool = false,
    dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil,
    state: Binding<CalendarSelectionState>,
    onSelectDate: @escaping (Date) -> Void
  ) {
    self.calendar = calendar
    self.referenceDate = referenceDate
    self.allowedDates = allowedDates
    self.fixedWeeks = fixedWeeks
    self.dayDecoration = dayDecoration
    self._state = state
    self.onSelectDate = onSelectDate
  }

  private var visibleCalendarMonth: CalendarMonth {
    CalendarMonth(calendar: calendar, date: state.visibleMonth)
  }

  var body: some View {
    VStack(spacing: 8) {
      HaruCalendarHeader(
        month: visibleCalendarMonth,
        isPickingMonthYear: state.isPickingMonthYear,
        referenceDate: referenceDate,
        onToggleMonthYearPicker: {
          state.isPickingMonthYear.toggle()
        },
        onPreviousMonth: {
          state.stepMonth(by: -1, calendar: calendar)
        },
        onToday: {
          state.jumpToToday(reference: referenceDate, calendar: calendar)
        },
        onNextMonth: {
          state.stepMonth(by: 1, calendar: calendar)
        }
      )

      if state.isPickingMonthYear {
        HaruMonthYearPicker(
          calendar: calendar,
          visibleMonth: state.visibleMonth,
          referenceDate: referenceDate,
          onSelectMonth: { monthStart in
            state.visibleMonth = monthStart
            state.isPickingMonthYear = false
          },
          onReturnToCurrentMonth: {
            state.jumpToToday(reference: referenceDate, calendar: calendar)
          }
        )
      } else {
        HaruCalendarGrid(
          calendar: calendar,
          visibleMonth: state.visibleMonth,
          referenceDate: referenceDate,
          selectedDate: state.selectedDate,
          selectedRange: state.selectedRange,
          focusedDate: highlightedDay,
          hoveredDate: state.hoveredDate,
          allowedDates: allowedDates,
          fixedWeeks: fixedWeeks,
          dayDecoration: dayDecoration,
          onHoverDate: { state.hoveredDate = $0 },
          onSelect: { date in
            #if os(macOS)
              navigatingDays = false
            #endif
            state.focusedDate = date
            if !calendar.isDate(date, equalTo: state.visibleMonth, toGranularity: .month) {
              state.visibleMonth = CalendarMonth(calendar: calendar, date: date).date
            }
            onSelectDate(date)
          }
        )
        .focusable()
        .focusEffectDisabled(true)
        .focused($isGridFocused)
        .onChange(of: isGridFocused) { _, focused in
          #if os(macOS)
            if !focused { navigatingDays = false }
          #endif
          if focused && state.focusedDate == nil {
            state.focusedDate = state.selectedDate ?? calendar.startOfDay(for: referenceDate)
          }
        }
        #if os(macOS)
          .onKeyPress(phases: .down) { press in
            let result = handleKeyPress(press)
            if result == .handled && press.key != .return && press.key != .space {
              navigatingDays = true
            }
            return result
          }
        #endif
      }
    }
    .frame(maxWidth: .infinity)
  }

  #if os(macOS)
    private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
      guard !HaruIMEState.hasMarkedText else { return .ignored }
      switch press.key {
      case .leftArrow:
        state.moveFocus(byDays: -1, reference: referenceDate, allowedDates: allowedDates, calendar: calendar)
        return .handled
      case .rightArrow:
        state.moveFocus(byDays: 1, reference: referenceDate, allowedDates: allowedDates, calendar: calendar)
        return .handled
      case .upArrow:
        state.moveFocus(byDays: -7, reference: referenceDate, allowedDates: allowedDates, calendar: calendar)
        return .handled
      case .downArrow:
        state.moveFocus(byDays: 7, reference: referenceDate, allowedDates: allowedDates, calendar: calendar)
        return .handled
      case .pageUp:
        if press.modifiers.contains(.shift) {
          state.stepYear(by: -1, calendar: calendar)
        } else {
          state.stepMonth(by: -1, calendar: calendar)
        }
        return .handled
      case .pageDown:
        if press.modifiers.contains(.shift) {
          state.stepYear(by: 1, calendar: calendar)
        } else {
          state.stepMonth(by: 1, calendar: calendar)
        }
        return .handled
      case .return, .space:
        if let focused = state.focusedDate {
          onSelectDate(focused)
          return .handled
        }
        return .ignored
      default:
        return .ignored
      }
    }
  #endif
}

// MARK: - Embedded Single-Date Convenience Wrapper

/// Standalone full-width calendar bound directly to a `Date` (e.g. Journal inspector calendar tab
/// or CalendarPanel jump-to-date popover).
struct HaruEmbeddedCalendar: View {
  @Binding var selection: Date
  var calendar: Calendar = .current
  var referenceDate: Date = Date()
  var allowedDates: ClosedRange<Date>? = nil
  var fixedWeeks: Bool = false
  var dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil
  var onSelect: ((Date) -> Void)? = nil

  @SwiftUI.State private var state: CalendarSelectionState

  init(
    selection: Binding<Date>,
    calendar: Calendar = .current,
    referenceDate: Date = Date(),
    allowedDates: ClosedRange<Date>? = nil,
    fixedWeeks: Bool = false,
    dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil,
    onSelect: ((Date) -> Void)? = nil
  ) {
    self._selection = selection
    self.calendar = calendar
    self.referenceDate = referenceDate
    self.allowedDates = allowedDates
    self.fixedWeeks = fixedWeeks
    self.dayDecoration = dayDecoration
    self.onSelect = onSelect
    _state = SwiftUI.State(
      initialValue: CalendarSelectionState(
        visibleMonth: selection.wrappedValue,
        selectedDate: selection.wrappedValue,
        calendar: calendar
      )
    )
  }

  var body: some View {
    HaruCalendarView(
      calendar: calendar,
      referenceDate: referenceDate,
      allowedDates: allowedDates,
      fixedWeeks: fixedWeeks,
      dayDecoration: dayDecoration,
      state: $state
    ) { picked in
      let normalized = calendar.startOfDay(for: picked)
      state.selectedDate = normalized
      selection = normalized
      onSelect?(normalized)
    }
    .onChange(of: selection) { _, next in
      let normalized = calendar.startOfDay(for: next)
      state.selectedDate = normalized
      if !calendar.isDate(normalized, equalTo: state.visibleMonth, toGranularity: .month) {
        state.visibleMonth = CalendarMonth(calendar: calendar, date: normalized).date
      }
    }
  }
}
