import Foundation

struct TaskDate: Codable, Equatable, Sendable {
  enum Kind: String, Codable { case day, instant, dayRange, timeRange }
  let kind: Kind
  let start: Date
  let end: Date?
  let zone: String

  init(_ start: Date, end: Date? = nil, timed: Bool = false, calendar: Calendar = .current) {
    self.start = timed ? start : calendar.startOfDay(for: start)
    self.end = timed ? end : end.map { calendar.startOfDay(for: $0) }
    zone = calendar.timeZone.identifier
    kind = timed ? (end == nil ? .instant : .timeRange) : (end == nil ? .day : .dayRange)
  }

  var timed: Bool { kind == .instant || kind == .timeRange }
  var due: Date { end ?? start }
  var last: Date { kind == .timeRange ? due.addingTimeInterval(-0.001) : due }
  var reservedMinutes: Int? {
    kind == .timeRange ? max(1, Int((due.timeIntervalSince(start) / 60).rounded())) : nil
  }
  func overdue(at now: Date = .now, calendar: Calendar = .current) -> Bool {
    timed ? due < now : due < calendar.startOfDay(for: now)
  }
  func intersects(_ interval: DateInterval) -> Bool { start < interval.end && last >= interval.start }

  var label: String {
    let format = Date.FormatStyle.dateTime.month(.abbreviated).day()
    let clock = Date.FormatStyle.dateTime.hour().minute()
    func dayLabel(_ day: Date) -> String {
      if Calendar.current.isDateInToday(day) { return String(localized: "Today") }
      if Calendar.current.isDateInTomorrow(day) { return String(localized: "Tomorrow") }
      return day.formatted(format)
    }
    let first = dayLabel(start)
    guard let end else { return timed ? first + ", " + start.formatted(clock) : first }
    if Calendar.current.isDate(start, inSameDayAs: end) {
      return timed ? first + ", " + start.formatted(clock) + "–" + end.formatted(clock) : first
    }
    return timed ? start.formatted(format.hour().minute()) + " – " + end.formatted(format.hour().minute())
      : first + " – " + dayLabel(end)
  }

  static func firstSlot(in window: DateInterval, busy: [DateInterval], minutes: Int) -> TaskDate? {
    guard minutes > 0 else { return nil }
    let length = TimeInterval(minutes) * 60
    var cursor = window.start
    for block in busy.sorted(by: { $0.start < $1.start }) where block.end > cursor {
      if block.start.timeIntervalSince(cursor) >= length { break }
      cursor = block.end
    }
    let end = cursor.addingTimeInterval(length)
    return end <= window.end ? TaskDate(cursor, end: end, timed: true) : nil
  }

  static func hourlyDrops(_ tasks: [Todo], at start: Date) -> [TaskDate] {
    var cursor = start
    return tasks.map { task in
      let date = task.hourlyDrop(at: cursor)
      cursor = date.due
      return date
    }
  }

  func onDay(_ day: Date, calendar: Calendar = .current) -> TaskDate {
    let span = calendar.dateComponents([.day], from: calendar.startOfDay(for: start),
      to: calendar.startOfDay(for: last)).day ?? 0
    return TaskDate(day, end: end == nil ? nil : calendar.date(byAdding: .day, value: span, to: day),
      calendar: calendar)
  }
}

struct LegacySchedule: Codable, Equatable, Sendable {
  var date, planned, start: Date?
  var duration: Int?
  var needsReview: Bool {
    (date != nil && planned != nil && date != planned) || (start != nil && resolved?.end == nil)
  }
  var resolved: TaskDate? {
    guard let at = date ?? planned ?? start else { return nil }
    let cal = Calendar.current
    let timed = cal.startOfDay(for: at) != at
    if let start, let date, start < date, (cal.startOfDay(for: start) != start) == timed {
      return TaskDate(start, end: date, timed: timed)
    }
    if date == nil, planned != nil, timed, let duration, duration > 0 {
      return TaskDate(at, end: at.addingTimeInterval(Double(duration) * 60), timed: true)
    }
    return TaskDate(at, timed: timed)
  }
}

extension Todo {
  var date: Date? { taskDate?.due }
  var scheduledStart: Date? { taskDate?.start }
  func hourlyDrop(at start: Date) -> TaskDate {
    if taskDate?.kind == .instant { return TaskDate(start, timed: true) }
    let seconds = taskDate.flatMap { $0.kind == .timeRange ? $0.due.timeIntervalSince($0.start) : nil }
      ?? Double(estimate ?? 30) * 60
    return TaskDate(start, end: start.addingTimeInterval(seconds), timed: true)
  }
}

extension Todo {
  var suggestedCountdown: Int? {
    if let estimate { return min(120, estimate) }
    guard let date = taskDate, date.kind == .timeRange else { return nil }
    let remaining = date.due.timeIntervalSince(max(.now, date.start))
    return remaining > 0 ? min(120, Int(ceil(remaining / 60))) : nil
  }
}

struct TaskWorkload {
  var estimated = 0
  var ongoing = 0
  var unestimated = 0
  var reserved = 0
  var tracked = 0

  init(_ tasks: [Todo], day: Date, calendar: Calendar = .current) {
    guard let bounds = calendar.dateInterval(of: .day, for: day) else { return }
    var intervals = [DateInterval]()
    var seconds: TimeInterval = 0
    for task in tasks where !task.trashed && task.canceled == nil {
      for session in task.sessions ?? [] {
        seconds += max(0, min(session.end, bounds.end).timeIntervalSince(max(session.start, bounds.start)))
      }
      guard task.completed == nil, let date = task.taskDate else { continue }
      if let minutes = task.estimate {
        if calendar.isDate(date.start, inSameDayAs: date.last) {
          estimated += minutes
        } else {
          ongoing += minutes
        }
      } else { unestimated += 1 }
      if date.kind == .timeRange, date.intersects(bounds) {
        intervals.append(DateInterval(start: max(bounds.start, date.start), end: min(bounds.end, date.due)))
      }
    }
    tracked = Int(seconds / 60)
    var cursor = bounds.start
    var busy: TimeInterval = 0
    for interval in intervals.sorted(by: { $0.start < $1.start }) {
      busy += max(0, interval.end.timeIntervalSince(max(cursor, interval.start)))
      cursor = max(cursor, interval.end)
    }
    reserved = Int(busy / 60)
  }
}
