#if TASKS
import SwiftUI

struct HabitProgress: Identifiable {
  let record: CollectionRecord
  let date: Date
  let goal: HabitGoal
  let amount: Int
  let total: Int
  var id: String { record.id + ":" + HabitGoal.dayKey(date) }
  var plannedMinute: Int? {
    let habit = record.habit
    return habit?.plans?[HabitGoal.dayKey(date)] ?? (goal.schedule == .weekly ? nil : habit?.plannedMinute)
  }
  var plannedTime: Date? {
    guard let minute = plannedMinute else { return nil }
    return Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: date)
  }
  var complete: Bool { total >= goal.target }
  var binary: Bool { goal.unit == .count && (goal.target == 1 || (goal.schedule == .weekly && goal.target <= 7)) }
  var summary: String {
    let value = "\(total)/\(goal.target)"
    let measure = goal.unit == .minutes ? String(localized: "\(value) min") : value
    return goal.schedule == .weekly ? String(localized: "\(measure) this week") : measure
  }
}

struct HabitIndex {
  let definitions: [CollectionRecord]
  let entries: [String: CollectionRecord]

  // Only the open inspector needs history. Gather it during the existing
  // catalog pass so paging does not rescan unrelated habits.
  let activity: [HabitCheckIn]

  init(_ catalog: Catalog, activityFor habitID: String? = nil) {
    definitions = catalog.groups(.habit).filter { $0.habit?.stopped != true }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    var days = [String: CollectionRecord]()
    var logs = [HabitCheckIn]()
    for record in catalog.records where record.kind == .habitDay {
      days[record.id] = record
      if let habitID, let entry = record.checkIn, entry.habitID == habitID, entry.amount > 0 {
        logs.append(entry)
      }
    }
    entries = days
    activity = logs.sorted { $0.day > $1.day }
  }

  func progress(_ record: CollectionRecord, on date: Date, scheduledOnly: Bool = false) -> HabitProgress? {
    let day = HabitGoal.dayKey(date)
    guard let definition = record.habit, let goal = definition.goal(on: day) else { return nil }
    var calendar = Calendar.current
    let weekday = calendar.component(.weekday, from: date)
    if let end = definition.endDay, day > end { return nil }
    if definition.skippedDays?.contains(day) == true { return nil }
    if definition.plans?[day] == nil {
      if goal.schedule == .weekdays && !goal.weekdays.contains(weekday) { return nil }
      if scheduledOnly && goal.schedule == .weekly { return nil }
    }
    func amount(_ key: String) -> Int {
      entries[record.id + ":" + key]?.checkIn?.amount ?? 0
    }
    let value = amount(day)
    var total = value
    if goal.schedule == .weekly {
      calendar.firstWeekday = goal.firstWeekday
      guard let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start else { return nil }
      total = (0..<7).reduce(0) { sum, offset in
        guard let d = calendar.date(byAdding: .day, value: offset, to: start) else { return sum }
        let key = HabitGoal.dayKey(d)
        guard definition.goal(on: key)?.from == goal.from else { return sum }
        return sum + amount(key)
      }
    }
    return HabitProgress(record: record, date: date, goal: goal, amount: value, total: total)
  }
}

extension TaskList {
  func setHabitBoundary(_ record: CollectionRecord, date: Date, start: Bool) {
    guard let habit = record.habit, let first = habit.goals.first else { return }
    let key = HabitGoal.dayKey(date)
    let hasConflict = catalog.records.contains {
      guard let entry = $0.checkIn, entry.habitID == record.id, entry.amount > 0 else { return false }
      return start ? key > entry.day : key < entry.day
    }
    guard !hasConflict, start ? (habit.goals.count == 1 && key <= (habit.endDay ?? "9999-12-31")) : key >= first.from else {
      error = String(localized: "Choose a date that keeps the schedule and existing check-ins intact.")
      return
    }
    editHabit(record.id) { if start { $0.goals[0].from = key } else { $0.endDay = key } }
  }

  @discardableResult func planHabit(_ id: String, on date: Date, timed: Bool, moving source: String? = nil) -> Bool {
    let day = HabitGoal.dayKey(date)
    guard let habit = catalog.activeGroup(id)?.habit, !habit.paused, habit.goal(on: day) != nil,
      day >= HabitGoal.dayKey(.now), day <= (habit.endDay ?? "9999-12-31") else { return false }
    let index = HabitIndex(catalog)
    let time = Calendar.current.dateComponents([.hour, .minute], from: date)
    let minute = (time.hour ?? 0) * 60 + (time.minute ?? 0)
    if let source {
      guard source >= HabitGoal.dayKey(.now), HabitGoal.localDate(source) != nil,
        (index.entries[id + ":" + source]?.checkIn?.amount ?? 0) == 0 else { return false }
    }
    return editHabit(id) { definition in
      var plans = definition.plans ?? [:]
      var skipped = Set(definition.skippedDays ?? [])
      let old = source.flatMap { plans[$0] }
      if let source, day != source {
        plans[source] = nil
        if definition.goal(on: source)?.schedule != .weekly { skipped.insert(source) }
      }
      skipped.remove(day)
      plans[day] = timed ? minute : old ?? definition.plannedMinute ?? 540
      definition.plans = plans
      definition.skippedDays = skipped.sorted()
    }
  }

  func dropHabit(_ values: [String], on date: Date, timed: Bool) -> Bool? {
    guard let raw = values.first, raw.hasPrefix("haru-habit|") else { return nil }
    let parts = raw.split(separator: "|").map(String.init)
    guard parts.count == 2 || parts.count == 3 else { return false }
    return planHabit(parts[1], on: date, timed: timed, moving: parts.count == 3 ? parts[2] : nil)
  }

  var prospectiveHabit: CollectionRecord? {
    guard let row = activePane.selectedHabit, row.habit?.paused == false,
      HabitIndex(catalog).progress(row, on: .now)?.goal.unit == .minutes else { return nil }
    return row
  }

  @discardableResult func creditHabitFocus(_ id: String, day: String, session: UUID, minutes: Int) -> Bool {
    let index = HabitIndex(catalog)
    guard let record = catalog.activeGroup(id), let date = HabitGoal.localDate(day),
      let progress = index.progress(record, on: date), progress.goal.unit == .minutes,
      minutes > 0 else { return true }
    var entry = index.entries[progress.id] ?? CollectionRecord(id: progress.id, kind: .habitDay, name: day)
    var sessions = entry.checkIn?.focusSessions ?? [:]
    guard sessions[session.uuidString] == nil else { return true }
    sessions[session.uuidString] = minutes
    entry.checkIn = HabitCheckIn(habitID: id, day: day, amount: min(99999, progress.amount + minutes),
      focusSessions: sessions)
    return saveGroup(entry)
  }

  func habitReminderDates(now: Date = Date()) -> [String: [Date]] {
    let index = HabitIndex(catalog)
    let archived = catalog.archivedListIDs()
    var result = [String: [Date]]()
    for record in index.definitions {
      guard let habit = record.habit, !habit.paused, let minute = habit.reminderMinute,
        habit.listID.map(archived.contains) != true else { continue }
      for offset in 0..<14 {
        let day = now.addingDays(offset)
        guard let p = index.progress(record, on: day), !p.complete,
          let fire = Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day),
          fire > now else { continue }
        result[record.id, default: []].append(fire)
      }
    }
    return result
  }

  var supportsHabitRows: Bool {
    !group.isEmpty || scope == .today || scope == .upcoming
  }

  var listHabitRows: [HabitProgress] {
    guard supportsHabitRows, showHabits, layout == .list else { return [] }
    let index = HabitIndex(catalog)
    guard !index.definitions.isEmpty else { return [] }
    let today = scope == .upcoming ? earliestUpcoming : Calendar.current.startOfDay(for: Date())
    return (0..<(scope == .upcoming ? 7 : 1)).flatMap {
      habitRows(on: today.addingDays($0), source: index)
    }
  }

  func habitRows(on date: Date, agenda: Bool = false, source: HabitIndex? = nil) -> [HabitProgress] {
    guard (supportsHabitRows || (agenda && scope == .all)), showHabits, !hasActiveFilter, query.isEmpty else { return [] }
    let index = source ?? HabitIndex(catalog)
    let lists = activeListIDs
    let archived = catalog.archivedListIDs()
    return index.definitions.compactMap { record in
      guard let habit = record.habit, !habit.paused,
        group.isEmpty || habit.listID.map(lists.contains) == true,
        habit.listID.map(archived.contains) != true,
        let progress = index.progress(record, on: date, scheduledOnly: agenda || scope == .upcoming),
        agenda || showCompletedInList || !progress.complete else { return nil }
      return progress
    }
  }

  @discardableResult func checkIn(_ progress: HabitProgress, amount: Int, steps: [UUID]? = nil) -> Bool {
    let index = HabitIndex(catalog)
    guard (0...99999).contains(amount), progress.date < Calendar.current.startOfDay(for: .now).addingDays(1),
      let current = index.definitions.first(where: { $0.id == progress.record.id }),
      current.habit?.paused == false,
      let latest = index.progress(current, on: progress.date),
      latest.amount == progress.amount, latest.goal == progress.goal else {
      error = String(localized: "This check-in is unavailable or has changed.")
      return false
    }
    let key = HabitGoal.dayKey(progress.date)
    var entry = index.entries[progress.id] ?? CollectionRecord(id: progress.id, kind: .habitDay, name: key)
    entry.checkIn = HabitCheckIn(habitID: current.id, day: key, amount: amount,
      focusSessions: entry.checkIn?.focusSessions)
    if let routine = current.habit?.steps, !routine.isEmpty {
      entry.checkIn?.completedSteps = steps ?? (amount > 0 ? routine.map(\.id) : [])
    }
    return saveGroup(entry)
  }
}

private extension Date {
  func addingDays(_ count: Int) -> Date {
    Calendar.current.date(byAdding: .day, value: count, to: self) ?? self
  }
}

struct HabitListControl: View {
  let catalog: Catalog
  @Binding var selection: String?

  var body: some View {
    let lists = catalog.groups(.project)
    let options = [HaruSelectionOption(id: "", title: String(localized: "No list"))]
      + lists.map { HaruSelectionOption(id: $0.id, title: catalog.label($0.id)) }
    HaruSelect(label: "List", selection: selection ?? "", options: options,
      searchable: lists.count > 8, allowNesting: true) { selection = $0.isEmpty ? nil : $0 }
  }
}

struct HabitGoalControl: View {
  @Binding var goal: HabitGoal
  var creating = false
  var onCommit: (() -> Void)?
  @SwiftUI.State private var open = false
  @SwiftUI.State private var popoverID = UUID().uuidString

  var body: some View {
    NativeChoice(label: "Schedule", title: goal.label, symbol: creating ? "repeat" : nil, action: { open.toggle() })
    .onChange(of: open) { if !open { onCommit?() } }
    .haruAnchoredPopover(id: "habit-goal-\(popoverID)", isPresented: $open) {
      VStack(alignment: .leading, spacing: 14) {
        if creating {
          HaruDatePicker(label: "Start date", date: HabitGoal.localDate(goal.from)) {
            goal.from = HabitGoal.dayKey($0)
          }
        }
        HaruSelect(label: "Schedule", selection: goal.schedule, options: [
          HaruSelectionOption(id: .daily, title: String(localized: "Daily")),
          HaruSelectionOption(id: .weekdays, title: String(localized: "Specific days")),
          HaruSelectionOption(id: .weekly, title: String(localized: "Weekly goal")),
        ], expand: true, allowNesting: true) { schedule in
          guard goal.schedule != schedule else { return }
          goal.schedule = schedule
          goal.weekdays = goal.schedule == .weekdays ? [Calendar.current.component(.weekday, from: Date())] : []
        }
        if goal.schedule == .weekdays {
          let calendar = Calendar.current
          HStack {
            ForEach(0..<7, id: \.self) { offset in
              let day = (calendar.firstWeekday - 1 + offset) % 7 + 1
              let chosen = goal.weekdays.contains(day)
              Button(calendar.veryShortWeekdaySymbols[day - 1]) {
                if chosen {
                  if goal.weekdays.count > 1 { goal.weekdays.removeAll { $0 == day } }
                } else { goal.weekdays.append(day) }
              }
              .buttonStyle(.bordered).tint(chosen ? Kind.tasks.tint : .secondary)
              .accessibilityLabel(calendar.weekdaySymbols[day - 1])
              .accessibilityAddTraits(chosen ? .isSelected : [])
            }
          }
        }
        HStack {
          Text("Target")
          HabitTargetField(value: $goal.target).frame(width: 72)
          HaruSelect(label: "Unit", selection: goal.unit, options: [
            HaruSelectionOption(id: .count, title: String(localized: "Check-ins")),
            HaruSelectionOption(id: .minutes, title: String(localized: "Minutes")),
          ], allowNesting: true) { goal.unit = $0 }
        }
        NativeChoice(label: "Done", title: "Done", action: { open = false }).frame(maxWidth: .infinity, alignment: .trailing)
      }.environment(\.nativeInspectorControls, true).padding().frame(width: 280)
    }
  }
}

extension HabitGoal {
  static func localDate(_ key: String) -> Date? {
    let parts = key.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 3 else { return nil }
    return Calendar(identifier: .gregorian).date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
  }

  var label: String {
    let value = unit == .minutes ? String(localized: "\(target) min") : "\(target)×"
    switch schedule {
    case .weekly: return String(localized: "\(value) per week")
    case .daily: return target == 1 && unit == .count ? String(localized: "Daily") : String(localized: "\(value) per day")
    case .weekdays: return weekdays.sorted().map { Calendar.current.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ") + " · " + value
    }
  }
}
#endif
