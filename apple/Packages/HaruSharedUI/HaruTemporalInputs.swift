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

    init(
      label: String,
      date: Date?,
      placeholder: String = "No date",
      includeTime: Bool = false,
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      calendar: Calendar = .current,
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

    private func togglePopover() {
      if let popover, popover.isShown {
        popover.close()
        self.popover = nil
        refreshTrigger()
        return
      }
      let vc = NSViewController()
      vc.view = makePopoverContent()
      let pop = NSPopover()
      pop.behavior = .transient
      pop.contentViewController = vc
      pop.show(relativeTo: trigger.bounds, of: trigger, preferredEdge: .maxY)
      popover = pop
      refreshTrigger()
    }

    private func makePopoverContent() -> NSView {
      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = 10
      root.translatesAutoresizingMaskIntoConstraints = false

      let input = HaruSearchField(placeholder: String(localized: "Type a date…"))
      input.onSubmit = { [weak self, weak input] in
        guard let self, let raw = input?.text,
          let parsed = HaruDateInputParser.parse(raw, calendar: self.calendar)
        else { return }
        self.date = parsed
        self.onSelect(parsed)
        self.popover?.close()
        self.popover = nil
        self.refreshTrigger()
      }
      root.addArrangedSubview(input)
      input.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      let picker = NSDatePicker()
      picker.datePickerStyle = .clockAndCalendar
      picker.datePickerElements = includeTime ? [.yearMonthDay, .hourMinute] : [.yearMonthDay]
      picker.calendar = calendar
      picker.dateValue = date ?? Date()
      picker.target = self
      picker.action = #selector(handleDatePicked(_:))
      root.addArrangedSubview(picker)

      if let onClear, date != nil {
        let clear = HaruButton("Clear date", variant: .ghost, scale: .compact) { [weak self] in
          self?.date = nil
          onClear()
          self?.popover?.close()
          self?.popover = nil
          self?.refreshTrigger()
        }
        root.addArrangedSubview(clear)
      }

      let container = NSView()
      container.addSubview(root)
      NSLayoutConstraint.activate([
        container.widthAnchor.constraint(equalToConstant: HaruCalendarMetrics.popoverWidth),
        root.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: HaruCalendarMetrics.horizontalPadding),
        root.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -HaruCalendarMetrics.horizontalPadding),
        root.topAnchor.constraint(equalTo: container.topAnchor, constant: HaruCalendarMetrics.verticalPadding),
        root.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -HaruCalendarMetrics.verticalPadding),
      ])
      return container
    }

    @objc private func handleDatePicked(_ sender: NSDatePicker) {
      let picked = includeTime ? sender.dateValue : calendar.startOfDay(for: sender.dateValue)
      date = picked
      onSelect(picked)
      if !includeTime {
        popover?.close()
        popover = nil
        refreshTrigger()
      }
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

    init(
      label: String,
      date: Date?,
      placeholder: String = "No date",
      includeTime: Bool = false,
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      calendar: Calendar = .current,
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

    private func presentSheet() {
      guard let presenter = nearestViewController() else { return }
      let sheet = UIViewController()
      sheet.view.backgroundColor = HaruColors.surfacePopover

      let root = UIStackView()
      root.axis = .vertical
      root.spacing = 12
      root.translatesAutoresizingMaskIntoConstraints = false

      let picker = UIDatePicker()
      picker.preferredDatePickerStyle = .inline
      picker.datePickerMode = includeTime ? .dateAndTime : .date
      picker.calendar = calendar
      picker.date = date ?? Date()
      picker.tintColor = accent
      picker.addAction(UIAction { [weak self, weak picker, weak sheet] _ in
        guard let self, let picker else { return }
        let picked = self.includeTime ? picker.date : self.calendar.startOfDay(for: picker.date)
        self.date = picked
        self.onSelect(picked)
        if !self.includeTime {
          sheet?.dismiss(animated: true)
        }
      }, for: .valueChanged)
      root.addArrangedSubview(picker)

      if let onClear, date != nil {
        let clear = HaruButton("Clear date", variant: .ghost, scale: .compact) { [weak self, weak sheet] in
          self?.date = nil
          onClear()
          sheet?.dismiss(animated: true)
        }
        root.addArrangedSubview(clear)
      }

      sheet.view.addSubview(root)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
        root.trailingAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
        root.topAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.topAnchor, constant: 16),
      ])
      sheet.modalPresentationStyle = .pageSheet
      if let detent = sheet.sheetPresentationController {
        detent.detents = [.medium(), .large()]
      }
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
