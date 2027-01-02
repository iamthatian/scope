#if TASKS
import Foundation

extension GraphSnapshot {
  // Only project definitions with an explicit connection to a node already in scope.
  func includingHabits(_ catalog: Catalog) -> GraphSnapshot {
    var result = self
    let visible = Set(nodes.filter { $0.domain == .tasks && $0.state != "unavailable" }.map(\.key))
    for row in catalog.groups(.habit) where row.habit?.stopped != true {
      let targets = (row.habit?.connections ?? []).map { "Tasks/" + $0.uuidString }.filter(visible.contains)
      guard !targets.isEmpty else { continue }
      let key = "Habit/" + row.id
      result.nodes.append(Node(key: key, id: row.id, title: row.name, state: "habit", domain: .tasks,
        revision: nil, x: 0, y: 0))
      for target in targets {
        result.edges.append(Edge(source: key, target: target, kind: "related", context: nil, blocking: false, points: []))
      }
    }
    return result
  }
}

extension TaskList {
  func habitScheduleMarks() -> [ScheduleMark] {
    guard supportsHabitRows, showHabits, !hasActiveFilter else { return [] }
    let index = HabitIndex(catalog)
    guard !index.definitions.isEmpty else { return [] }
    let calendar = Calendar.current
    let first = scope == .upcoming ? earliestUpcoming : calendar.startOfDay(for: Date())
    let days = (0..<(scope == .today ? 1 : 7)).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    var result: [ScheduleMark] = []
    for day in days {
      for progress in habitRows(on: day, agenda: true, source: index) {
        guard let start = progress.plannedTime, let duration = progress.record.habit?.duration,
          timelineCompleted || !progress.complete else { continue }
        let last = start.addingTimeInterval(Double(duration * 60) - 0.001)
        result.append(ScheduleMark(id: progress.id, title: progress.record.name, start: start, last: last,
          kind: .work, habitID: progress.record.id, group: "habits", heading: String(localized: "Habits")))
      }
    }
    return result
  }
}
#endif
