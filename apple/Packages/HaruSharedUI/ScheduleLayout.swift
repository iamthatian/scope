#if TASKS
import SwiftUI

enum ScheduleZoom: Int, CaseIterable {
  case week = 8, month = 31, quarter = 92, year = 365
  var title: String {
    switch self {
    case .week: String(localized: "Week")
    case .month: String(localized: "Month")
    case .quarter: String(localized: "Quarter")
    case .year: String(localized: "Year")
    }
  }

  static func visibleDays(_ days: CGFloat, magnification: CGFloat) -> CGFloat {
    let scale = magnification.isFinite && magnification > 0 ? magnification : 1
    return min(CGFloat(year.rawValue), max(CGFloat(week.rawValue), days / scale))
  }

  // Only the tick density changes in steps. The day width always follows the pinch.
  static func ticks(for days: CGFloat) -> ScheduleZoom {
    switch days {
    case ..<16: .week
    case ..<54: .month
    case ..<184: .quarter
    default: .year
    }
  }
}

struct ScheduleAxis: Equatable {
  let calendar: Calendar
  let origin: Date
  let unit: CGFloat
  func index(_ date: Date) -> Int {
    calendar.dateComponents([.day], from: calendar.startOfDay(for: origin),
      to: calendar.startOfDay(for: date)).day ?? 0
  }
  func day(_ i: Int) -> Date {
    calendar.date(byAdding: .day, value: i, to: calendar.startOfDay(for: origin)) ?? origin
  }
  func x(_ date: Date) -> CGFloat { CGFloat(index(date)) * unit }
  func date(_ x: CGFloat) -> Date { day(Int(floor(x / unit))) }

  // Keep the fractional civil day under the viewport center while changing scale.
  func anchored(center: CGFloat, scroll: CGFloat, newUnit: CGFloat) -> (Date, CGFloat) {
    let index = center / unit - scroll / newUnit
    return (day(Int(floor(index))), index - floor(index))
  }
}

struct ScheduleDrag {
  static let threshold: CGFloat = 4
  let source: ScheduleLayout.Block?
  let edge: ScheduleEdit.Edge
  let rows: [Todo]
  let first: CGFloat
  let y: CGFloat
  var pointer: CGFloat

  func delta(_ left: CGFloat, _ unit: CGFloat) -> Int {
    let days = Int(((left + pointer - first) / unit).rounded())
    guard let source else { return days }
    let length = max(1, Int((source.span / unit).rounded()))
    switch edge {
    case .leading: return min(length - 1, days)
    case .trailing: return max(1 - length, days)
    case .move: return days
    }
  }
  func direction(width: CGFloat) -> CGFloat {
    pointer < 28 ? -1 : pointer > width - 28 ? 1 : 0
  }
}

struct ScheduleMark: Identifiable, Equatable {
  enum Kind { case work, deadline, project, milestone }
  let id: String
  let title: String
  let start: Date
  let last: Date
  let kind: Kind
  var task: Todo?
  var project: CollectionRecord?
  var habitID: String?
  var group = ""
  var heading = ""
  var tint: Color = .secondary

  var warning: Bool {
    guard let due = task?.date, task?.completed == nil else { return false }
    return Calendar.current.compare(last, to: due, toGranularity: .day) == .orderedDescending
  }
  var tooltip: HaruTooltipContent {
    var details: [HaruTooltipDetail] = []
    if let planned = task?.planned {
      let schedule: String
      if let minutes = task?.duration, minutes > 0 {
        let end = planned.addingTimeInterval(Double(minutes) * 60)
        schedule = (planned..<end).formatted(.interval.year().month().day().hour().minute())
      } else {
        schedule = planned.formatted(date: .abbreviated, time: .shortened)
      }
      details.append(
        HaruTooltipDetail(label: String(localized: "Scheduled"), value: schedule, systemImage: "calendar")
      )
    } else if task == nil {
      details.append(
        HaruTooltipDetail(
          label: String(localized: "Date"),
          value: start.formatted(date: .abbreviated, time: .omitted),
          systemImage: "calendar"
        )
      )
    }
    if let due = task?.date {
      details.append(
        HaruTooltipDetail(
          label: String(localized: "Deadline"),
          value: due.formatted(date: .abbreviated, time: .omitted),
          systemImage: "flag"
        )
      )
    }
    if warning {
      details.append(
        HaruTooltipDetail(
          label: String(localized: "Warning"),
          value: String(localized: "Scheduled after deadline"),
          systemImage: "exclamationmark.triangle.fill",
          isWarning: true
        )
      )
    }
    return HaruTooltipContent(title: title, details: details)
  }
}

// Each node stores the earliest free position in its subtree. Descending left
// first finds the lowest available lane in logarithmic time, even for dense days.
private struct LaneIndex {
  let base: Int
  var ends: [CGFloat]
  init(_ count: Int) {
    var n = 1
    while n < count { n *= 2 }
    base = n
    ends = Array(repeating: -.infinity, count: n * 2)
  }
  mutating func insert(_ start: CGFloat, _ end: CGFloat, preferred: Int?) -> Int {
    var i = 1
    if let preferred, preferred < base, ends[base + preferred] <= start {
      i = base + preferred
    } else {
      while i < base {
        i *= 2
        if ends[i] > start { i += 1 }
      }
    }
    let result = i - base
    ends[i] = end
    while i > 1 {
      i /= 2
      ends[i] = min(ends[i * 2], ends[i * 2 + 1])
    }
    return result
  }
}

struct ScheduleLayout {
  struct Block: Identifiable, Equatable {
    let mark: ScheduleMark
    var id: String { mark.id }
    let x, span, width, y: CGFloat
  }
  struct Header: Identifiable {
    let id, title: String
    let y: CGFloat
  }
  var lanes: [[Block]] = []
  var headers: [Header] = []
  var assignments: [String: Int] = [:]
  var height: CGFloat = 8
  var order: [Todo] = []
  var positions: [UUID: CGPoint] = [:]

  // Sorting, civil-day conversion and text measurement are independent of scale.
  struct Prepared {
    struct Item {
      let mark: ScheduleMark
      let start, days: Int
      let labelWidth: CGFloat
    }
    let calendar: Calendar
    let origin: Date
    var groups: [(key: String, heading: String, items: [Item])] = []

    @MainActor init(_ marks: [ScheduleMark], axis: ScheduleAxis, collapsed: Set<String>) {
      calendar = axis.calendar
      origin = axis.origin
      let grouped = Dictionary(grouping: marks, by: \.group)
      let keys = grouped.keys.sorted {
        (grouped[$0]?.first?.heading ?? "", $0) < (grouped[$1]?.first?.heading ?? "", $1)
      }
      #if os(macOS)
      let font = NSFont.systemFont(ofSize: 13, weight: .medium)
      #else
      let font = UIFont.systemFont(ofSize: 13, weight: .medium)
      #endif
      var measurements: [String: CGFloat] = [:]
      var coordinates: [Date: Int] = [:]
      func day(_ date: Date) -> Int {
        if let cached = coordinates[date] { return cached }
        let index = axis.index(date)
        coordinates[date] = index
        return index
      }
      for key in keys {
        guard let items = grouped[key], let first = items.first else { continue }
        if !key.isEmpty && collapsed.contains(key) {
          groups.append((key, first.heading, []))
          continue
        }
        let sorted = items.sorted { ($0.start, $0.last, $0.id) < ($1.start, $1.last, $1.id) }
        let measured = sorted.map { mark in
          let start = day(mark.start)
          let label = String(mark.title.prefix(80))
          let text = measurements[label] ?? (label as NSString).size(withAttributes: [.font: font]).width
          measurements[label] = text
          let padding: CGFloat = mark.kind == .deadline || mark.warning ? 69 : 48
          return Item(mark: mark, start: start, days: max(1, day(mark.last) - start + 1),
            labelWidth: ceil(text) + padding)
        }
        groups.append((key, first.heading, measured))
      }
    }
  }

  let prepared: Prepared
  let axis: ScheduleAxis

  init(_ prepared: Prepared, axis: ScheduleAxis, pitch: CGFloat, previous: [String: Int] = [:]) {
    self.axis = axis
    self.prepared = prepared
    let shift = axis.index(prepared.origin)
    for (key, heading, items) in prepared.groups {
      if !key.isEmpty {
        headers.append(Header(id: key, title: heading, y: height))
        height += 30
        if items.isEmpty { continue }
      }
      var index = LaneIndex(items.count)
      let base = lanes.count
      for item in items {
        let mark = item.mark
        let x = CGFloat(item.start + shift) * axis.unit
        let span = CGFloat(item.days) * axis.unit
        let width = max(span - 2, min(axis.unit < 5 ? 122 : 212, item.labelWidth))
        let preferred = previous[mark.id].flatMap { $0 < lanes.count - base ? $0 : nil }
        let lane = index.insert(x, x + max(span, width + 6), preferred: preferred)
        assignments[mark.id] = lane
        if lane == lanes.count - base { lanes.append([]) }
        lanes[base + lane].append(Block(mark: mark, x: x, span: span, width: width,
          y: height + CGFloat(lane) * pitch))
      }
      // Moving a task later can make lane 1 sort before lane 0. Restore
      // the relative order of packed lanes without reserving empty space
      // or changing collision detection when zooming out.
      let count = lanes.count - base
      if !previous.isEmpty, count > 1 {
        var destinations = [Int?](repeating: nil, count: count)
        var unused = Array(repeating: true, count: count)
        for i in 0..<count {
          if let prior = previous[lanes[base + i][0].id], unused.indices.contains(prior), unused[prior] {
            destinations[i] = prior
            unused[prior] = false
          }
        }
        if destinations.indices.contains(where: { destinations[$0] != nil && destinations[$0] != $0 }) {
          let packed = Array(lanes[base...])
          var remaining = unused.indices.filter { unused[$0] }.makeIterator()
          for i in 0..<count {
            let destination = destinations[i] ?? remaining.next()!
            guard destination != i else { continue }
            let y = height + CGFloat(destination) * pitch
            lanes[base + destination] = packed[i].map { block in
              assignments[block.id] = destination
              return Block(mark: block.mark, x: block.x, span: block.span, width: block.width, y: y)
            }
          }
        }
      }
      height += CGFloat(lanes.count - base) * pitch + 12
    }
    for lane in lanes {
      for block in lane {
        if let task = block.mark.task, positions[task.id] == nil {
          positions[task.id] = CGPoint(x: block.x, y: block.y)
          order.append(task)
        }
      }
    }
  }

  // Query in the packed coordinate system and project only on-screen blocks.
  // Keep lanes stable until the gesture ends, even as labels get closer together.
  func visible(in rect: CGRect, projectedTo target: ScheduleAxis? = nil) -> [Block] {
    let target = target ?? axis
    let scale = target.unit / axis.unit
    let shift = target.origin == axis.origin ? 0 : target.x(axis.origin)
    let left = (rect.minX - shift) / scale
    let right = (rect.maxX - shift) / scale
    var result: [Block] = []
    let first = lanes.firstIndexAtOrAfter { ($0.first?.y ?? 0) >= rect.minY }
    for lane in lanes.dropFirst(first) {
      if let block = lane.first, block.y > rect.maxY { break }
      // Only the preceding block can extend into the viewport from the left.
      let start = max(0, lane.firstIndexAtOrAfter { $0.x >= left } - 1)
      for i in start..<lane.count {
        let block = lane[i]
        if block.x > right { break }
        if scale == 1 && shift == 0 {
          if block.x + block.width >= left { result.append(block) }
          continue
        }
        let span = block.span * scale
        let gap = i + 1 < lane.count ? (lane[i + 1].x - block.x) * scale : CGFloat.infinity
        let width = max(span - 2, min(block.width, 212, max(1, gap - 6)))
        if block.x * scale + shift + width < rect.minX { continue }
        result.append(Block(mark: block.mark, x: block.x * scale + shift, span: span,
          width: width, y: block.y))
      }
    }
    return result
  }
}

private extension Array {
  func firstIndexAtOrAfter(_ satisfies: (Element) -> Bool) -> Int {
    var lo = 0, hi = count
    while lo < hi {
      let mid = lo + (hi - lo) / 2
      if satisfies(self[mid]) { hi = mid } else { lo = mid + 1 }
    }
    return lo
  }
}
#endif
