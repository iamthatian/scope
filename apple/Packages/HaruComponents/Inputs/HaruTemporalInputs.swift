import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

    if let days = matchFirstInt(in: trimmed, pattern: #"^in\s+(\d+)\s+days?$"#) {
      return calendar.date(byAdding: .day, value: days, to: startOfToday)
    }

    if let days = matchFirstInt(in: trimmed, pattern: #"^(\d+)\s*일\s*(후|뒤)$"#) {
      return calendar.date(byAdding: .day, value: days, to: startOfToday)
    }

    if trimmed.hasPrefix("next ") {
      let rest = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
      if let targetWeekday = englishWeekday(rest) {
        return nextWeekdayDate(targetWeekday, after: startOfToday, forceNextWeek: true, calendar: calendar)
      }
    }

    for prefix in ["다음 주 ", "다음주 "] where trimmed.hasPrefix(prefix) {
      let rest = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
      if let targetWeekday = koreanWeekday(rest) {
        return nextWeekdayDate(targetWeekday, after: startOfToday, forceNextWeek: true, calendar: calendar)
      }
    }

    if let iso = parseISODate(trimmed, calendar: calendar) {
      return iso
    }

    if let krDate = parseKoreanMonthDay(trimmed, reference: startOfToday, calendar: calendar) {
      return krDate
    }

    if let enDate = parseEnglishMonthDay(trimmed, reference: startOfToday, calendar: calendar) {
      return enDate
    }

    return nil
  }

  private static func extractTime(from input: String) -> (String, (hour: Int, minute: Int)?) {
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

// MARK: - HaruClockSelectors

#if os(macOS)
  /// Native hour/minute control backed by `NSDatePicker` so the date picker popover and
  /// task editors share locale-aware, keyboard-editable time selection.
  final class HaruClockSelectors: NSView {
    var time: DateComponents {
      didSet {
        if time != oldValue { syncPicker() }
      }
    }
    var calendar: Calendar {
      didSet { syncPicker() }
    }
    var onChange: ((DateComponents) -> Void)?

    private let picker = NSDatePicker()

    init(
      time: DateComponents,
      calendar: Calendar = .current,
      onChange: ((DateComponents) -> Void)? = nil
    ) {
      self.time = time
      self.calendar = calendar
      self.onChange = onChange
      super.init(frame: .zero)
      translatesAutoresizingMaskIntoConstraints = false
      picker.datePickerElements = .hourMinute
      picker.datePickerStyle = .textFieldAndStepper
      picker.calendar = calendar
      picker.target = self
      picker.action = #selector(changed(_:))
      picker.setAccessibilityLabel(String(localized: "Time"))
      addSubview(picker)
      syncPicker()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize {
      let size = picker.intrinsicContentSize
      return NSSize(
        width: max(92, ceil(size.width)),
        height: max(HaruControlScale.compact.minHeight, ceil(size.height))
      )
    }

    override func layout() {
      super.layout()
      picker.frame = bounds
    }

    private func syncPicker() {
      let hour = time.hour ?? 0
      let minute = time.minute ?? 0
      let current = calendar.dateComponents([.hour, .minute], from: picker.dateValue)
      guard current.hour != hour || current.minute != minute else { return }
      let base = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute))
      if let base { picker.dateValue = base }
    }

    @objc private func changed(_ sender: NSDatePicker) {
      let comps = calendar.dateComponents([.hour, .minute], from: sender.dateValue)
      time = comps
      onChange?(comps)
    }
  }
#else
  /// Native hour/minute control backed by `UIDatePicker` so the date picker sheet and
  /// task editors share locale-aware time selection.
  final class HaruClockSelectors: UIView {
    var time: DateComponents {
      didSet {
        if time != oldValue { syncPicker() }
      }
    }
    var calendar: Calendar {
      didSet { syncPicker() }
    }
    var onChange: ((DateComponents) -> Void)?

    private let picker = UIDatePicker()

    init(
      time: DateComponents,
      calendar: Calendar = .current,
      onChange: ((DateComponents) -> Void)? = nil
    ) {
      self.time = time
      self.calendar = calendar
      self.onChange = onChange
      super.init(frame: .zero)
      translatesAutoresizingMaskIntoConstraints = false
      picker.datePickerMode = .time
      picker.preferredDatePickerStyle = .compact
      picker.calendar = calendar
      picker.addTarget(self, action: #selector(changed), for: .valueChanged)
      picker.accessibilityLabel = String(localized: "Time")
      addSubview(picker)
      syncPicker()
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize {
      let size = picker.intrinsicContentSize
      return CGSize(
        width: max(96, ceil(size.width)),
        height: max(HaruControlScale.compact.minHeight, ceil(size.height))
      )
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      picker.frame = bounds
    }

    private func syncPicker() {
      let hour = time.hour ?? 0
      let minute = time.minute ?? 0
      let current = calendar.dateComponents([.hour, .minute], from: picker.date)
      guard current.hour != hour || current.minute != minute else { return }
      let base = calendar.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute))
      if let base { picker.date = base }
    }

    @objc private func changed() {
      let comps = calendar.dateComponents([.hour, .minute], from: picker.date)
      time = comps
      onChange?(comps)
    }
  }
#endif

// MARK: - HaruDatePickerDivider

#if os(macOS)
  private final class DatePickerDivider: NSView {
    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
      refresh()
    }
    required init?(coder: NSCoder) { nil }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refresh()
    }
    private func refresh() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = HaruColors.borderSubtle.cgColor
      }
    }
  }
#else
  private final class DatePickerDivider: UIView {
    override init(frame: CGRect) {
      super.init(frame: frame)
      refresh()
    }
    required init?(coder: NSCoder) { nil }
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) { refresh() }
    }
    private func refresh() {
      backgroundColor = HaruColors.borderSubtle
    }
  }
#endif

// MARK: - HaruDatePickerContent

#if os(macOS)
  /// Native date-picker content combining natural-language input with live parsed preview,
  /// resolved quick-date presets, the shared calendar grid, optional time selectors, and a quiet footer.
  final class HaruDatePickerContent: NSView {
    let configuration: HaruDatePickerConfiguration
    let calendar: Calendar
    let referenceDate: Date
    let parseDate: ((String) -> Date?)?
    let dayDecoration: ((Date) -> CalendarDayDecoration?)?
    let onClear: (() -> Void)?
    let onDismiss: (() -> Void)?
    let onSelect: (Date) -> Void
    var onPreferredSizeChange: ((CGSize) -> Void)?

    private var nlDraft = ""
    private var nlError: String?
    private var draftTime: DateComponents
    private var input: HaruDateInput?
    private var presets: HaruDatePresets?
    private var calendarView: HaruCalendarView!
    private var clock: HaruClockSelectors?
    private var timeHeader: NSStackView?
    private var contentDivider: DatePickerDivider?
    private var timeDivider: DatePickerDivider?
    private var footerDivider: DatePickerDivider?
    private var clearButton: HaruButton?
    private var saveButton: HaruButton?

    private let sectionSpacing: CGFloat = 10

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
      self.configuration = configuration
      self.calendar = calendar
      self.referenceDate = referenceDate
      self.parseDate = parseDate
      self.dayDecoration = dayDecoration
      self.onClear = onClear
      self.onDismiss = onDismiss
      self.onSelect = onSelect
      self.draftTime = calendar.dateComponents([.hour, .minute], from: selectedDate ?? referenceDate)
      super.init(frame: .zero)
      wantsLayer = true
      build(selectedDate: selectedDate)
      refreshBackground()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
      preferredSize(width: bounds.width > 0 ? bounds.width : HaruCalendarMetrics.popoverWidth)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refreshBackground()
    }

    private func refreshBackground() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = HaruColors.surfacePopover.cgColor
      }
    }

    private var currentSelectedDate: Date? {
      calendarView.state.selectedDate ?? calendarView.state.selectedRange?.lowerBound
    }

    private var hasFooter: Bool {
      saveButton != nil || (clearButton != nil && currentSelectedDate != nil)
    }

    private func build(selectedDate: Date?) {
      if configuration.allowsNaturalLanguage {
        let field = HaruDateInput(
          text: "",
          parsedPreview: nil,
          errorMessage: nil,
          calendar: calendar,
          includeTime: configuration.allowsTime,
          autoFocus: true,
          onChange: { [weak self] text in
            guard let self else { return }
            self.nlDraft = text
            self.nlError = nil
            self.refreshPreview()
          },
          onCommit: { [weak self] in self?.commitNaturalLanguage() },
          onCommitDate: { [weak self] _ in self?.commitNaturalLanguage() }
        )
        addSubview(field)
        input = field
      }

      if !configuration.presets.isEmpty {
        let rows = HaruDatePresets(
          presets: configuration.presets,
          selectedDate: selectedDate,
          referenceDate: referenceDate,
          calendar: calendar,
          allowedDates: configuration.allowedDates
        ) { [weak self] target in self?.handleDayPick(target) }
        addSubview(rows)
        presets = rows
      }

      if configuration.allowsNaturalLanguage || !configuration.presets.isEmpty {
        let divider = DatePickerDivider(frame: .zero)
        addSubview(divider)
        contentDivider = divider
      }

      let view = HaruCalendarView(
        calendar: calendar,
        referenceDate: referenceDate,
        allowedDates: configuration.allowedDates,
        fixedWeeks: configuration.fixedWeeks,
        dayDecoration: dayDecoration,
        state: CalendarSelectionState(
          visibleMonth: selectedDate ?? referenceDate,
          selectedDate: selectedDate,
          calendar: calendar
        ),
        changed: { [weak self] state in self?.calendarStateChanged(state) },
        onSelectDate: { [weak self] day in self?.handleDayPick(day) }
      )
      addSubview(view)
      calendarView = view

      if configuration.allowsTime {
        let divider = DatePickerDivider(frame: .zero)
        addSubview(divider)
        timeDivider = divider

        let header = NSStackView()
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 5
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "clock", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: HaruMetrics.smallIconSize, weight: .medium)
        icon.contentTintColor = HaruColors.textSecondary
        icon.setAccessibilityElement(false)
        let label = NSTextField(labelWithString: String(localized: "Time"))
        label.font = HaruTypography.compactControl
        label.textColor = HaruColors.textSecondary
        header.addArrangedSubview(icon)
        header.addArrangedSubview(label)
        addSubview(header)
        timeHeader = header

        let selector = HaruClockSelectors(time: draftTime, calendar: calendar) { [weak self] comps in
          self?.draftTime = comps
        }
        addSubview(selector)
        clock = selector
      }

      if configuration.allowsClearing, onClear != nil {
        let clear = HaruButton(String(localized: "Clear date"), variant: .ghost, scale: .compact) { [weak self] in
          guard let self else { return }
          self.onClear?()
          self.onDismiss?()
        }
        addSubview(clear)
        clearButton = clear
      }

      if configuration.allowsTime || (configuration.allowsClearing && onClear != nil) {
        let divider = DatePickerDivider(frame: .zero)
        addSubview(divider)
        footerDivider = divider
      }

      if configuration.allowsTime {
        let save = HaruButton(String(localized: "Save"), variant: .primary, scale: .compact) { [weak self] in
          self?.commitTime()
        }
        addSubview(save)
        saveButton = save
      }
      syncClearButton()
    }

    func preferredSize(width: CGFloat) -> CGSize {
      let width = max(1, width)
      let innerWidth = max(1, width - 2 * HaruCalendarMetrics.horizontalPadding)
      var heights = [CGFloat]()
      if let input { heights.append(input.height(forWidth: innerWidth)) }
      if let presets { heights.append(presets.intrinsicContentSize.height) }
      if contentDivider != nil { heights.append(1) }
      heights.append(calendarView.intrinsicContentSize.height)
      if configuration.allowsTime {
        heights.append(1)
        heights.append(max(clock?.intrinsicContentSize.height ?? HaruControlScale.compact.minHeight,
          ceil(timeHeader?.fittingSize.height ?? 16)))
      }
      if hasFooter {
        heights.append(1)
        heights.append(max(HaruControlScale.compact.minHeight, 28))
      }
      let total = heights.reduce(0, +)
        + CGFloat(max(0, heights.count - 1)) * sectionSpacing
        + 2 * HaruCalendarMetrics.verticalPadding
      return CGSize(width: width, height: ceil(total))
    }

    override func layout() {
      super.layout()
      layoutContent()
    }

    private func layoutContent() {
      let width = bounds.width
      guard width > 0 else { return }
      let hPad = HaruCalendarMetrics.horizontalPadding
      let innerWidth = max(1, width - 2 * hPad)
      var y = HaruCalendarMetrics.verticalPadding
      var first = true

      func nextRect(height: CGFloat) -> CGRect {
        if !first { y += sectionSpacing }
        first = false
        let rect = CGRect(x: hPad, y: y, width: innerWidth, height: height)
        y += height
        return rect
      }

      if let input {
        input.frame = nextRect(height: input.height(forWidth: innerWidth))
      }
      if let presets {
        let height = presets.intrinsicContentSize.height
        presets.frame = nextRect(height: height)
        presets.isHidden = height <= 0
      }
      if let contentDivider {
        contentDivider.frame = nextRect(height: 1)
      }

      calendarView.frame = nextRect(height: calendarView.intrinsicContentSize.height)

      if configuration.allowsTime {
        timeDivider?.frame = nextRect(height: 1)
        let rowHeight = max(clock?.intrinsicContentSize.height ?? HaruControlScale.compact.minHeight,
          ceil(timeHeader?.fittingSize.height ?? 16))
        let rect = nextRect(height: rowHeight)
        if let timeHeader {
          let size = timeHeader.fittingSize
          timeHeader.frame = CGRect(x: rect.minX, y: rect.midY - ceil(size.height) / 2,
            width: min(ceil(size.width), rect.width), height: ceil(size.height))
        }
        if let clock {
          let size = clock.intrinsicContentSize
          let clockWidth = min(ceil(size.width), max(0, rect.width - 60))
          clock.frame = CGRect(x: rect.maxX - clockWidth, y: rect.midY - size.height / 2,
            width: clockWidth, height: size.height)
        }
      }

      if hasFooter {
        footerDivider?.isHidden = false
        footerDivider?.frame = nextRect(height: 1)
        let buttonHeight = max(HaruControlScale.compact.minHeight, 28)
        let rect = nextRect(height: buttonHeight)
        if let clearButton, !clearButton.isHidden {
          let size = clearButton.intrinsicContentSize
          clearButton.frame = CGRect(x: rect.minX, y: rect.midY - size.height / 2,
            width: min(ceil(size.width), rect.width), height: size.height)
        }
        if let saveButton {
          let size = saveButton.intrinsicContentSize
          let width = min(ceil(size.width), rect.width)
          saveButton.frame = CGRect(x: rect.maxX - width, y: rect.midY - size.height / 2,
            width: width, height: size.height)
        }
      } else {
        footerDivider?.isHidden = true
        saveButton?.isHidden = true
        clearButton?.isHidden = true
      }
    }

    private func contentSizeChanged() {
      needsLayout = true
      let width = bounds.width > 0 ? bounds.width : HaruCalendarMetrics.popoverWidth
      onPreferredSizeChange?(preferredSize(width: width))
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

    private func isAllowed(_ date: Date) -> Bool {
      guard let allowedDates = configuration.allowedDates else { return true }
      let day = calendar.startOfDay(for: date)
      let lower = calendar.startOfDay(for: allowedDates.lowerBound)
      let upper = calendar.startOfDay(for: allowedDates.upperBound)
      return day >= lower && day <= upper
    }

    private func refreshPreview() {
      guard let input else { return }
      let preview = parsedPreview
      if let preview, !isAllowed(preview.date) {
        input.parsedPreview = nil
        input.errorMessage = nlError ?? String(localized: "Date must be within the allowed range.")
      } else {
        input.parsedPreview = preview
        input.errorMessage = nlError
      }
      contentSizeChanged()
    }

    private func handleDayPick(_ day: Date) {
      let normalizedDay = calendar.startOfDay(for: day)
      guard isAllowed(normalizedDay) else { return }
      if presets?.selectedDate != normalizedDay { presets?.selectedDate = normalizedDay }
      if calendarView.state.selectedDate != normalizedDay {
        var next = calendarView.state
        next.selectedDate = normalizedDay
        calendarView.state = next
      }
      if configuration.allowsTime {
        let combined = mergeDate(normalizedDay, withTimeFrom: draftTime)
        onSelect(combined)
      } else {
        onSelect(normalizedDay)
      }
      if configuration.dismissOnSelect { onDismiss?() }
    }

    private func calendarStateChanged(_ state: CalendarSelectionState) {
      if presets?.selectedDate != state.selectedDate {
        presets?.selectedDate = state.selectedDate
      }
      syncClearButton()
      contentSizeChanged()
    }

    private func syncClearButton() {
      guard let clearButton else { return }
      clearButton.isHidden = !(configuration.allowsClearing && onClear != nil && currentSelectedDate != nil)
      contentSizeChanged()
    }

    private func commitNaturalLanguage() {
      guard let parsed = parsedPreview else {
        nlError = String(localized: "Could not interpret date.")
        refreshPreview()
        return
      }
      guard isAllowed(parsed.date) else {
        nlError = String(localized: "Date must be within the allowed range.")
        refreshPreview()
        return
      }
      nlError = nil
      refreshPreview()
      commitParsed(parsed)
    }

    private func commitParsed(_ parsed: HaruParsedDate) {
      let normalizedDay = calendar.startOfDay(for: parsed.date)
      selectDateInCalendar(normalizedDay)
      if configuration.allowsTime {
        if parsed.hasTime {
          draftTime = calendar.dateComponents([.hour, .minute], from: parsed.date)
          clock?.time = draftTime
          onSelect(parsed.date)
        } else {
          let combined = mergeDate(normalizedDay, withTimeFrom: draftTime)
          onSelect(combined)
        }
      } else {
        onSelect(normalizedDay)
      }
      if configuration.dismissOnSelect { onDismiss?() }
    }

    private func selectDateInCalendar(_ normalizedDay: Date) {
      if presets?.selectedDate != normalizedDay { presets?.selectedDate = normalizedDay }
      var next = calendarView.state
      next.selectedDate = normalizedDay
      next.visibleMonth = CalendarMonth(calendar: calendar, date: normalizedDay).date
      if calendarView.state != next { calendarView.state = next }
    }

    private func commitTime() {
      let selected = calendarView.state.selectedDate ?? referenceDate
      let day = calendar.startOfDay(for: selected)
      guard isAllowed(day) else {
        nlError = String(localized: "Date must be within the allowed range.")
        refreshPreview()
        return
      }
      let combined = mergeDate(day, withTimeFrom: draftTime)
      onSelect(combined)
      onDismiss?()
    }

    private func mergeDate(_ day: Date, withTimeFrom timeComps: DateComponents) -> Date {
      var dayComps = calendar.dateComponents([.year, .month, .day], from: day)
      dayComps.hour = timeComps.hour
      dayComps.minute = timeComps.minute
      dayComps.second = 0
      return calendar.date(from: dayComps) ?? day
    }
  }
#else
  /// Native date-picker content combining natural-language input with live parsed preview,
  /// resolved quick-date presets, the shared calendar grid, optional time selectors, and a quiet footer.
  final class HaruDatePickerContent: UIView {
    let configuration: HaruDatePickerConfiguration
    let calendar: Calendar
    let referenceDate: Date
    let parseDate: ((String) -> Date?)?
    let dayDecoration: ((Date) -> CalendarDayDecoration?)?
    let onClear: (() -> Void)?
    let onDismiss: (() -> Void)?
    let onSelect: (Date) -> Void
    var onPreferredSizeChange: ((CGSize) -> Void)?

    private var nlDraft = ""
    private var nlError: String?
    private var draftTime: DateComponents
    private var input: HaruDateInput?
    private var presets: HaruDatePresets?
    private var calendarView: HaruCalendarView!
    private var clock: HaruClockSelectors?
    private var timeHeader: UIStackView?
    private var contentDivider: DatePickerDivider?
    private var timeDivider: DatePickerDivider?
    private var footerDivider: DatePickerDivider?
    private var clearButton: HaruButton?
    private var saveButton: HaruButton?

    private let sectionSpacing: CGFloat = 10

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
      self.configuration = configuration
      self.calendar = calendar
      self.referenceDate = referenceDate
      self.parseDate = parseDate
      self.dayDecoration = dayDecoration
      self.onClear = onClear
      self.onDismiss = onDismiss
      self.onSelect = onSelect
      self.draftTime = calendar.dateComponents([.hour, .minute], from: selectedDate ?? referenceDate)
      super.init(frame: .zero)
      backgroundColor = HaruColors.surfacePopover
      build(selectedDate: selectedDate)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize {
      preferredSize(width: bounds.width > 0 ? bounds.width : HaruCalendarMetrics.popoverWidth)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
        backgroundColor = HaruColors.surfacePopover
      }
    }

    private var currentSelectedDate: Date? {
      calendarView.state.selectedDate ?? calendarView.state.selectedRange?.lowerBound
    }

    private var hasFooter: Bool {
      saveButton != nil || (clearButton != nil && currentSelectedDate != nil)
    }

    private func build(selectedDate: Date?) {
      if configuration.allowsNaturalLanguage {
        let field = HaruDateInput(
          text: "",
          parsedPreview: nil,
          errorMessage: nil,
          calendar: calendar,
          includeTime: configuration.allowsTime,
          autoFocus: false,
          onChange: { [weak self] text in
            guard let self else { return }
            self.nlDraft = text
            self.nlError = nil
            self.refreshPreview()
          },
          onCommit: { [weak self] in self?.commitNaturalLanguage() },
          onCommitDate: { [weak self] _ in self?.commitNaturalLanguage() }
        )
        addSubview(field)
        input = field
      }

      if !configuration.presets.isEmpty {
        let rows = HaruDatePresets(
          presets: configuration.presets,
          selectedDate: selectedDate,
          referenceDate: referenceDate,
          calendar: calendar,
          allowedDates: configuration.allowedDates
        ) { [weak self] target in self?.handleDayPick(target) }
        addSubview(rows)
        presets = rows
      }

      if configuration.allowsNaturalLanguage || !configuration.presets.isEmpty {
        let divider = DatePickerDivider(frame: .zero)
        addSubview(divider)
        contentDivider = divider
      }

      let view = HaruCalendarView(
        calendar: calendar,
        referenceDate: referenceDate,
        allowedDates: configuration.allowedDates,
        fixedWeeks: configuration.fixedWeeks,
        dayDecoration: dayDecoration,
        state: CalendarSelectionState(
          visibleMonth: selectedDate ?? referenceDate,
          selectedDate: selectedDate,
          calendar: calendar
        ),
        changed: { [weak self] state in self?.calendarStateChanged(state) },
        onSelectDate: { [weak self] day in self?.handleDayPick(day) }
      )
      addSubview(view)
      calendarView = view

      if configuration.allowsTime {
        let divider = DatePickerDivider(frame: .zero)
        addSubview(divider)
        timeDivider = divider

        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 5
        let icon = UIImageView(image: UIImage(systemName: "clock"))
        icon.tintColor = HaruColors.textSecondary
        icon.contentMode = .scaleAspectFit
        icon.isAccessibilityElement = false
        let label = UILabel()
        label.text = String(localized: "Time")
        label.font = HaruTypography.compactControl
        label.textColor = HaruColors.textSecondary
        header.addArrangedSubview(icon)
        header.addArrangedSubview(label)
        addSubview(header)
        timeHeader = header

        let selector = HaruClockSelectors(time: draftTime, calendar: calendar) { [weak self] comps in
          self?.draftTime = comps
        }
        addSubview(selector)
        clock = selector
      }

      if configuration.allowsClearing, onClear != nil {
        let clear = HaruButton(String(localized: "Clear date"), variant: .ghost, scale: .compact) { [weak self] in
          guard let self else { return }
          self.onClear?()
          self.onDismiss?()
        }
        addSubview(clear)
        clearButton = clear
      }

      if configuration.allowsTime || (configuration.allowsClearing && onClear != nil) {
        let divider = DatePickerDivider(frame: .zero)
        addSubview(divider)
        footerDivider = divider
      }

      if configuration.allowsTime {
        let save = HaruButton(String(localized: "Save"), variant: .primary, scale: .compact) { [weak self] in
          self?.commitTime()
        }
        addSubview(save)
        saveButton = save
      }
      syncClearButton()
    }

    func preferredSize(width: CGFloat) -> CGSize {
      let width = max(1, width)
      let innerWidth = max(1, width - 2 * HaruCalendarMetrics.horizontalPadding)
      var heights = [CGFloat]()
      if let input { heights.append(input.height(forWidth: innerWidth)) }
      if let presets { heights.append(presets.intrinsicContentSize.height) }
      if contentDivider != nil { heights.append(1) }
      heights.append(calendarView.intrinsicContentSize.height)
      if configuration.allowsTime {
        heights.append(1)
        heights.append(max(clock?.intrinsicContentSize.height ?? HaruControlScale.compact.minHeight,
          ceil(timeHeader?.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height ?? 16)))
      }
      if hasFooter {
        heights.append(1)
        heights.append(max(HaruControlScale.compact.minHeight, 28))
      }
      let total = heights.reduce(0, +)
        + CGFloat(max(0, heights.count - 1)) * sectionSpacing
        + 2 * HaruCalendarMetrics.verticalPadding
      return CGSize(width: width, height: ceil(total))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      layoutContent()
    }

    private func layoutContent() {
      let width = bounds.width
      guard width > 0 else { return }
      let hPad = HaruCalendarMetrics.horizontalPadding
      let innerWidth = max(1, width - 2 * hPad)
      var y = HaruCalendarMetrics.verticalPadding
      var first = true

      func nextRect(height: CGFloat) -> CGRect {
        if !first { y += sectionSpacing }
        first = false
        let rect = CGRect(x: hPad, y: y, width: innerWidth, height: height)
        y += height
        return rect
      }

      if let input {
        input.frame = nextRect(height: input.height(forWidth: innerWidth))
      }
      if let presets {
        let height = presets.intrinsicContentSize.height
        presets.frame = nextRect(height: height)
        presets.isHidden = height <= 0
      }
      if let contentDivider {
        contentDivider.frame = nextRect(height: 1)
      }
      calendarView.frame = nextRect(height: calendarView.intrinsicContentSize.height)

      if configuration.allowsTime {
        timeDivider?.frame = nextRect(height: 1)
        let rowHeight = max(clock?.intrinsicContentSize.height ?? HaruControlScale.compact.minHeight,
          ceil(timeHeader?.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize).height ?? 16))
        let rect = nextRect(height: rowHeight)
        if let timeHeader {
          let size = timeHeader.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
          timeHeader.frame = CGRect(x: rect.minX, y: rect.midY - ceil(size.height) / 2,
            width: min(ceil(size.width), rect.width), height: ceil(size.height))
        }
        if let clock {
          let size = clock.intrinsicContentSize
          let clockWidth = min(ceil(size.width), max(0, rect.width - 60))
          clock.frame = CGRect(x: rect.maxX - clockWidth, y: rect.midY - size.height / 2,
            width: clockWidth, height: size.height)
        }
      }

      if hasFooter {
        footerDivider?.isHidden = false
        footerDivider?.frame = nextRect(height: 1)
        let buttonHeight = max(HaruControlScale.compact.minHeight, 28)
        let rect = nextRect(height: buttonHeight)
        if let clearButton, !clearButton.isHidden {
          let size = clearButton.intrinsicContentSize
          clearButton.frame = CGRect(x: rect.minX, y: rect.midY - size.height / 2,
            width: min(ceil(size.width), rect.width), height: size.height)
        }
        if let saveButton {
          let size = saveButton.intrinsicContentSize
          let width = min(ceil(size.width), rect.width)
          saveButton.frame = CGRect(x: rect.maxX - width, y: rect.midY - size.height / 2,
            width: width, height: size.height)
        }
      } else {
        footerDivider?.isHidden = true
        saveButton?.isHidden = true
        clearButton?.isHidden = true
      }
    }

    private func contentSizeChanged() {
      setNeedsLayout()
      let width = bounds.width > 0 ? bounds.width : HaruCalendarMetrics.popoverWidth
      onPreferredSizeChange?(preferredSize(width: width))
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

    private func isAllowed(_ date: Date) -> Bool {
      guard let allowedDates = configuration.allowedDates else { return true }
      let day = calendar.startOfDay(for: date)
      let lower = calendar.startOfDay(for: allowedDates.lowerBound)
      let upper = calendar.startOfDay(for: allowedDates.upperBound)
      return day >= lower && day <= upper
    }

    private func refreshPreview() {
      guard let input else { return }
      let preview = parsedPreview
      if let preview, !isAllowed(preview.date) {
        input.parsedPreview = nil
        input.errorMessage = nlError ?? String(localized: "Date must be within the allowed range.")
      } else {
        input.parsedPreview = preview
        input.errorMessage = nlError
      }
      contentSizeChanged()
    }

    private func handleDayPick(_ day: Date) {
      let normalizedDay = calendar.startOfDay(for: day)
      guard isAllowed(normalizedDay) else { return }
      if presets?.selectedDate != normalizedDay { presets?.selectedDate = normalizedDay }
      if calendarView.state.selectedDate != normalizedDay {
        var next = calendarView.state
        next.selectedDate = normalizedDay
        calendarView.state = next
      }
      if configuration.allowsTime {
        let combined = mergeDate(normalizedDay, withTimeFrom: draftTime)
        onSelect(combined)
      } else {
        onSelect(normalizedDay)
      }
      if configuration.dismissOnSelect { onDismiss?() }
    }

    private func calendarStateChanged(_ state: CalendarSelectionState) {
      if presets?.selectedDate != state.selectedDate {
        presets?.selectedDate = state.selectedDate
      }
      syncClearButton()
      contentSizeChanged()
    }

    private func syncClearButton() {
      guard let clearButton else { return }
      clearButton.isHidden = !(configuration.allowsClearing && onClear != nil && currentSelectedDate != nil)
      contentSizeChanged()
    }

    private func commitNaturalLanguage() {
      guard let parsed = parsedPreview else {
        nlError = String(localized: "Could not interpret date.")
        refreshPreview()
        return
      }
      guard isAllowed(parsed.date) else {
        nlError = String(localized: "Date must be within the allowed range.")
        refreshPreview()
        return
      }
      nlError = nil
      refreshPreview()
      commitParsed(parsed)
    }

    private func commitParsed(_ parsed: HaruParsedDate) {
      let normalizedDay = calendar.startOfDay(for: parsed.date)
      selectDateInCalendar(normalizedDay)
      if configuration.allowsTime {
        if parsed.hasTime {
          draftTime = calendar.dateComponents([.hour, .minute], from: parsed.date)
          clock?.time = draftTime
          onSelect(parsed.date)
        } else {
          let combined = mergeDate(normalizedDay, withTimeFrom: draftTime)
          onSelect(combined)
        }
      } else {
        onSelect(normalizedDay)
      }
      if configuration.dismissOnSelect { onDismiss?() }
    }

    private func selectDateInCalendar(_ normalizedDay: Date) {
      if presets?.selectedDate != normalizedDay { presets?.selectedDate = normalizedDay }
      var next = calendarView.state
      next.selectedDate = normalizedDay
      next.visibleMonth = CalendarMonth(calendar: calendar, date: normalizedDay).date
      if calendarView.state != next { calendarView.state = next }
    }

    private func commitTime() {
      let selected = calendarView.state.selectedDate ?? referenceDate
      let day = calendar.startOfDay(for: selected)
      guard isAllowed(day) else {
        nlError = String(localized: "Date must be within the allowed range.")
        refreshPreview()
        return
      }
      let combined = mergeDate(day, withTimeFrom: draftTime)
      onSelect(combined)
      onDismiss?()
    }

    private func mergeDate(_ day: Date, withTimeFrom timeComps: DateComponents) -> Date {
      var dayComps = calendar.dateComponents([.year, .month, .day], from: day)
      dayComps.hour = timeComps.hour
      dayComps.minute = timeComps.minute
      dayComps.second = 0
      return calendar.date(from: dayComps) ?? day
    }
  }
#endif

// MARK: - HaruDatePicker

#if os(macOS)
  /// Native AppKit inline date trigger opening Haru's contextual calendar popover.
  final class HaruDatePicker: NSView {
    var date: Date? { didSet { refreshTrigger() } }
    var onSelect: (Date) -> Void
    var onClear: (() -> Void)?

    private let label: String
    private let placeholder: String
    private let includeTime: Bool
    private let calendar: Calendar
    private let accent: NSColor
    private let trigger: HaruSelectionTrigger
    private var popover: NSPopover?

    var configuration: HaruDatePickerConfiguration?
    var referenceDate: Date
    var parseDate: ((String) -> Date?)?
    var dayDecoration: ((Date) -> CalendarDayDecoration?)?

    init(
      label: String,
      date: Date?,
      placeholder: String = String(localized: "No date"),
      includeTime: Bool = false,
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      popoverID: String? = nil,
      configuration: HaruDatePickerConfiguration? = nil,
      calendar: Calendar = .current,
      referenceDate: Date = Date(),
      parseDate: ((String) -> Date?)? = nil,
      dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil,
      accent: NSColor = HaruColors.accent,
      onClear: (() -> Void)? = nil,
      onSelect: @escaping (Date) -> Void
    ) {
      self.label = label
      self.date = date
      self.placeholder = placeholder
      self.includeTime = includeTime
      self.calendar = calendar
      self.accent = accent
      self.configuration = configuration
      self.referenceDate = referenceDate
      self.parseDate = parseDate
      self.dayDecoration = dayDecoration
      self.onClear = onClear
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        systemImage: "calendar",
        variant: variant,
        scale: scale
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.togglePopover() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshTrigger() {
      trigger.valueTitle = date.map {
        HaruDateInputParser.displayLabel(for: $0, includeTime: includeTime, calendar: calendar)
      } ?? placeholder
      trigger.isPlaceholder = date == nil
      trigger.iconColor = date == nil ? HaruColors.textTertiary : accent
      trigger.isActive = popover?.isShown ?? false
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

    private func closePopover() {
      if let popover, popover.isShown { popover.close() }
      popover = nil
      refreshTrigger()
    }

    private func togglePopover() {
      if let popover, popover.isShown {
        closePopover()
        return
      }
      let content = HaruDatePickerContent(
        selectedDate: date,
        configuration: resolvedConfiguration,
        calendar: calendar,
        referenceDate: referenceDate,
        parseDate: parseDate,
        dayDecoration: dayDecoration,
        onClear: { [weak self] in
          self?.date = nil
          self?.onClear?()
        },
        onDismiss: { [weak self] in self?.closePopover() },
        onSelect: { [weak self] picked in
          self?.date = picked
          self?.onSelect(picked)
        }
      )
      let width = HaruCalendarMetrics.popoverWidth
      let size = content.preferredSize(width: width)
      content.frame = CGRect(origin: .zero, size: size)
      let vc = NSViewController()
      vc.view = content
      vc.preferredContentSize = size

      let pop = NSPopover()
      pop.behavior = .transient
      pop.contentViewController = vc
      pop.contentSize = size
      content.onPreferredSizeChange = { [weak vc, weak pop] newSize in
        vc?.preferredContentSize = newSize
        pop?.contentSize = newSize
      }
      pop.show(relativeTo: trigger.bounds, of: trigger, preferredEdge: .maxY)
      popover = pop
      refreshTrigger()
    }
  }
#else
  /// Native UIKit inline date trigger presenting a calendar sheet.
  final class HaruDatePicker: UIView {
    var date: Date? { didSet { refreshTrigger() } }
    var onSelect: (Date) -> Void
    var onClear: (() -> Void)?

    private let label: String
    private let placeholder: String
    private let includeTime: Bool
    private let calendar: Calendar
    private let accent: UIColor
    private let trigger: HaruSelectionTrigger
    private weak var presentedSheet: UIViewController?

    var configuration: HaruDatePickerConfiguration?
    var referenceDate: Date
    var parseDate: ((String) -> Date?)?
    var dayDecoration: ((Date) -> CalendarDayDecoration?)?

    init(
      label: String,
      date: Date?,
      placeholder: String = String(localized: "No date"),
      includeTime: Bool = false,
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      popoverID: String? = nil,
      configuration: HaruDatePickerConfiguration? = nil,
      calendar: Calendar = .current,
      referenceDate: Date = Date(),
      parseDate: ((String) -> Date?)? = nil,
      dayDecoration: ((Date) -> CalendarDayDecoration?)? = nil,
      accent: UIColor = HaruColors.accent,
      onClear: (() -> Void)? = nil,
      onSelect: @escaping (Date) -> Void
    ) {
      self.label = label
      self.date = date
      self.placeholder = placeholder
      self.includeTime = includeTime
      self.calendar = calendar
      self.accent = accent
      self.configuration = configuration
      self.referenceDate = referenceDate
      self.parseDate = parseDate
      self.dayDecoration = dayDecoration
      self.onClear = onClear
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        systemImage: "calendar",
        variant: variant,
        scale: scale
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.presentSheet() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshTrigger() {
      trigger.valueTitle = date.map {
        HaruDateInputParser.displayLabel(for: $0, includeTime: includeTime, calendar: calendar)
      } ?? placeholder
      trigger.isPlaceholder = date == nil
      trigger.iconColor = date == nil ? HaruColors.textTertiary : accent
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

    private func presentSheet() {
      guard let presenter = nearestViewController(), presentedSheet == nil else { return }
      let content = HaruDatePickerContent(
        selectedDate: date,
        configuration: resolvedConfiguration,
        calendar: calendar,
        referenceDate: referenceDate,
        parseDate: parseDate,
        dayDecoration: dayDecoration,
        onClear: { [weak self] in
          self?.date = nil
          self?.onClear?()
        },
        onDismiss: { [weak self] in
          let presented = self?.presentedSheet
          self?.presentedSheet = nil
          presented?.dismiss(animated: true)
        },
        onSelect: { [weak self] picked in
          self?.date = picked
          self?.onSelect(picked)
        }
      )
      let sheet = UIViewController()
      sheet.view = content
      sheet.view.backgroundColor = HaruColors.surfacePopover
      sheet.modalPresentationStyle = .pageSheet
      if let detent = sheet.sheetPresentationController {
        detent.detents = [.medium(), .large()]
        detent.prefersGrabberVisible = true
      }
      presentedSheet = sheet
      presenter.present(sheet, animated: true)
    }

    private func nearestViewController() -> UIViewController? {
      var responder: UIResponder? = next
      while let current = responder {
        if let vc = current as? UIViewController { return vc }
        responder = current.next
      }
      return nil
    }
  }
#endif

// MARK: - HaruDateRangePicker

#if os(macOS)
  /// Native contiguous date-range picker built on the shared calendar grid.
  final class HaruDateRangePicker: NSView {
    var range: ClosedRange<Date>? { didSet { refreshTrigger(); refreshContentSelection() } }
    var onSelect: (ClosedRange<Date>) -> Void
    var onClear: (() -> Void)?

    private let label: String
    private let placeholder: String
    private let calendar: Calendar
    private let allowedDates: ClosedRange<Date>?
    private let accent: NSColor
    private let trigger: HaruSelectionTrigger
    private var popover: NSPopover?
    private weak var content: HaruDateRangeContent?

    init(
      label: String,
      range: ClosedRange<Date>?,
      placeholder: String = String(localized: "Any dates"),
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
      self.calendar = calendar
      self.allowedDates = allowedDates
      self.accent = HaruColors.accent
      self.onClear = onClear
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        systemImage: "calendar",
        variant: variant,
        scale: scale
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.togglePopover() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var rangeSummary: String {
      guard let range else { return placeholder }
      let start = HaruDateInputParser.displayLabel(for: range.lowerBound, calendar: calendar)
      let end = HaruDateInputParser.displayLabel(for: range.upperBound, calendar: calendar)
      return start == end ? start : "\(start) – \(end)"
    }

    private func refreshTrigger() {
      trigger.valueTitle = rangeSummary
      trigger.isPlaceholder = range == nil
      trigger.iconColor = range == nil ? HaruColors.textTertiary : accent
      trigger.isActive = popover?.isShown ?? false
    }

    private func refreshContentSelection() {
      content?.update(range: range)
    }

    private func closePopover() {
      if let popover, popover.isShown { popover.close() }
      popover = nil
      refreshTrigger()
    }

    private func togglePopover() {
      if let popover, popover.isShown {
        closePopover()
        return
      }
      let content = HaruDateRangeContent(
        range: range,
        calendar: calendar,
        referenceDate: Date(),
        allowedDates: allowedDates,
        onClear: { [weak self] in
          self?.range = nil
          self?.onClear?()
        },
        onDismiss: { [weak self] in self?.closePopover() },
        onSelect: { [weak self] range in
          self?.range = range
          self?.onSelect(range)
        }
      )
      self.content = content
      let width = HaruCalendarMetrics.popoverWidth
      let size = content.preferredSize(width: width)
      content.frame = CGRect(origin: .zero, size: size)
      let vc = NSViewController()
      vc.view = content
      vc.preferredContentSize = size
      let pop = NSPopover()
      pop.behavior = .transient
      pop.contentViewController = vc
      pop.contentSize = size
      content.onPreferredSizeChange = { [weak vc, weak pop] newSize in
        vc?.preferredContentSize = newSize
        pop?.contentSize = newSize
      }
      pop.show(relativeTo: trigger.bounds, of: trigger, preferredEdge: .maxY)
      popover = pop
      refreshTrigger()
    }
  }

  final class HaruDateRangeContent: NSView {
    let calendar: Calendar
    let referenceDate: Date
    let allowedDates: ClosedRange<Date>?
    let onClear: (() -> Void)?
    let onDismiss: (() -> Void)?
    let onSelect: (ClosedRange<Date>) -> Void
    var onPreferredSizeChange: ((CGSize) -> Void)?

    private let startLabel = NSTextField(labelWithString: "")
    private let endLabel = NSTextField(labelWithString: "")
    private var calendarView: HaruCalendarView!
    private var divider: DatePickerDivider?
    private var clearButton: HaruButton?
    private var pendingStart: Date?

    init(
      range: ClosedRange<Date>?,
      calendar: Calendar = .current,
      referenceDate: Date = Date(),
      allowedDates: ClosedRange<Date>? = nil,
      onClear: (() -> Void)? = nil,
      onDismiss: (() -> Void)? = nil,
      onSelect: @escaping (ClosedRange<Date>) -> Void
    ) {
      self.calendar = calendar
      self.referenceDate = referenceDate
      self.allowedDates = allowedDates
      self.onClear = onClear
      self.onDismiss = onDismiss
      self.onSelect = onSelect
      super.init(frame: .zero)
      wantsLayer = true
      refreshBackground()

      for label in [startLabel, endLabel] {
        label.font = HaruTypography.supporting
        label.textColor = HaruColors.textSecondary
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
      }
      endLabel.alignment = .right

      var state = CalendarSelectionState(
        visibleMonth: range?.lowerBound ?? referenceDate,
        selectedRange: range,
        calendar: calendar
      )
      state.selectedRange = range
      let view = HaruCalendarView(
        calendar: calendar,
        referenceDate: referenceDate,
        allowedDates: allowedDates,
        state: state,
        changed: { [weak self] _ in
          self?.updateHeader()
          self?.notifySize()
        },
        onSelectDate: { [weak self] day in self?.pick(day) }
      )
      addSubview(view)
      calendarView = view

      if onClear != nil {
        let divider = DatePickerDivider(frame: .zero)
        addSubview(divider)
        self.divider = divider
        let clear = HaruButton(String(localized: "Clear dates"), variant: .ghost, scale: .compact) { [weak self] in
          self?.onClear?()
          self?.onDismiss?()
        }
        addSubview(clear)
        clearButton = clear
      }
      updateHeader()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refreshBackground()
    }

    private func refreshBackground() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = HaruColors.surfacePopover.cgColor
      }
    }

    override var intrinsicContentSize: NSSize {
      preferredSize(width: bounds.width > 0 ? bounds.width : HaruCalendarMetrics.popoverWidth)
    }

    func update(range: ClosedRange<Date>?) {
      var next = calendarView.state
      next.selectedRange = range
      next.selectedDate = nil
      pendingStart = nil
      if calendarView.state != next { calendarView.state = next }
      updateHeader()
      notifySize()
    }

    private var activeRange: ClosedRange<Date>? { calendarView.state.selectedRange }

    private func updateHeader() {
      if let activeRange {
        startLabel.stringValue = String(localized: "Start: \(shortLabel(activeRange.lowerBound))")
        endLabel.stringValue = String(localized: "End: \(shortLabel(activeRange.upperBound))")
      } else if let pendingStart {
        startLabel.stringValue = String(localized: "Start: \(shortLabel(pendingStart))")
        endLabel.stringValue = ""
      } else {
        startLabel.stringValue = String(localized: "Select start date")
        endLabel.stringValue = ""
      }
      clearButton?.isHidden = activeRange == nil || onClear == nil
    }

    private func isAllowed(_ date: Date) -> Bool {
      guard let allowedDates else { return true }
      let day = calendar.startOfDay(for: date)
      let lower = calendar.startOfDay(for: allowedDates.lowerBound)
      let upper = calendar.startOfDay(for: allowedDates.upperBound)
      return day >= lower && day <= upper
    }

    private func pick(_ day: Date) {
      let normalized = calendar.startOfDay(for: day)
      guard isAllowed(normalized) else { return }
      if let start = pendingStart {
        let finalRange = start <= normalized ? start...normalized : normalized...start
        pendingStart = nil
        var next = calendarView.state
        next.selectedRange = finalRange
        next.selectedDate = nil
        calendarView.state = next
        updateHeader()
        onSelect(finalRange)
        onDismiss?()
      } else {
        pendingStart = normalized
        var next = calendarView.state
        next.selectedDate = normalized
        next.selectedRange = nil
        calendarView.state = next
        updateHeader()
      }
      notifySize()
    }

    private func shortLabel(_ date: Date) -> String {
      let formatter = DateFormatter()
      formatter.calendar = calendar
      formatter.locale = calendar.locale ?? .current
      formatter.timeZone = calendar.timeZone
      formatter.setLocalizedDateFormatFromTemplate("MMMd")
      return formatter.string(from: date)
    }

    private var showsFooter: Bool {
      onClear != nil && activeRange != nil
    }

    func preferredSize(width: CGFloat) -> CGSize {
      let width = max(1, width)
      let innerWidth = max(1, width - 2 * HaruCalendarMetrics.horizontalPadding)
      _ = innerWidth
      var heights = [CGFloat]()
      heights.append(18)
      heights.append(calendarView.intrinsicContentSize.height)
      if showsFooter {
        heights.append(1)
        heights.append(max(HaruControlScale.compact.minHeight, 28))
      }
      let total = heights.reduce(0, +)
        + CGFloat(max(0, heights.count - 1)) * 10
        + 2 * HaruCalendarMetrics.verticalPadding
      return CGSize(width: width, height: ceil(total))
    }

    override func layout() {
      super.layout()
      layoutContent()
    }

    private func layoutContent() {
      let width = bounds.width
      guard width > 0 else { return }
      let hPad = HaruCalendarMetrics.horizontalPadding
      let innerWidth = max(1, width - 2 * hPad)
      var y = HaruCalendarMetrics.verticalPadding
      var first = true
      func nextRect(height: CGFloat) -> CGRect {
        if !first { y += 10 }
        first = false
        let rect = CGRect(x: hPad, y: y, width: innerWidth, height: height)
        y += height
        return rect
      }

      let header = nextRect(height: 18)
      let endWidth = min(innerWidth / 2, ceil(endLabel.intrinsicContentSize.width))
      endLabel.frame = CGRect(x: header.maxX - endWidth, y: header.minY + 1, width: endWidth, height: 16)
      startLabel.frame = CGRect(x: header.minX, y: header.minY + 1,
        width: max(0, header.width - endWidth - 4), height: 16)

      calendarView.frame = nextRect(height: calendarView.intrinsicContentSize.height)
      if showsFooter {
        divider?.isHidden = false
        divider?.frame = nextRect(height: 1)
        let row = nextRect(height: max(HaruControlScale.compact.minHeight, 28))
        if let clearButton {
          clearButton.isHidden = false
          let size = clearButton.intrinsicContentSize
          clearButton.frame = CGRect(x: row.minX, y: row.midY - size.height / 2,
            width: min(ceil(size.width), row.width), height: size.height)
        }
      } else {
        divider?.isHidden = true
        clearButton?.isHidden = true
      }
    }

    private func notifySize() {
      needsLayout = true
      let width = bounds.width > 0 ? bounds.width : HaruCalendarMetrics.popoverWidth
      onPreferredSizeChange?(preferredSize(width: width))
    }
  }
#else
  /// Native contiguous date-range picker built on the shared calendar grid.
  final class HaruDateRangePicker: UIView {
    var range: ClosedRange<Date>? { didSet { refreshTrigger(); refreshContentSelection() } }
    var onSelect: (ClosedRange<Date>) -> Void
    var onClear: (() -> Void)?

    private let label: String
    private let placeholder: String
    private let calendar: Calendar
    private let allowedDates: ClosedRange<Date>?
    private let accent: UIColor
    private let trigger: HaruSelectionTrigger
    private weak var presentedSheet: UIViewController?
    private weak var content: HaruDateRangeContent?

    init(
      label: String,
      range: ClosedRange<Date>?,
      placeholder: String = String(localized: "Any dates"),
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
      self.calendar = calendar
      self.allowedDates = allowedDates
      self.accent = HaruColors.accent
      self.onClear = onClear
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        systemImage: "calendar",
        variant: variant,
        scale: scale
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.presentSheet() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private var rangeSummary: String {
      guard let range else { return placeholder }
      let start = HaruDateInputParser.displayLabel(for: range.lowerBound, calendar: calendar)
      let end = HaruDateInputParser.displayLabel(for: range.upperBound, calendar: calendar)
      return start == end ? start : "\(start) – \(end)"
    }

    private func refreshTrigger() {
      trigger.valueTitle = rangeSummary
      trigger.isPlaceholder = range == nil
      trigger.iconColor = range == nil ? HaruColors.textTertiary : accent
    }

    private func refreshContentSelection() {
      content?.update(range: range)
    }

    private func presentSheet() {
      guard let presenter = nearestViewController(), presentedSheet == nil else { return }
      let content = HaruDateRangeContent(
        range: range,
        calendar: calendar,
        referenceDate: Date(),
        allowedDates: allowedDates,
        onClear: { [weak self] in
          self?.range = nil
          self?.onClear?()
        },
        onDismiss: { [weak self] in
          let sheet = self?.presentedSheet
          self?.presentedSheet = nil
          sheet?.dismiss(animated: true)
        },
        onSelect: { [weak self] range in
          self?.range = range
          self?.onSelect(range)
        }
      )
      self.content = content
      let sheet = UIViewController()
      sheet.view = content
      sheet.view.backgroundColor = HaruColors.surfacePopover
      sheet.modalPresentationStyle = .pageSheet
      if let detent = sheet.sheetPresentationController {
        detent.detents = [.medium(), .large()]
        detent.prefersGrabberVisible = true
      }
      presentedSheet = sheet
      presenter.present(sheet, animated: true)
    }

    private func nearestViewController() -> UIViewController? {
      var responder: UIResponder? = next
      while let current = responder {
        if let vc = current as? UIViewController { return vc }
        responder = current.next
      }
      return nil
    }
  }

  final class HaruDateRangeContent: UIView {
    let calendar: Calendar
    let referenceDate: Date
    let allowedDates: ClosedRange<Date>?
    let onClear: (() -> Void)?
    let onDismiss: (() -> Void)?
    let onSelect: (ClosedRange<Date>) -> Void
    var onPreferredSizeChange: ((CGSize) -> Void)?

    private let startLabel = UILabel()
    private let endLabel = UILabel()
    private var calendarView: HaruCalendarView!
    private var divider: DatePickerDivider?
    private var clearButton: HaruButton?
    private var pendingStart: Date?

    init(
      range: ClosedRange<Date>?,
      calendar: Calendar = .current,
      referenceDate: Date = Date(),
      allowedDates: ClosedRange<Date>? = nil,
      onClear: (() -> Void)? = nil,
      onDismiss: (() -> Void)? = nil,
      onSelect: @escaping (ClosedRange<Date>) -> Void
    ) {
      self.calendar = calendar
      self.referenceDate = referenceDate
      self.allowedDates = allowedDates
      self.onClear = onClear
      self.onDismiss = onDismiss
      self.onSelect = onSelect
      super.init(frame: .zero)
      backgroundColor = HaruColors.surfacePopover

      for label in [startLabel, endLabel] {
        label.font = HaruTypography.supporting
        label.textColor = HaruColors.textSecondary
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
      }
      endLabel.textAlignment = .right

      var state = CalendarSelectionState(
        visibleMonth: range?.lowerBound ?? referenceDate,
        selectedRange: range,
        calendar: calendar
      )
      state.selectedRange = range
      let view = HaruCalendarView(
        calendar: calendar,
        referenceDate: referenceDate,
        allowedDates: allowedDates,
        state: state,
        changed: { [weak self] _ in
          self?.updateHeader()
          self?.notifySize()
        },
        onSelectDate: { [weak self] day in self?.pick(day) }
      )
      addSubview(view)
      calendarView = view

      if onClear != nil {
        let divider = DatePickerDivider(frame: .zero)
        addSubview(divider)
        self.divider = divider
        let clear = HaruButton(String(localized: "Clear dates"), variant: .ghost, scale: .compact) { [weak self] in
          self?.onClear?()
          self?.onDismiss?()
        }
        addSubview(clear)
        clearButton = clear
      }
      updateHeader()
    }

    required init?(coder: NSCoder) { nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
        backgroundColor = HaruColors.surfacePopover
      }
    }

    override var intrinsicContentSize: CGSize {
      preferredSize(width: bounds.width > 0 ? bounds.width : HaruCalendarMetrics.popoverWidth)
    }

    func update(range: ClosedRange<Date>?) {
      var next = calendarView.state
      next.selectedRange = range
      next.selectedDate = nil
      pendingStart = nil
      if calendarView.state != next { calendarView.state = next }
      updateHeader()
      notifySize()
    }

    private var activeRange: ClosedRange<Date>? { calendarView.state.selectedRange }

    private func updateHeader() {
      if let activeRange {
        startLabel.text = String(localized: "Start: \(shortLabel(activeRange.lowerBound))")
        endLabel.text = String(localized: "End: \(shortLabel(activeRange.upperBound))")
      } else if let pendingStart {
        startLabel.text = String(localized: "Start: \(shortLabel(pendingStart))")
        endLabel.text = ""
      } else {
        startLabel.text = String(localized: "Select start date")
        endLabel.text = ""
      }
      clearButton?.isHidden = activeRange == nil || onClear == nil
    }

    private func isAllowed(_ date: Date) -> Bool {
      guard let allowedDates else { return true }
      let day = calendar.startOfDay(for: date)
      let lower = calendar.startOfDay(for: allowedDates.lowerBound)
      let upper = calendar.startOfDay(for: allowedDates.upperBound)
      return day >= lower && day <= upper
    }

    private func pick(_ day: Date) {
      let normalized = calendar.startOfDay(for: day)
      guard isAllowed(normalized) else { return }
      if let start = pendingStart {
        let finalRange = start <= normalized ? start...normalized : normalized...start
        pendingStart = nil
        var next = calendarView.state
        next.selectedRange = finalRange
        next.selectedDate = nil
        calendarView.state = next
        updateHeader()
        onSelect(finalRange)
        onDismiss?()
      } else {
        pendingStart = normalized
        var next = calendarView.state
        next.selectedDate = normalized
        next.selectedRange = nil
        calendarView.state = next
        updateHeader()
      }
      notifySize()
    }

    private func shortLabel(_ date: Date) -> String {
      let formatter = DateFormatter()
      formatter.calendar = calendar
      formatter.locale = calendar.locale ?? .current
      formatter.timeZone = calendar.timeZone
      formatter.setLocalizedDateFormatFromTemplate("MMMd")
      return formatter.string(from: date)
    }

    private var showsFooter: Bool {
      onClear != nil && activeRange != nil
    }

    func preferredSize(width: CGFloat) -> CGSize {
      let width = max(1, width)
      var heights = [CGFloat]()
      heights.append(18)
      heights.append(calendarView.intrinsicContentSize.height)
      if showsFooter {
        heights.append(1)
        heights.append(max(HaruControlScale.compact.minHeight, 28))
      }
      let total = heights.reduce(0, +)
        + CGFloat(max(0, heights.count - 1)) * 10
        + 2 * HaruCalendarMetrics.verticalPadding
      return CGSize(width: width, height: ceil(total))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      layoutContent()
    }

    private func layoutContent() {
      let width = bounds.width
      guard width > 0 else { return }
      let hPad = HaruCalendarMetrics.horizontalPadding
      let innerWidth = max(1, width - 2 * hPad)
      var y = HaruCalendarMetrics.verticalPadding
      var first = true
      func nextRect(height: CGFloat) -> CGRect {
        if !first { y += 10 }
        first = false
        let rect = CGRect(x: hPad, y: y, width: innerWidth, height: height)
        y += height
        return rect
      }

      let header = nextRect(height: 18)
      let endWidth = min(innerWidth / 2, ceil(endLabel.intrinsicContentSize.width))
      endLabel.frame = CGRect(x: header.maxX - endWidth, y: header.minY + 1, width: endWidth, height: 16)
      startLabel.frame = CGRect(x: header.minX, y: header.minY + 1,
        width: max(0, header.width - endWidth - 4), height: 16)

      calendarView.frame = nextRect(height: calendarView.intrinsicContentSize.height)
      if showsFooter {
        divider?.isHidden = false
        divider?.frame = nextRect(height: 1)
        let row = nextRect(height: max(HaruControlScale.compact.minHeight, 28))
        if let clearButton {
          clearButton.isHidden = false
          let size = clearButton.intrinsicContentSize
          clearButton.frame = CGRect(x: row.minX, y: row.midY - size.height / 2,
            width: min(ceil(size.width), row.width), height: size.height)
        }
      } else {
        divider?.isHidden = true
        clearButton?.isHidden = true
      }
    }

    private func notifySize() {
      setNeedsLayout()
      let width = bounds.width > 0 ? bounds.width : HaruCalendarMetrics.popoverWidth
      onPreferredSizeChange?(preferredSize(width: width))
    }
  }
#endif

// MARK: - HaruDurationField

#if os(macOS)
  private final class HaruDurationInputField: NSTextField, NSTextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?

    init(placeholder: String) {
      super.init(frame: .zero)
      isEditable = true
      isSelectable = true
      isBordered = true
      bezelStyle = .roundedBezel
      drawsBackground = true
      font = HaruTypography.input
      textColor = HaruColors.textPrimary
      placeholderString = placeholder
      setAccessibilityLabel(String(localized: "Duration"))
      delegate = self
    }

    required init?(coder: NSCoder) { nil }

    func controlTextDidChange(_ obj: Notification) {
      guard (currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
      onChange?(stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      if commandSelector == #selector(NSResponder.insertNewline(_:)) {
        onSubmit?()
        return true
      }
      return false
    }
  }

  /// Inline duration selector accepting compact expressions ("90m", "1h 30m", "2h") and quick presets.
  final class HaruDurationField: NSView {
    var minutes: Int? { didSet { refreshTrigger() } }
    var onClear: (() -> Void)?
    var onCommit: (Int) -> Void

    private let label: String
    private let placeholder: String
    private let presets: [Int]
    private let trigger: HaruSelectionTrigger
    private var popover: NSPopover?

    init(
      label: String,
      minutes: Int?,
      placeholder: String = String(localized: "No estimate"),
      presets: [Int] = [15, 30, 45, 60, 120],
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      popoverID: String? = nil,
      onClear: (() -> Void)? = nil,
      onCommit: @escaping (Int) -> Void
    ) {
      self.label = label
      self.minutes = minutes
      self.placeholder = placeholder
      self.presets = presets
      self.onClear = onClear
      self.onCommit = onCommit
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        systemImage: "clock",
        variant: variant,
        scale: scale
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.togglePopover() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshTrigger() {
      trigger.valueTitle = minutes.map { HaruDurationParser.format(minutes: $0) } ?? placeholder
      trigger.isPlaceholder = minutes == nil
      trigger.iconColor = minutes == nil ? HaruColors.textTertiary : HaruColors.accent
      trigger.isActive = popover?.isShown ?? false
    }

    private func closePopover() {
      if let popover, popover.isShown { popover.close() }
      popover = nil
      refreshTrigger()
    }

    private func togglePopover() {
      if let popover, popover.isShown {
        closePopover()
        return
      }
      let content = HaruDurationContent(
        minutes: minutes,
        presets: presets,
        onClear: { [weak self] in
          self?.minutes = nil
          self?.onClear?()
        },
        onDismiss: { [weak self] in self?.closePopover() },
        onCommit: { [weak self] value in
          self?.minutes = value
          self?.onCommit(value)
        }
      )
      let width: CGFloat = 248
      let size = content.preferredSize(width: width)
      content.frame = CGRect(origin: .zero, size: size)
      let vc = NSViewController()
      vc.view = content
      vc.preferredContentSize = size
      let pop = NSPopover()
      pop.behavior = .transient
      pop.contentViewController = vc
      pop.contentSize = size
      content.onPreferredSizeChange = { [weak vc, weak pop] newSize in
        vc?.preferredContentSize = newSize
        pop?.contentSize = newSize
      }
      pop.show(relativeTo: trigger.bounds, of: trigger, preferredEdge: .maxY)
      popover = pop
      refreshTrigger()
    }
  }

  final class HaruDurationContent: NSView {
    let presets: [Int]
    let onClear: (() -> Void)?
    let onDismiss: (() -> Void)?
    let onCommit: (Int) -> Void
    var onPreferredSizeChange: ((CGSize) -> Void)?

    private let initialMinutes: Int?
    private var draft: String
    private var error: String?
    private var field: HaruDurationInputField!
    private var errorLabel: NSTextField!
    private var divider: DatePickerDivider!
    private var presetButtons = [(Int, HaruButton)]()
    private var clearButton: HaruButton?
    private var applyButton: HaruButton!

    init(
      minutes: Int?,
      presets: [Int],
      onClear: (() -> Void)? = nil,
      onDismiss: (() -> Void)? = nil,
      onCommit: @escaping (Int) -> Void
    ) {
      self.initialMinutes = minutes
      self.draft = minutes.map { HaruDurationParser.format(minutes: $0) } ?? ""
      self.presets = presets
      self.onClear = onClear
      self.onDismiss = onDismiss
      self.onCommit = onCommit
      super.init(frame: .zero)
      wantsLayer = true
      refreshBackground()

      let input = HaruDurationInputField(placeholder: String(localized: "e.g. 45m, 1h 30m, 2h"))
      input.stringValue = draft
      input.onChange = { [weak self] text in
        guard let self else { return }
        self.draft = text
        self.error = nil
        self.applyButton?.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.notifySize()
      }
      input.onSubmit = { [weak self] in self?.commitDraft() }
      addSubview(input)
      field = input

      let errorLabel = NSTextField(wrappingLabelWithString: "")
      errorLabel.font = HaruTypography.supporting
      errorLabel.textColor = HaruColors.validationError
      errorLabel.maximumNumberOfLines = 0
      errorLabel.isHidden = true
      addSubview(errorLabel)
      self.errorLabel = errorLabel

      for preset in presets {
        let title = HaruDurationParser.format(minutes: preset)
        let selected = minutes == preset
        let button = HaruButton(
          title,
          variant: selected ? .toggle(isOn: true) : .secondary,
          scale: .compact
        ) { [weak self] in
          self?.onCommit(preset)
          self?.onDismiss?()
        }
        button.setAccessibilityLabel(title)
        if selected { button.setAccessibilitySelected(true) }
        addSubview(button)
        presetButtons.append((preset, button))
      }

      let divider = DatePickerDivider(frame: .zero)
      addSubview(divider)
      self.divider = divider

      if onClear != nil {
        let clear = HaruButton(String(localized: "Clear"), variant: .ghost, scale: .compact) { [weak self] in
          self?.onClear?()
          self?.onDismiss?()
        }
        addSubview(clear)
        clearButton = clear
        clearButton?.isHidden = minutes == nil
      }

      let apply = HaruButton(String(localized: "Apply"), variant: .primary, scale: .compact) { [weak self] in
        self?.commitDraft()
      }
      apply.isEnabled = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      addSubview(apply)
      applyButton = apply
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refreshBackground()
    }
    private func refreshBackground() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = HaruColors.surfacePopover.cgColor
      }
    }

    override var intrinsicContentSize: NSSize {
      preferredSize(width: bounds.width > 0 ? bounds.width : 248)
    }

    private var inputHeight: CGFloat { HaruControlScale.compact.minHeight }
    private var buttonHeight: CGFloat { max(HaruControlScale.compact.minHeight, 28) }
    private var presetColumns: Int { 3 }
    private var presetRowCount: Int { max(1, (presets.count + presetColumns - 1) / presetColumns) }
    private var presetHeight: CGFloat {
      CGFloat(presetRowCount) * buttonHeight + CGFloat(max(0, presetRowCount - 1)) * 6
    }

    private func measureError(width: CGFloat) -> CGFloat {
      guard let error else { return 0 }
      let rect = (error as NSString).boundingRect(
        with: CGSize(width: max(1, width), height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: HaruTypography.supporting]
      )
      return max(16, ceil(rect.height))
    }

    func preferredSize(width: CGFloat) -> CGSize {
      let width = max(1, width)
      let inner = max(1, width - 24)
      var heights: [CGFloat] = [inputHeight]
      if error != nil { heights.append(measureError(width: inner)) }
      heights.append(presetHeight)
      heights.append(1)
      heights.append(buttonHeight)
      let total = heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * 10 + 24
      return CGSize(width: width, height: ceil(total))
    }

    override func layout() {
      super.layout()
      layoutContent()
    }

    private func layoutContent() {
      let width = bounds.width
      guard width > 0 else { return }
      let inner = max(1, width - 24)
      var y: CGFloat = 12
      var first = true
      func nextRect(height: CGFloat) -> CGRect {
        if !first { y += 10 }
        first = false
        let rect = CGRect(x: 12, y: y, width: inner, height: height)
        y += height
        return rect
      }

      let inputRect = nextRect(height: inputHeight)
      field.frame = CGRect(x: inputRect.minX, y: inputRect.midY - 11, width: inputRect.width, height: 22)
      if let error {
        errorLabel.stringValue = error
        errorLabel.isHidden = false
        errorLabel.frame = nextRect(height: measureError(width: inner))
      } else {
        errorLabel.stringValue = ""
        errorLabel.isHidden = true
      }

      let gridRect = nextRect(height: presetHeight)
      let gap: CGFloat = 6
      let cellWidth = max(1, (gridRect.width - CGFloat(presetColumns - 1) * gap) / CGFloat(presetColumns))
      for (index, item) in presetButtons.enumerated() {
        let col = index % presetColumns
        let row = index / presetColumns
        item.1.frame = CGRect(
          x: gridRect.minX + CGFloat(col) * (cellWidth + gap),
          y: gridRect.minY + CGFloat(row) * (buttonHeight + gap),
          width: cellWidth,
          height: buttonHeight
        )
      }

      divider.frame = nextRect(height: 1)

      let footer = nextRect(height: buttonHeight)
      if let clearButton, !clearButton.isHidden {
        let size = clearButton.intrinsicContentSize
        clearButton.frame = CGRect(x: footer.minX, y: footer.midY - size.height / 2,
          width: min(ceil(size.width), footer.width), height: size.height)
      }
      let applySize = applyButton.intrinsicContentSize
      let applyWidth = min(ceil(applySize.width), footer.width)
      applyButton.frame = CGRect(x: footer.maxX - applyWidth, y: footer.midY - applySize.height / 2,
        width: applyWidth, height: applySize.height)
    }

    private func commitDraft() {
      guard let parsed = HaruDurationParser.parseMinutes(draft) else {
        error = String(localized: "Use formats like 30m, 1h 30m, or 2h.")
        notifySize()
        return
      }
      error = nil
      onCommit(parsed)
      onDismiss?()
    }

    private func notifySize() {
      needsLayout = true
      let width = bounds.width > 0 ? bounds.width : 248
      onPreferredSizeChange?(preferredSize(width: width))
    }
  }
#else
  private final class HaruDurationInputField: UITextField, UITextFieldDelegate {
    var onChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?

    init(placeholder: String) {
      super.init(frame: .zero)
      borderStyle = .roundedRect
      font = HaruTypography.input
      textColor = HaruColors.textPrimary
      self.placeholder = placeholder
      accessibilityLabel = String(localized: "Duration")
      returnKeyType = .done
      delegate = self
      addTarget(self, action: #selector(changed), for: .editingChanged)
    }

    required init?(coder: NSCoder) { nil }

    @objc private func changed() {
      guard markedTextRange == nil else { return }
      onChange?(text ?? "")
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      guard markedTextRange == nil else { return false }
      onSubmit?()
      return true
    }
  }

  /// Inline duration selector accepting compact expressions ("90m", "1h 30m", "2h") and quick presets.
  final class HaruDurationField: UIView {
    var minutes: Int? { didSet { refreshTrigger() } }
    var onClear: (() -> Void)?
    var onCommit: (Int) -> Void

    private let label: String
    private let placeholder: String
    private let presets: [Int]
    private let trigger: HaruSelectionTrigger
    private weak var presentedSheet: UIViewController?

    init(
      label: String,
      minutes: Int?,
      placeholder: String = String(localized: "No estimate"),
      presets: [Int] = [15, 30, 45, 60, 120],
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      popoverID: String? = nil,
      onClear: (() -> Void)? = nil,
      onCommit: @escaping (Int) -> Void
    ) {
      self.label = label
      self.minutes = minutes
      self.placeholder = placeholder
      self.presets = presets
      self.onClear = onClear
      self.onCommit = onCommit
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        systemImage: "clock",
        variant: variant,
        scale: scale
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.presentSheet() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshTrigger() {
      trigger.valueTitle = minutes.map { HaruDurationParser.format(minutes: $0) } ?? placeholder
      trigger.isPlaceholder = minutes == nil
      trigger.iconColor = minutes == nil ? HaruColors.textTertiary : HaruColors.accent
    }

    private func presentSheet() {
      guard let presenter = nearestViewController(), presentedSheet == nil else { return }
      let content = HaruDurationContent(
        minutes: minutes,
        presets: presets,
        onClear: { [weak self] in
          self?.minutes = nil
          self?.onClear?()
        },
        onDismiss: { [weak self] in
          let sheet = self?.presentedSheet
          self?.presentedSheet = nil
          sheet?.dismiss(animated: true)
        },
        onCommit: { [weak self] value in
          self?.minutes = value
          self?.onCommit(value)
        }
      )
      let sheet = UIViewController()
      sheet.view = content
      sheet.view.backgroundColor = HaruColors.surfacePopover
      sheet.modalPresentationStyle = .pageSheet
      if let detent = sheet.sheetPresentationController {
        detent.detents = [.medium(), .large()]
        detent.prefersGrabberVisible = true
      }
      presentedSheet = sheet
      presenter.present(sheet, animated: true)
    }

    private func nearestViewController() -> UIViewController? {
      var responder: UIResponder? = next
      while let current = responder {
        if let vc = current as? UIViewController { return vc }
        responder = current.next
      }
      return nil
    }
  }

  final class HaruDurationContent: UIView {
    let presets: [Int]
    let onClear: (() -> Void)?
    let onDismiss: (() -> Void)?
    let onCommit: (Int) -> Void
    var onPreferredSizeChange: ((CGSize) -> Void)?

    private let initialMinutes: Int?
    private var draft: String
    private var error: String?
    private var field: HaruDurationInputField!
    private var errorLabel: UILabel!
    private var divider: DatePickerDivider!
    private var presetButtons = [(Int, HaruButton)]()
    private var clearButton: HaruButton?
    private var applyButton: HaruButton!

    init(
      minutes: Int?,
      presets: [Int],
      onClear: (() -> Void)? = nil,
      onDismiss: (() -> Void)? = nil,
      onCommit: @escaping (Int) -> Void
    ) {
      self.initialMinutes = minutes
      self.draft = minutes.map { HaruDurationParser.format(minutes: $0) } ?? ""
      self.presets = presets
      self.onClear = onClear
      self.onDismiss = onDismiss
      self.onCommit = onCommit
      super.init(frame: .zero)
      backgroundColor = HaruColors.surfacePopover

      let input = HaruDurationInputField(placeholder: String(localized: "e.g. 45m, 1h 30m, 2h"))
      input.text = draft
      input.onChange = { [weak self] text in
        guard let self else { return }
        self.draft = text
        self.error = nil
        self.applyButton?.isEnabled = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        self.notifySize()
      }
      input.onSubmit = { [weak self] in self?.commitDraft() }
      addSubview(input)
      field = input

      let errorLabel = UILabel()
      errorLabel.font = HaruTypography.supporting
      errorLabel.textColor = HaruColors.validationError
      errorLabel.numberOfLines = 0
      errorLabel.isHidden = true
      addSubview(errorLabel)
      self.errorLabel = errorLabel

      for preset in presets {
        let title = HaruDurationParser.format(minutes: preset)
        let selected = minutes == preset
        let button = HaruButton(
          title,
          variant: selected ? .toggle(isOn: true) : .secondary,
          scale: .compact
        ) { [weak self] in
          self?.onCommit(preset)
          self?.onDismiss?()
        }
        button.accessibilityLabel = title
        if selected { button.accessibilityTraits = button.accessibilityTraits.union(.selected) }
        addSubview(button)
        presetButtons.append((preset, button))
      }

      let divider = DatePickerDivider(frame: .zero)
      addSubview(divider)
      self.divider = divider

      if onClear != nil {
        let clear = HaruButton(String(localized: "Clear"), variant: .ghost, scale: .compact) { [weak self] in
          self?.onClear?()
          self?.onDismiss?()
        }
        addSubview(clear)
        clearButton = clear
        clearButton?.isHidden = minutes == nil
      }

      let apply = HaruButton(String(localized: "Apply"), variant: .primary, scale: .compact) { [weak self] in
        self?.commitDraft()
      }
      apply.isEnabled = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      addSubview(apply)
      applyButton = apply
    }

    required init?(coder: NSCoder) { nil }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
        backgroundColor = HaruColors.surfacePopover
      }
    }

    override var intrinsicContentSize: CGSize {
      preferredSize(width: bounds.width > 0 ? bounds.width : 248)
    }

    private var inputHeight: CGFloat { HaruControlScale.compact.minHeight }
    private var buttonHeight: CGFloat { max(HaruControlScale.compact.minHeight, 28) }
    private var presetColumns: Int { 3 }
    private var presetRowCount: Int { max(1, (presets.count + presetColumns - 1) / presetColumns) }
    private var presetHeight: CGFloat {
      CGFloat(presetRowCount) * buttonHeight + CGFloat(max(0, presetRowCount - 1)) * 6
    }

    private func measureError(width: CGFloat) -> CGFloat {
      guard let error else { return 0 }
      errorLabel.text = error
      return max(16, ceil(errorLabel.sizeThatFits(CGSize(width: max(1, width), height: .greatestFiniteMagnitude)).height))
    }

    func preferredSize(width: CGFloat) -> CGSize {
      let width = max(1, width)
      let inner = max(1, width - 24)
      var heights: [CGFloat] = [inputHeight]
      if error != nil { heights.append(measureError(width: inner)) }
      heights.append(presetHeight)
      heights.append(1)
      heights.append(buttonHeight)
      let total = heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * 10 + 24
      return CGSize(width: width, height: ceil(total))
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      layoutContent()
    }

    private func layoutContent() {
      let width = bounds.width
      guard width > 0 else { return }
      let inner = max(1, width - 24)
      var y: CGFloat = 12
      var first = true
      func nextRect(height: CGFloat) -> CGRect {
        if !first { y += 10 }
        first = false
        let rect = CGRect(x: 12, y: y, width: inner, height: height)
        y += height
        return rect
      }

      let inputRect = nextRect(height: inputHeight)
      field.frame = inputRect
      if let error {
        errorLabel.text = error
        errorLabel.isHidden = false
        errorLabel.frame = nextRect(height: measureError(width: inner))
      } else {
        errorLabel.text = ""
        errorLabel.isHidden = true
      }

      let gridRect = nextRect(height: presetHeight)
      let gap: CGFloat = 6
      let cellWidth = max(1, (gridRect.width - CGFloat(presetColumns - 1) * gap) / CGFloat(presetColumns))
      for (index, item) in presetButtons.enumerated() {
        let col = index % presetColumns
        let row = index / presetColumns
        item.1.frame = CGRect(
          x: gridRect.minX + CGFloat(col) * (cellWidth + gap),
          y: gridRect.minY + CGFloat(row) * (buttonHeight + gap),
          width: cellWidth,
          height: buttonHeight
        )
      }

      divider.frame = nextRect(height: 1)
      let footer = nextRect(height: buttonHeight)
      if let clearButton, !clearButton.isHidden {
        let size = clearButton.intrinsicContentSize
        clearButton.frame = CGRect(x: footer.minX, y: footer.midY - size.height / 2,
          width: min(ceil(size.width), footer.width), height: size.height)
      }
      let applySize = applyButton.intrinsicContentSize
      let applyWidth = min(ceil(applySize.width), footer.width)
      applyButton.frame = CGRect(x: footer.maxX - applyWidth, y: footer.midY - applySize.height / 2,
        width: applyWidth, height: applySize.height)
    }

    private func commitDraft() {
      guard let parsed = HaruDurationParser.parseMinutes(draft) else {
        error = String(localized: "Use formats like 30m, 1h 30m, or 2h.")
        notifySize()
        return
      }
      error = nil
      onCommit(parsed)
      onDismiss?()
    }

    private func notifySize() {
      setNeedsLayout()
      let width = bounds.width > 0 ? bounds.width : 248
      onPreferredSizeChange?(preferredSize(width: width))
    }
  }
#endif
