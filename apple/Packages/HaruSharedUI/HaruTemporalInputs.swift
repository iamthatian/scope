import Foundation
import SwiftUI

// MARK: - HaruDurationParser

/// Parses and formats compact duration expressions in English and Korean
/// (e.g., "90m", "1h 30m", "2h", "1.5h", "45분", "1시간 30분") into normalized minutes.
enum HaruDurationParser {
  static func parseMinutes(_ raw: String) -> Int? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !trimmed.isEmpty else { return nil }

    // Plain integer treated as minutes.
    if let plain = Int(trimmed), plain > 0 {
      return plain
    }

    var totalMinutes: Double = 0
    var matchedAny = false

    // Match English & Korean hour/minute tokens.
    let pattern = #"(\d+(?:\.\d+)?)\s*(hours?|hrs?|h|시간|minutes?|mins?|m|분)"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
    let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
    let matches = regex.matches(in: trimmed, options: [], range: nsRange)

    var coveredLength = 0
    for match in matches {
      guard match.numberOfRanges == 3,
        let valueRange = Range(match.range(at: 1), in: trimmed),
        let unitRange = Range(match.range(at: 2), in: trimmed),
        let number = Double(trimmed[valueRange])
      else { continue }

      let unit = String(trimmed[unitRange])
      if unit.hasPrefix("h") || unit == "시간" {
        totalMinutes += number * 60.0
      } else {
        totalMinutes += number
      }
      coveredLength += match.range.length
      matchedAny = true
    }

    // Ensure no unparsed junk characters remain besides whitespace.
    let nonWhitespaceCount = trimmed.filter { !$0.isWhitespace }.count
    let matchedNonWhitespace = matches.reduce(0) { acc, m in
      guard let r = Range(m.range, in: trimmed) else { return acc }
      return acc + trimmed[r].filter { !$0.isWhitespace }.count
    }
    guard matchedAny, coveredLength > 0, matchedNonWhitespace == nonWhitespaceCount else {
      return nil
    }

    let rounded = Int(totalMinutes.rounded())
    return rounded > 0 ? rounded : nil
  }

  static func format(minutes: Int) -> String {
    guard minutes > 0 else { return "0m" }
    let hours = minutes / 60
    let mins = minutes % 60
    if hours > 0 && mins > 0 { return "\(hours)h \(mins)m" }
    if hours > 0 { return "\(hours)h" }
    return "\(mins)m"
  }
}

// MARK: - HaruDateInputParser

/// Deterministic offline bilingual (English & Korean) date and time parser.
/// Resolves expressions against an explicit reference date and `Calendar` (time zone, locale, firstWeekday).
/// Feature views can also inject `crates/haru-input` (`InputPlan.read`) via `HaruDatePicker.parseDate`.
enum HaruDateInputParser {
  static func parse(
    _ raw: String,
    reference: Date = Date(),
    calendar: Calendar = .current
  ) -> Date? {
    parseDetailed(raw, reference: reference, calendar: calendar)?.date
  }

  static func parseDetailed(
    _ raw: String,
    reference: Date = Date(),
    calendar: Calendar = .current
  ) -> HaruParsedDate? {
    let normalized = raw
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
      .lowercased()
    guard !normalized.isEmpty else { return nil }

    // 1) Check optional trailing time component (English: "at 9am", "at 14:30"; Korean: "오전 9시", "오후 2시 30분", "14시 30분")
    let (datePart, timeComponents) = extractTime(from: normalized)

    if let dayDate = parseDayOnly(datePart, reference: reference, calendar: calendar) {
      if let time = timeComponents {
        var comps = calendar.dateComponents([.year, .month, .day], from: dayDate)
        comps.hour = time.hour
        comps.minute = time.minute
        comps.second = 0
        if let combined = calendar.date(from: comps) {
          return HaruParsedDate(date: combined, precision: .minute)
        }
      }
      return HaruParsedDate(date: dayDate, precision: .day)
    }

    return nil
  }

  private static func parseDayOnly(
    _ raw: String,
    reference: Date,
    calendar: Calendar
  ) -> Date? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let startOfToday = calendar.startOfDay(for: reference)

    switch trimmed {
    case "today", "오늘":
      return startOfToday
    case "tomorrow", "tmr", "내일":
      return calendar.date(byAdding: .day, value: 1, to: startOfToday)
    case "day after tomorrow", "모레":
      return calendar.date(byAdding: .day, value: 2, to: startOfToday)
    case "yesterday", "어제":
      return calendar.date(byAdding: .day, value: -1, to: startOfToday)
    case "next week", "다음 주", "다음주":
      return calendar.date(byAdding: .day, value: 7, to: startOfToday)
    default:
      break
    }

    // English: "in N days" / "in N day"
    if let days = matchFirstInt(in: trimmed, pattern: #"^in\s+(\d+)\s+days?$"#) {
      return calendar.date(byAdding: .day, value: days, to: startOfToday)
    }

    // Korean: "N일 후" / "N일 뒤"
    if let days = matchFirstInt(in: trimmed, pattern: #"^(\d+)\s*일\s*(후|뒤)$"#) {
      return calendar.date(byAdding: .day, value: days, to: startOfToday)
    }

    // English: "next monday" .. "next sunday"
    if trimmed.hasPrefix("next ") {
      let rest = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
      if let targetWeekday = englishWeekday(rest) {
        return nextWeekdayDate(targetWeekday, after: startOfToday, forceNextWeek: true, calendar: calendar)
      }
    }

    // Korean: "다음 주 월요일" / "다음주 월요일"
    for prefix in ["다음 주 ", "다음주 "] where trimmed.hasPrefix(prefix) {
      let rest = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
      if let targetWeekday = koreanWeekday(rest) {
        return nextWeekdayDate(targetWeekday, after: startOfToday, forceNextWeek: true, calendar: calendar)
      }
    }

    // ISO date YYYY-MM-DD (interpreted as local calendar day, never UTC midnight shift).
    if let iso = parseISODate(trimmed, calendar: calendar) {
      return iso
    }

    // Korean month-day: "12월 31일" or "2026년 12월 31일"
    if let krDate = parseKoreanMonthDay(trimmed, reference: startOfToday, calendar: calendar) {
      return krDate
    }

    // English month-day: "december 31", "dec 31", "dec 31 2027", "december 31, 2027"
    if let enDate = parseEnglishMonthDay(trimmed, reference: startOfToday, calendar: calendar) {
      return enDate
    }

    return nil
  }

  private static func extractTime(from input: String) -> (String, (hour: Int, minute: Int)?) {
    // English: "<date> at 9am", "<date> at 9:30 pm", "<date> at 14:30", "<date> 14:30"
    if let match = matchRegex(
      in: input,
      pattern: #"^(.+?)\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)$"#
    ) {
      let datePart = match[1]
      if var hour = Int(match[2]), (1...12).contains(hour) {
        let minute = match[3].isEmpty ? 0 : (Int(match[3]) ?? -1)
        let meridiem = match[4]
        if (0...59).contains(minute) {
          if meridiem == "am" {
            hour = (hour == 12) ? 0 : hour
          } else {
            hour = (hour == 12) ? 12 : hour + 12
          }
          return (datePart, (hour, minute))
        }
      }
    }

    if let match = matchRegex(
      in: input,
      pattern: #"^(.+?)\s+(?:at\s+)?(\d{1,2}):(\d{2})$"#
    ) {
      let datePart = match[1]
      if let hour = Int(match[2]), let minute = Int(match[3]),
        (0...23).contains(hour), (0...59).contains(minute)
      {
        return (datePart, (hour, minute))
      }
    }

    // Korean: "<date> 오전 9시", "<date> 오후 2시 30분", "<date> 14시 30분"
    if let match = matchRegex(
      in: input,
      pattern: #"^(.+?)\s+(?:(오전|오후)\s*)?(\d{1,2})시(?:\s*(\d{1,2})분)?$"#
    ) {
      let datePart = match[1]
      let meridiem = match[2]
      if var hour = Int(match[3]) {
        let minute = match[4].isEmpty ? 0 : (Int(match[4]) ?? -1)
        if (0...59).contains(minute) {
          if meridiem == "오전" {
            guard (1...12).contains(hour) else { return (input, nil) }
            hour = (hour == 12) ? 0 : hour
          } else if meridiem == "오후" {
            guard (1...12).contains(hour) else { return (input, nil) }
            hour = (hour == 12) ? 12 : hour + 12
          } else {
            guard (0...23).contains(hour) else { return (input, nil) }
          }
          return (datePart, (hour, minute))
        }
      }
    }

    return (input, nil)
  }

  private static func parseISODate(_ raw: String, calendar: Calendar) -> Date? {
    let parts = raw.split(separator: "-")
    guard parts.count == 3,
      let year = Int(parts[0]), parts[0].count == 4,
      let month = Int(parts[1]), (1...12).contains(month),
      let day = Int(parts[2]), (1...31).contains(day)
    else { return nil }
    return validatedDate(year: year, month: month, day: day, calendar: calendar)
  }

  private static func parseKoreanMonthDay(_ raw: String, reference: Date, calendar: Calendar) -> Date? {
    if let m = matchRegex(in: raw, pattern: #"^(?:(\d{4})년\s*)?(\d{1,2})월\s*(\d{1,2})일$"#) {
      let explicitYear = m[1].isEmpty ? nil : Int(m[1])
      guard let month = Int(m[2]), let day = Int(m[3]) else { return nil }
      let year = explicitYear ?? calendar.component(.year, from: reference)
      return validatedDate(year: year, month: month, day: day, calendar: calendar)
    }
    return nil
  }

  private static func parseEnglishMonthDay(_ raw: String, reference: Date, calendar: Calendar) -> Date? {
    let cleaned = raw.replacingOccurrences(of: ",", with: "")
    guard let m = matchRegex(in: cleaned, pattern: #"^([a-z]+)\s+(\d{1,2})(?:\s+(\d{4}))?$"#) else {
      return nil
    }
    guard let month = englishMonth(m[1]), let day = Int(m[2]) else { return nil }
    let year = m[3].isEmpty ? calendar.component(.year, from: reference) : (Int(m[3]) ?? 0)
    return validatedDate(year: year, month: month, day: day, calendar: calendar)
  }

  private static func validatedDate(year: Int, month: Int, day: Int, calendar: Calendar) -> Date? {
    guard (1...12).contains(month), (1...31).contains(day) else { return nil }
    var comps = DateComponents()
    comps.year = year
    comps.month = month
    comps.day = day
    guard let date = calendar.date(from: comps) else { return nil }
    let verified = calendar.dateComponents([.year, .month, .day], from: date)
    guard verified.year == year && verified.month == month && verified.day == day else { return nil }
    return date
  }

  private static func nextWeekdayDate(
    _ targetWeekday: Int,
    after startOfToday: Date,
    forceNextWeek: Bool,
    calendar: Calendar
  ) -> Date? {
    let todayWeekday = calendar.component(.weekday, from: startOfToday)
    if forceNextWeek {
      // Advance into the next calendar week respecting `calendar.firstWeekday`.
      let daysSinceWeekStart = (todayWeekday - calendar.firstWeekday + 7) % 7
      guard let thisWeekStart = calendar.date(byAdding: .day, value: -daysSinceWeekStart, to: startOfToday),
        let nextWeekStart = calendar.date(byAdding: .day, value: 7, to: thisWeekStart)
      else { return nil }
      let targetOffset = (targetWeekday - calendar.firstWeekday + 7) % 7
      return calendar.date(byAdding: .day, value: targetOffset, to: nextWeekStart)
    }
    var delta = (targetWeekday - todayWeekday + 7) % 7
    if delta == 0 { delta = 7 }
    return calendar.date(byAdding: .day, value: delta, to: startOfToday)
  }

  private static func englishWeekday(_ token: String) -> Int? {
    switch token {
    case "sunday", "sun": return 1
    case "monday", "mon": return 2
    case "tuesday", "tue", "tues": return 3
    case "wednesday", "wed": return 4
    case "thursday", "thu", "thur", "thurs": return 5
    case "friday", "fri": return 6
    case "saturday", "sat": return 7
    default: return nil
    }
  }

  private static func koreanWeekday(_ token: String) -> Int? {
    switch token {
    case "일요일", "일": return 1
    case "월요일", "월": return 2
    case "화요일", "화": return 3
    case "수요일", "수": return 4
    case "목요일", "목": return 5
    case "금요일", "금": return 6
    case "토요일", "토": return 7
    default: return nil
    }
  }

  private static func englishMonth(_ token: String) -> Int? {
    switch token {
    case "jan", "january": return 1
    case "feb", "february": return 2
    case "mar", "march": return 3
    case "apr", "april": return 4
    case "may": return 5
    case "jun", "june": return 6
    case "jul", "july": return 7
    case "aug", "august": return 8
    case "sep", "sept", "september": return 9
    case "oct", "october": return 10
    case "nov", "november": return 11
    case "dec", "december": return 12
    default: return nil
    }
  }

  private static func matchFirstInt(in text: String, pattern: String) -> Int? {
    guard let groups = matchRegex(in: text, pattern: pattern), groups.count > 1 else { return nil }
    return Int(groups[1])
  }

  private static func matchRegex(in text: String, pattern: String) -> [String]? {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    guard let match = regex.firstMatch(in: text, options: [], range: range) else { return nil }
    var groups: [String] = []
    for i in 0..<match.numberOfRanges {
      let r = match.range(at: i)
      if r.location != NSNotFound, let swiftRange = Range(r, in: text) {
        groups.append(String(text[swiftRange]))
      } else {
        groups.append("")
      }
    }
    return groups
  }

  static func displayLabel(for date: Date, includeTime: Bool = false, calendar: Calendar = .current) -> String {
    let dayText: String
    if calendar.isDateInToday(date) {
      dayText = "Today"
    } else if calendar.isDateInTomorrow(date) {
      dayText = "Tomorrow"
    } else if calendar.isDateInYesterday(date) {
      dayText = "Yesterday"
    } else if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
      dayText = date.formatted(.dateTime.month(.abbreviated).day())
    } else {
      dayText = date.formatted(.dateTime.month(.abbreviated).day().year())
    }
    if includeTime {
      return "\(dayText), \(date.formatted(date: .omitted, time: .shortened))"
    }
    return dayText
  }
}

// MARK: - HaruDatePickerContent

/// Reusable custom date-picker popover content composed of:
/// 1) Compact natural-language input with live parsed preview
/// 2) Menu-row quick-date presets with right-aligned resolved dates
/// 3) Full-width custom SwiftUI calendar grid (`HaruCalendarView`)
/// 4) Optional progressive-disclosure time controls (only when time is relevant)
/// 5) Quiet footer with Clear action (no unnecessary Done button for simple date selection)
struct HaruDatePickerContent: View {
  let selectedDate: Date?
  let configuration: HaruDatePickerConfiguration
  var calendar: Calendar = .current
  var referenceDate: Date = Date()
  var parseDate: ((String) -> Date?)? = nil
  var dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil
  var onClear: (() -> Void)? = nil
  var onDismiss: (() -> Void)? = nil
  let onSelect: (Date) -> Void

  @SwiftUI.State private var calendarState: CalendarSelectionState
  @SwiftUI.State private var nlDraft = ""
  @SwiftUI.State private var nlError: String? = nil
  @SwiftUI.State private var draftTime: DateComponents
  @Environment(\.locale) private var locale

  init(
    selectedDate: Date?,
    configuration: HaruDatePickerConfiguration = .standard,
    calendar: Calendar = .current,
    referenceDate: Date = Date(),
    parseDate: ((String) -> Date?)? = nil,
    dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil,
    onClear: (() -> Void)? = nil,
    onDismiss: (() -> Void)? = nil,
    onSelect: @escaping (Date) -> Void
  ) {
    self.selectedDate = selectedDate
    self.configuration = configuration
    self.calendar = calendar
    self.referenceDate = referenceDate
    self.parseDate = parseDate
    self.dayDecoration = dayDecoration
    self.onClear = onClear
    self.onDismiss = onDismiss
    self.onSelect = onSelect
    _calendarState = SwiftUI.State(
      initialValue: CalendarSelectionState(
        visibleMonth: selectedDate ?? referenceDate,
        selectedDate: selectedDate,
        calendar: calendar
      )
    )
    _draftTime = SwiftUI.State(
      initialValue: calendar.dateComponents([.hour, .minute], from: selectedDate ?? referenceDate)
    )
  }

  private var parsedPreview: HaruParsedDate? {
    let trimmed = nlDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let custom = parseDate?(trimmed) {
      let comps = calendar.dateComponents([.hour, .minute], from: custom)
      let hasTime = (comps.hour ?? 0) != 0 || (comps.minute ?? 0) != 0
      return HaruParsedDate(date: custom, precision: hasTime ? .minute : .day)
    }
    return HaruDateInputParser.parseDetailed(trimmed, reference: referenceDate, calendar: calendar)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if configuration.allowsNaturalLanguage {
        HaruDateInput(
          text: $nlDraft,
          parsedPreview: parsedPreview,
          errorMessage: nlError,
          calendar: calendar,
          includeTime: configuration.allowsTime,
          onCommit: { commitNaturalLanguage() },
          onCommitDate: { parsed in commitParsed(parsed) }
        )
        .onChange(of: nlDraft) { _, _ in
          if nlError != nil { nlError = nil }
        }
      }

      if !configuration.presets.isEmpty {
        HaruDatePresets(
          presets: configuration.presets,
          selectedDate: calendarState.selectedDate,
          referenceDate: referenceDate,
          calendar: calendar,
          allowedDates: configuration.allowedDates
        ) { target in
          handleDayPick(target)
        }
      }

      if configuration.allowsNaturalLanguage || !configuration.presets.isEmpty {
        Divider().overlay(HaruColors.borderSubtle)
      }

      HaruCalendarView(
        calendar: calendar,
        referenceDate: referenceDate,
        allowedDates: configuration.allowedDates,
        fixedWeeks: configuration.fixedWeeks,
        dayDecoration: dayDecoration,
        state: $calendarState
      ) { picked in
        handleDayPick(picked)
      }

      if configuration.allowsTime {
        Divider().overlay(HaruColors.borderSubtle)
        HStack(spacing: 8) {
          Label("Time", systemImage: "clock")
            .font(HaruTypography.compactControl)
            .foregroundStyle(HaruColors.textSecondary)

          Spacer()

          timeSelectors
        }
      }

      if shouldShowFooter {
        Divider().overlay(HaruColors.borderSubtle)
        HStack(spacing: 8) {
          if configuration.allowsClearing, let onClear, selectedDate != nil {
            HaruButton("Clear date") {
              onClear()
              onDismiss?()
            }
            .buttonStyle(.haru(.ghost, scale: .compact))
          }

          Spacer()

          if configuration.allowsTime {
            HaruButton("Save") {
              let combined = mergeDate(calendarState.selectedDate ?? referenceDate, withTimeFrom: draftTime)
              onSelect(combined)
              onDismiss?()
            }
            .buttonStyle(.haru(.primary, scale: .compact))
          }
        }
      }
    }
    .padding(.horizontal, HaruCalendarMetrics.horizontalPadding)
    .padding(.vertical, HaruCalendarMetrics.verticalPadding)
    #if os(macOS)
      .frame(width: HaruCalendarMetrics.popoverWidth)
    #else
      .frame(maxWidth: .infinity)
    #endif
  }

  private var shouldShowFooter: Bool {
    (configuration.allowsClearing && onClear != nil && selectedDate != nil) || configuration.allowsTime
  }

  private func handleDayPick(_ day: Date) {
    let normalizedDay = calendar.startOfDay(for: day)
    calendarState.selectedDate = normalizedDay
    if configuration.allowsTime {
      let combined = mergeDate(normalizedDay, withTimeFrom: draftTime)
      onSelect(combined)
      if configuration.dismissOnSelect {
        onDismiss?()
      }
    } else {
      onSelect(normalizedDay)
      if configuration.dismissOnSelect {
        onDismiss?()
      }
    }
  }

  private func commitNaturalLanguage() {
    guard let parsed = parsedPreview else {
      nlError = "Could not interpret date."
      return
    }
    nlError = nil
    commitParsed(parsed)
  }

  private func commitParsed(_ parsed: HaruParsedDate) {
    if configuration.allowsTime {
      if parsed.hasTime {
        draftTime = calendar.dateComponents([.hour, .minute], from: parsed.date)
        calendarState.selectedDate = calendar.startOfDay(for: parsed.date)
        onSelect(parsed.date)
      } else {
        let combined = mergeDate(parsed.date, withTimeFrom: draftTime)
        calendarState.selectedDate = calendar.startOfDay(for: parsed.date)
        onSelect(combined)
      }
    } else {
      let normalized = calendar.startOfDay(for: parsed.date)
      calendarState.selectedDate = normalized
      onSelect(normalized)
    }
    onDismiss?()
  }

  private var timeSelectors: some View {
    HaruClockSelectors(draftTime: $draftTime, calendar: calendar)
  }

  private func mergeDate(_ day: Date, withTimeFrom timeComps: DateComponents) -> Date {
    var dayComps = calendar.dateComponents([.year, .month, .day], from: day)
    dayComps.hour = timeComps.hour
    dayComps.minute = timeComps.minute
    dayComps.second = 0
    return calendar.date(from: dayComps) ?? day
  }
}

// MARK: - HaruDatePicker

/// Inline date (or local date-time) trigger opening Haru's custom contextual calendar popover.
struct HaruDatePicker: View {
  let label: String
  let date: Date?
  var placeholder: String = "No date"
  var includeTime: Bool = false
  var variant: HaruInputVariant = .inline
  var scale: HaruControlScale = .compact
  var popoverID: String? = nil
  var configuration: HaruDatePickerConfiguration? = nil
  var calendar: Calendar = .current
  var parseDate: ((String) -> Date?)? = nil
  var dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil
  var onClear: (() -> Void)? = nil
  let onSelect: (Date) -> Void

  @SwiftUI.State private var isPresented = false
  @SwiftUI.State private var fallbackID = UUID().uuidString
  @Environment(\.haruAccent) private var accent

  init(
    label: String,
    date: Date?,
    placeholder: String = "No date",
    includeTime: Bool = false,
    variant: HaruInputVariant = .inline,
    scale: HaruControlScale = .compact,
    popoverID: String? = nil,
    configuration: HaruDatePickerConfiguration? = nil,
    calendar: Calendar = .current,
    parseDate: ((String) -> Date?)? = nil,
    dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil,
    onClear: (() -> Void)? = nil,
    onSelect: @escaping (Date) -> Void
  ) {
    self.label = label
    self.date = date
    self.placeholder = placeholder
    self.includeTime = includeTime
    self.variant = variant
    self.scale = scale
    self.popoverID = popoverID
    self.configuration = configuration
    self.calendar = calendar
    self.parseDate = parseDate
    self.dayDecoration = dayDecoration
    self.onClear = onClear
    self.onSelect = onSelect
  }

  private var resolvedConfiguration: HaruDatePickerConfiguration {
    if var explicit = configuration {
      if includeTime {
        explicit.allowsTime = true
        explicit.dismissOnSelect = false
      }
      return explicit
    }
    return HaruDatePickerConfiguration(
      allowsClearing: onClear != nil,
      allowsTime: includeTime,
      allowsNaturalLanguage: true,
      selectionMode: .single,
      allowedDates: nil,
      presets: HaruDatePreset.standardTaskPresets,
      fixedWeeks: false,
      dismissOnSelect: !includeTime
    )
  }

  var body: some View {
    PropertyTrigger {
      isPresented.toggle()
    } label: {
      HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: date.map {
          HaruDateInputParser.displayLabel(for: $0, includeTime: includeTime, calendar: calendar)
        } ?? placeholder,
        isPlaceholder: date == nil,
        systemImage: "calendar",
        iconColor: date == nil ? HaruColors.textTertiary : accent,
        variant: variant,
        scale: scale,
        isActive: isPresented
      )
    }
    .buttonStyle(.plain)
    .haruTooltip(label, description: date?.formatted(date: .long, time: includeTime ? .shortened : .omitted))
    .haruAnchoredPopover(
      id: popoverID ?? fallbackID,
      isPresented: $isPresented
    ) {
      HaruDatePickerContent(
        selectedDate: date,
        configuration: resolvedConfiguration,
        calendar: calendar,
        parseDate: parseDate,
        dayDecoration: dayDecoration,
        onClear: onClear,
        onDismiss: { isPresented = false },
        onSelect: onSelect
      )
    }
  }
}

// MARK: - HaruDateRangePicker

/// Contiguous date-range picker built on the shared `HaruCalendarView` grid.
struct HaruDateRangePicker: View {
  let label: String
  let range: ClosedRange<Date>?
  var placeholder: String = "Any dates"
  var variant: HaruInputVariant = .inline
  var scale: HaruControlScale = .compact
  var popoverID: String? = nil
  var calendar: Calendar = .current
  var allowedDates: ClosedRange<Date>? = nil
  var onClear: (() -> Void)? = nil
  let onSelect: (ClosedRange<Date>) -> Void

  @SwiftUI.State private var isPresented = false
  @SwiftUI.State private var fallbackID = UUID().uuidString
  @SwiftUI.State private var state: CalendarSelectionState
  @SwiftUI.State private var pendingStart: Date? = nil
  @Environment(\.haruAccent) private var accent

  init(
    label: String,
    range: ClosedRange<Date>?,
    placeholder: String = "Any dates",
    variant: HaruInputVariant = .inline,
    scale: HaruControlScale = .compact,
    popoverID: String? = nil,
    calendar: Calendar = .current,
    allowedDates: ClosedRange<Date>? = nil,
    onClear: (() -> Void)? = nil,
    onSelect: @escaping (ClosedRange<Date>) -> Void
  ) {
    self.label = label
    self.range = range
    self.placeholder = placeholder
    self.variant = variant
    self.scale = scale
    self.popoverID = popoverID
    self.calendar = calendar
    self.allowedDates = allowedDates
    self.onClear = onClear
    self.onSelect = onSelect
    _state = SwiftUI.State(
      initialValue: CalendarSelectionState(
        visibleMonth: range?.lowerBound ?? Date(),
        selectedRange: range,
        calendar: calendar
      )
    )
  }

  private var rangeSummary: String {
    guard let range else { return placeholder }
    let start = HaruDateInputParser.displayLabel(for: range.lowerBound, calendar: calendar)
    let end = HaruDateInputParser.displayLabel(for: range.upperBound, calendar: calendar)
    return start == end ? start : "\(start) – \(end)"
  }

  var body: some View {
    PropertyTrigger {
      state = CalendarSelectionState(
        visibleMonth: range?.lowerBound ?? Date(),
        selectedRange: range,
        calendar: calendar
      )
      pendingStart = nil
      isPresented.toggle()
    } label: {
      HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: rangeSummary,
        isPlaceholder: range == nil,
        systemImage: "calendar",
        iconColor: range == nil ? HaruColors.textTertiary : accent,
        variant: variant,
        scale: scale,
        isActive: isPresented
      )
    }
    .buttonStyle(.plain)
    .haruTooltip(label, description: range == nil ? nil : rangeSummary)
    .haruAnchoredPopover(
      id: popoverID ?? fallbackID,
      isPresented: $isPresented
    ) {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          let activeRange = state.selectedRange
          Text(
            activeRange.map { "Start: \(shortLabel($0.lowerBound))" }
              ?? (pendingStart.map { "Start: \(shortLabel($0))" } ?? "Select start date")
          )
          .font(HaruTypography.supporting)
          .foregroundStyle(HaruColors.textSecondary)

          Spacer()

          if let activeRange {
            Text("End: \(shortLabel(activeRange.upperBound))")
              .font(HaruTypography.supporting)
              .foregroundStyle(HaruColors.textSecondary)
          }
        }

        HaruCalendarView(
          calendar: calendar,
          allowedDates: allowedDates,
          state: $state
        ) { picked in
          let day = calendar.startOfDay(for: picked)
          if let start = pendingStart {
            let finalRange = start <= day ? start...day : day...start
            state.selectedRange = finalRange
            state.selectedDate = nil
            pendingStart = nil
            onSelect(finalRange)
            isPresented = false
          } else {
            pendingStart = day
            state.selectedDate = day
            state.selectedRange = nil
          }
        }

        if let onClear, range != nil {
          Divider().overlay(HaruColors.borderSubtle)
          HaruButton("Clear dates") {
            onClear()
            isPresented = false
          }
          .buttonStyle(.haru(.ghost, scale: .compact))
        }
      }
      .padding(.horizontal, HaruCalendarMetrics.horizontalPadding)
      .padding(.vertical, HaruCalendarMetrics.verticalPadding)
      #if os(macOS)
        .frame(width: HaruCalendarMetrics.popoverWidth)
      #else
        .frame(maxWidth: .infinity)
      #endif
    }
  }

  private func shortLabel(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = calendar.locale ?? .current
    formatter.timeZone = calendar.timeZone
    formatter.setLocalizedDateFormatFromTemplate("MMMd")
    return formatter.string(from: date)
  }
}

// MARK: - HaruDurationField

/// Inline duration selector accepting compact expressions ("90m", "1h 30m", "2h") and quick presets.
/// Stores normalized integer minutes rather than formatted strings.
struct HaruDurationField: View {
  let label: String
  let minutes: Int?
  var placeholder: String = "No estimate"
  var presets: [Int] = [15, 30, 45, 60, 120]
  var variant: HaruInputVariant = .inline
  var scale: HaruControlScale = .compact
  var popoverID: String? = nil
  var onClear: (() -> Void)? = nil
  let onCommit: (Int) -> Void

  @SwiftUI.State private var isPresented = false
  @SwiftUI.State private var draft = ""
  @SwiftUI.State private var error: String? = nil
  @SwiftUI.State private var fallbackID = UUID().uuidString
  @Environment(\.haruAccent) private var accent

  var body: some View {
    PropertyTrigger {
      draft = minutes.map { HaruDurationParser.format(minutes: $0) } ?? ""
      error = nil
      isPresented.toggle()
    } label: {
      HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: minutes.map { HaruDurationParser.format(minutes: $0) } ?? placeholder,
        isPlaceholder: minutes == nil,
        systemImage: "clock",
        iconColor: minutes == nil ? HaruColors.textTertiary : accent,
        variant: variant,
        scale: scale,
        isActive: isPresented
      )
    }
    .buttonStyle(.plain)
    .haruTooltip(label, description: minutes.map { HaruDurationParser.format(minutes: $0) })
    .haruAnchoredPopover(
      id: popoverID ?? fallbackID,
      isPresented: $isPresented
    ) {
      VStack(alignment: .leading, spacing: 10) {
        PopoverField(text: $draft, placeholder: "e.g. 45m, 1h 30m, 2h", label: label, inline: true) {
          commitDraft()
        }
        .haruInputChrome(variant: .subtle, scale: .compact)

        if let error { HaruFieldMessage(validation: .error(error)) }

        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
          ForEach(presets, id: \.self) { preset in
            let selected = minutes == preset
            let title = HaruDurationParser.format(minutes: preset)
            Button {
              onCommit(preset)
              isPresented = false
            } label: {
              Text(title)
                .font(selected ? HaruTypography.compactControlMedium : HaruTypography.compactControl)
                .foregroundStyle(selected ? accent : HaruColors.textPrimary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(
                  selected ? accent.opacity(0.14) : HaruColors.surfaceInput,
                  in: RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
                )
                .overlay(
                  RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
                    .strokeBorder(selected ? accent.opacity(0.45) : HaruColors.borderSubtle, lineWidth: HaruMetrics.borderWidth)
                )
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
          }
        }

        Divider().overlay(HaruColors.borderSubtle)
        HStack {
          if let onClear, minutes != nil {
            Button(String(localized: "Clear")) {
              onClear()
              isPresented = false
            }
            .buttonStyle(.haru(.ghost, scale: .compact))
          }
          Spacer(minLength: 0)
          Button(String(localized: "Apply")) {
            commitDraft()
          }
          .buttonStyle(.haru(.primary, scale: .compact))
          .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
      .padding(12)
      .frame(width: 248)
    }
  }

  private func commitDraft() {
    guard let parsed = HaruDurationParser.parseMinutes(draft) else {
      error = "Use formats like 30m, 1h 30m, or 2h."
      return
    }
    error = nil
    onCommit(parsed)
    isPresented = false
  }
}

struct HaruClockSelectors: View {
  @Binding var draftTime: DateComponents
  var calendar = Calendar.current
  @Environment(\.locale) private var locale

  var body: some View {
    let hour = draftTime.hour ?? 0
    let usesPeriod = locale.hourCycle == .oneToTwelve || locale.hourCycle == .zeroToEleven
    let hours = usesPeriod ? 12 : 24
    return HStack(spacing: 2) {
      HaruSelect(
        label: "Hour", selection: hour % hours,
        options: (0..<hours).map { index in
          let number = index == 0 && usesPeriod ? 12 : index
          return .init(id: index, title: number.formatted(.number.locale(locale)))
        }, popoverWidth: 100, allowNesting: true
      ) { draftTime.hour = hour / hours * hours + $0 }
      Text(":")
      HaruSelect(
        label: "Minute", selection: draftTime.minute ?? 0,
        options: (0..<60).map {
          .init(id: $0, title: $0.formatted(.number.precision(.integerLength(2)).locale(locale)))
        }, popoverWidth: 100, allowNesting: true
      ) { draftTime.minute = $0 }
      if usesPeriod {
        HaruSelect(
          label: "AM or PM", selection: hour / 12,
          options: [.init(id: 0, title: calendar.amSymbol), .init(id: 1, title: calendar.pmSymbol)],
          popoverWidth: 100, allowNesting: true
        ) { draftTime.hour = hour % 12 + $0 * 12 }
      }
    }
    .monospacedDigit()
  }

}
