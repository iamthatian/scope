#if TASKS
import Foundation

extension TaskList {
  private func switchTracking<T: Encodable>(_ command: String, target: CollectionTarget, payload: T) -> Bool {
    guard !hasDrafts else { error = String(localized: "Save drafts first."); return false }
    do {
      let request = try Storage.Request(.tasks, .organize(
        targets: JSONEncoder().encode([target]), command: command, name: nil,
        data: String(decoding: JSONEncoder().encode(payload), as: UTF8.self)), now: Date())
      _ = try Storage.perform(request, as: Todo.self)
      notify_post(Kind.tasks.scheme + ".changed")
      reload()
      return true
    } catch { self.error = error.localizedDescription; return false }
  }

  func trackHabit(_ task: Todo) {
    guard let rule = task.recurrence, !rule.after, rule.interval == 1, rule.limit == nil,
      ["day", "week", "weekdays"].contains(rule.unit), task.embeds?.isEmpty != false,
      task.parentID == nil, !items.contains(where: { $0.parentID == task.id.uuidString }) else {
      error = String(localized: "Tracking supports fixed daily or weekly tasks without subtasks, embedded content or a repeat count.")
      return
    }
    let calendar = Calendar.current
    let start = task.scheduledStart ?? rule.cursor
    var goal = HabitGoal(from: HabitGoal.dayKey(max(start, Date())))
    if rule.unit != "day" {
      goal.schedule = .weekdays
      goal.weekdays = rule.unit == "week" ? [calendar.component(.weekday, from: rule.cursor)]
        : (0..<7).compactMap { rule.days & (1 << $0) == 0 ? nil : ($0 + 1) % 7 + 1 }
    }
    func minute(_ date: Date) -> Int {
      calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
    }
    var habit = HabitDefinition(goals: [goal], details: task.body, listID: task.collectionID)
    habit.sourceTask = task.id
    habit.detailRuns = task.richRuns
    habit.labels = task.tagIDs
    habit.endDay = rule.until.map { HabitGoal.dayKey($0) }
    habit.duration = task.estimate
    habit.plannedMinute = minute(start) == 0 ? nil : minute(start)
    habit.reminderMinute = task.reminder.map(minute)
    let row = CollectionRecord(habit: habit, kind: .habit, name: task.name, revision: 1)
    if switchTracking("trackHabit", target: CollectionTarget(id: task.id.uuidString, revision: task.revision), payload: row) {
      openHabit(row)
    }
  }

  func stopTracking(_ record: CollectionRecord) {
    guard let habit = record.habit, let goal = habit.goals.last, goal.schedule != .weekly,
      let start = HabitGoal.localDate(goal.from) else {
      error = String(localized: "Choose fixed days before switching to a recurring task.")
      return
    }
    let calendar = Calendar.current
    let index = HabitIndex(catalog)
    let today = calendar.startOfDay(for: Date())
    let first = max(start, today)
    let minute = habit.plannedMinute ?? 0
    let dates = (0..<14).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    guard let day = dates.first(where: { date in
      guard let progress = index.progress(record, on: date), !progress.complete else { return false }
      return goal.schedule == .daily || goal.weekdays.contains(calendar.component(.weekday, from: date))
    }), let planned = calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day) else {
      error = String(localized: "No upcoming date is available for this schedule.")
      return
    }
    let id = habit.sourceTask ?? UUID()
    var rule = RepeatRule(anchor: planned, cursor: planned, unit: goal.schedule == .daily ? "day" : "weekdays")
    if goal.schedule == .weekdays {
      rule.days = goal.weekdays.reduce(0) { $0 | (1 << (($1 + 5) % 7)) }
    }
    if let end = habit.endDay.flatMap(HabitGoal.localDate) {
      rule.until = calendar.date(bySettingHour: 23, minute: 59, second: 59, of: end)
    }
    var payload = Todo(id: id, title: record.name, taskDate: TaskDate(planned, timed: true), recurrence: rule)
    if let reminder = habit.reminderMinute {
      payload.reminder = calendar.date(bySettingHour: reminder / 60, minute: reminder % 60, second: 0, of: day)
    }
    if switchTracking("resumeTask", target: CollectionTarget(id: record.id, revision: record.revision), payload: payload),
      let task = item(id) { jump(task) }
  }
}
#endif
