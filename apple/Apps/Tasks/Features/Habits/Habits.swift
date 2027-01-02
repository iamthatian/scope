#if TASKS
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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

#if os(macOS)
final class HabitListControl: NSView {
  private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
  private var ids: [String] = []
  private let onChange: (String?) -> Void

  init(catalog: Catalog, selection: String?, onChange: @escaping (String?) -> Void) {
    self.onChange = onChange
    super.init(frame: .zero)
    popup.font = HaruTypography.compactControl
    popup.setAccessibilityLabel(String(localized: "List"))
    popup.target = self
    popup.action = #selector(selected)
    popup.translatesAutoresizingMaskIntoConstraints = false
    addSubview(popup)
    NSLayoutConstraint.activate([
      popup.leadingAnchor.constraint(equalTo: leadingAnchor),
      popup.trailingAnchor.constraint(equalTo: trailingAnchor),
      popup.topAnchor.constraint(equalTo: topAnchor),
      popup.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight),
    ])
    update(catalog: catalog, selection: selection)
  }
  required init?(coder: NSCoder) { nil }

  func update(catalog: Catalog, selection: String?) {
    let lists = catalog.groups(.project)
    ids = [""] + lists.map(\.id)
    let titles = [String(localized: "No list")] + lists.map { catalog.label($0.id) }
    popup.removeAllItems()
    popup.addItems(withTitles: titles)
    let target = selection ?? ""
    if let index = ids.firstIndex(of: target) { popup.selectItem(at: index) }
  }

  @objc private func selected() {
    let index = popup.indexOfSelectedItem
    guard ids.indices.contains(index) else { return }
    let value = ids[index]
    onChange(value.isEmpty ? nil : value)
  }
}

final class HabitGoalControl: NSView, NSPopoverDelegate {
  private var goal: HabitGoal
  private let creating: Bool
  private let onChange: ((HabitGoal) -> Void)?
  private let onCommit: ((HabitGoal) -> Void)?
  private let button: BoardButton
  private var popover: NSPopover?

  init(goal: HabitGoal, creating: Bool = false, onChange: ((HabitGoal) -> Void)? = nil, onCommit: ((HabitGoal) -> Void)? = nil) {
    self.goal = goal
    self.creating = creating
    self.onChange = onChange
    self.onCommit = onCommit
    self.button = BoardButton(goal.label, symbol: creating ? "repeat" : nil) {}
    super.init(frame: .zero)
    button.font = HaruTypography.compactControl
    button.contentTintColor = HaruColors.textPrimary
    button.setAccessibilityLabel(String(localized: "Schedule"))
    button.click = { [weak self] in self?.togglePopover() }
    button.translatesAutoresizingMaskIntoConstraints = false
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight),
    ])
  }
  required init?(coder: NSCoder) { nil }

  func update(_ next: HabitGoal) {
    goal = next
    button.title = goal.label
  }

  private func togglePopover() {
    if let popover, popover.isShown {
      popover.close()
      return
    }
    let controller = HabitGoalEditorController(goal: goal, creating: creating, onUpdate: { [weak self] updated in
      guard let self else { return }
      self.goal = updated
      self.button.title = updated.label
      self.onChange?(updated)
    }, onDone: { [weak self] in
      self?.popover?.close()
    })
    let popup = NSPopover()
    popup.behavior = .transient
    popup.delegate = self
    popup.contentViewController = controller
    popup.contentSize = controller.preferredContentSize
    popover = popup
    popup.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
  }

  func popoverDidClose(_ notification: Notification) {
    if notification.object as? NSPopover === popover {
      popover = nil
      onCommit?(goal)
    }
  }
}

private final class HabitGoalEditorController: NSViewController, NSTextFieldDelegate {
  private var goal: HabitGoal
  private let creating: Bool
  private let onUpdate: (HabitGoal) -> Void
  private let onDone: () -> Void
  private let stack = NSStackView()
  private let weekdayRow = NSStackView()
  private var weekdayButtons: [(day: Int, button: NSButton)] = []
  private let targetField = NSTextField()
  private let schedulePopup = NSPopUpButton(frame: .zero, pullsDown: false)
  private let unitPopup = NSPopUpButton(frame: .zero, pullsDown: false)
  private let schedules: [HabitGoal.Schedule] = [.daily, .weekdays, .weekly]
  private let units: [HabitGoal.Unit] = [.count, .minutes]

  init(goal: HabitGoal, creating: Bool, onUpdate: @escaping (HabitGoal) -> Void, onDone: @escaping () -> Void) {
    self.goal = goal
    self.creating = creating
    self.onUpdate = onUpdate
    self.onDone = onDone
    super.init(nibName: nil, bundle: nil)
    preferredContentSize = CGSize(width: 280, height: creating ? 260 : 216)
  }
  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let root = DesktopSurface(HaruColors.surfacePopover)
    root.frame = CGRect(origin: .zero, size: preferredContentSize)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -16),
    ])

    if creating {
      let startRow = NSStackView()
      startRow.orientation = .horizontal
      startRow.spacing = 8
      let startLabel = NSTextField(labelWithString: String(localized: "Start date"))
      startLabel.font = HaruTypography.propertyLabel
      startLabel.textColor = HaruColors.textSecondary
      let picker = NSDatePicker()
      picker.datePickerElements = .yearMonthDay
      picker.datePickerStyle = .textFieldAndStepper
      picker.dateValue = HabitGoal.localDate(goal.from) ?? Date()
      picker.target = self
      picker.action = #selector(startChanged(_:))
      startRow.addArrangedSubview(startLabel)
      startRow.addArrangedSubview(picker)
      stack.addArrangedSubview(startRow)
    }

    schedulePopup.addItems(withTitles: [
      String(localized: "Daily"),
      String(localized: "Specific days"),
      String(localized: "Weekly goal"),
    ])
    schedulePopup.setAccessibilityLabel(String(localized: "Schedule"))
    schedulePopup.selectItem(at: schedules.firstIndex(of: goal.schedule) ?? 0)
    schedulePopup.target = self
    schedulePopup.action = #selector(scheduleChanged)
    stack.addArrangedSubview(schedulePopup)
    schedulePopup.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

    weekdayRow.orientation = .horizontal
    weekdayRow.spacing = 4
    let calendar = Calendar.current
    for offset in 0..<7 {
      let day = (calendar.firstWeekday - 1 + offset) % 7 + 1
      let btn = NSButton(title: calendar.veryShortWeekdaySymbols[day - 1], target: self, action: #selector(toggleWeekday(_:)))
      btn.tag = day
      btn.bezelStyle = .rounded
      btn.setButtonType(.pushOnPushOff)
      btn.setAccessibilityLabel(calendar.weekdaySymbols[day - 1])
      weekdayButtons.append((day, btn))
      weekdayRow.addArrangedSubview(btn)
    }
    stack.addArrangedSubview(weekdayRow)

    let targetRow = NSStackView()
    targetRow.orientation = .horizontal
    targetRow.alignment = .centerY
    targetRow.spacing = 8
    let targetLabel = NSTextField(labelWithString: String(localized: "Target"))
    targetLabel.font = HaruTypography.propertyLabel
    targetLabel.textColor = HaruColors.textPrimary
    targetField.stringValue = goal.target.formatted(.number.grouping(.never))
    targetField.placeholderString = String(localized: "Target")
    targetField.bezelStyle = .roundedBezel
    targetField.font = HaruTypography.input
    targetField.delegate = self
    targetField.widthAnchor.constraint(equalToConstant: 72).isActive = true
    unitPopup.addItems(withTitles: [String(localized: "Check-ins"), String(localized: "Minutes")])
    unitPopup.setAccessibilityLabel(String(localized: "Unit"))
    unitPopup.selectItem(at: units.firstIndex(of: goal.unit) ?? 0)
    unitPopup.target = self
    unitPopup.action = #selector(unitChanged)
    targetRow.addArrangedSubview(targetLabel)
    targetRow.addArrangedSubview(targetField)
    targetRow.addArrangedSubview(unitPopup)
    stack.addArrangedSubview(targetRow)

    let done = NSButton(title: String(localized: "Done"), target: self, action: #selector(doneTapped))
    done.bezelStyle = .rounded
    done.keyEquivalent = "\r"
    let footer = NSStackView(views: [NSView(), done])
    footer.orientation = .horizontal
    stack.addArrangedSubview(footer)
    footer.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

    refreshWeekdays()
    view = root
  }

  private func refreshWeekdays() {
    weekdayRow.isHidden = goal.schedule != .weekdays
    for (day, btn) in weekdayButtons {
      let chosen = goal.weekdays.contains(day)
      btn.state = chosen ? .on : .off
      btn.bezelColor = chosen ? HaruColors.nativeAccent : nil
    }
  }

  @objc private func startChanged(_ sender: NSDatePicker) {
    goal.from = HabitGoal.dayKey(sender.dateValue)
    onUpdate(goal)
  }

  @objc private func scheduleChanged() {
    let idx = schedulePopup.indexOfSelectedItem
    guard schedules.indices.contains(idx) else { return }
    let schedule = schedules[idx]
    guard goal.schedule != schedule else { return }
    goal.schedule = schedule
    goal.weekdays = schedule == .weekdays ? [Calendar.current.component(.weekday, from: Date())] : []
    refreshWeekdays()
    onUpdate(goal)
  }

  @objc private func toggleWeekday(_ sender: NSButton) {
    let day = sender.tag
    if goal.weekdays.contains(day) {
      if goal.weekdays.count > 1 { goal.weekdays.removeAll { $0 == day } }
    } else {
      goal.weekdays.append(day)
    }
    refreshWeekdays()
    onUpdate(goal)
  }

  func controlTextDidChange(_ notification: Notification) {
    if let number = try? Int(targetField.stringValue, format: .number.grouping(.never), lenient: false) {
      goal.target = min(99999, max(1, number))
      onUpdate(goal)
    }
  }

  @objc private func unitChanged() {
    let idx = unitPopup.indexOfSelectedItem
    guard units.indices.contains(idx) else { return }
    goal.unit = units[idx]
    onUpdate(goal)
  }

  @objc private func doneTapped() { onDone() }
}
#else
final class HabitListControl: UIView {
  private let button = UIButton(type: .system)
  private let onChange: (String?) -> Void

  init(catalog: Catalog, selection: String?, onChange: @escaping (String?) -> Void) {
    self.onChange = onChange
    super.init(frame: .zero)
    button.accessibilityLabel = String(localized: "List")
    button.showsMenuAsPrimaryAction = true
    button.changesSelectionAsPrimaryAction = true
    button.contentHorizontalAlignment = .leading
    button.translatesAutoresizingMaskIntoConstraints = false
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget),
    ])
    update(catalog: catalog, selection: selection)
  }
  required init?(coder: NSCoder) { nil }

  func update(catalog: Catalog, selection: String?) {
    let lists = catalog.groups(.project)
    let current = selection ?? ""
    var actions = [UIAction(title: String(localized: "No list"), state: current.isEmpty ? .on : .off) { [weak self] _ in
      self?.onChange(nil)
    }]
    for list in lists {
      let id = list.id
      actions.append(UIAction(title: catalog.label(id), state: current == id ? .on : .off) { [weak self] _ in
        self?.onChange(id)
      })
    }
    button.menu = UIMenu(children: actions)
  }
}

final class HabitGoalControl: UIView {
  private var goal: HabitGoal
  private let creating: Bool
  private let onChange: ((HabitGoal) -> Void)?
  private let onCommit: ((HabitGoal) -> Void)?
  private let button = UIButton(type: .system)

  init(goal: HabitGoal, creating: Bool = false, onChange: ((HabitGoal) -> Void)? = nil, onCommit: ((HabitGoal) -> Void)? = nil) {
    self.goal = goal
    self.creating = creating
    self.onChange = onChange
    self.onCommit = onCommit
    super.init(frame: .zero)
    var config = UIButton.Configuration.plain()
    config.title = goal.label
    if creating { config.image = UIImage(systemName: "repeat"); config.imagePadding = 6 }
    config.baseForegroundColor = HaruColors.textPrimary
    button.configuration = config
    button.contentHorizontalAlignment = .leading
    button.accessibilityLabel = String(localized: "Schedule")
    button.addTarget(self, action: #selector(presentEditor), for: .touchUpInside)
    button.translatesAutoresizingMaskIntoConstraints = false
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget),
    ])
  }
  required init?(coder: NSCoder) { nil }

  func update(_ next: HabitGoal) {
    goal = next
    var config = button.configuration ?? .plain()
    config.title = goal.label
    button.configuration = config
  }

  @objc private func presentEditor() {
    var next: UIResponder? = self
    while let responder = next, !(responder is UIViewController) { next = responder.next }
    guard let parent = next as? UIViewController, parent.presentedViewController == nil else { return }
    let editor = HabitGoalEditorController(goal: goal, creating: creating, onUpdate: { [weak self] updated in
      guard let self else { return }
      self.update(updated)
      self.onChange?(updated)
    }, onCommit: { [weak self] finalGoal in
      guard let self else { return }
      self.update(finalGoal)
      self.onCommit?(finalGoal)
    })
    editor.popoverPresentationController?.sourceView = button
    editor.popoverPresentationController?.sourceRect = button.bounds
    parent.present(editor, animated: true)
  }
}

private final class HabitGoalEditorController: UIViewController, UIPopoverPresentationControllerDelegate {
  private var goal: HabitGoal
  private let creating: Bool
  private let onUpdate: (HabitGoal) -> Void
  private let onCommit: (HabitGoal) -> Void
  private let weekdayRow = UIStackView()
  private var weekdayButtons: [(day: Int, button: UIButton)] = []
  private let targetField = UITextField()
  private let scheduleButton = UIButton(type: .system)
  private let unitButton = UIButton(type: .system)
  private let schedules: [(HabitGoal.Schedule, String)] = [
    (.daily, String(localized: "Daily")),
    (.weekdays, String(localized: "Specific days")),
    (.weekly, String(localized: "Weekly goal")),
  ]
  private let units: [(HabitGoal.Unit, String)] = [
    (.count, String(localized: "Check-ins")),
    (.minutes, String(localized: "Minutes")),
  ]

  init(goal: HabitGoal, creating: Bool, onUpdate: @escaping (HabitGoal) -> Void, onCommit: @escaping (HabitGoal) -> Void) {
    self.goal = goal
    self.creating = creating
    self.onUpdate = onUpdate
    self.onCommit = onCommit
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .popover
    popoverPresentationController?.delegate = self
  }
  required init?(coder: NSCoder) { nil }

  func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isBeingDismissed { onCommit(goal) }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfacePopover
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
    ])

    if creating {
      let picker = UIDatePicker()
      picker.datePickerMode = .date
      picker.date = HabitGoal.localDate(goal.from) ?? Date()
      picker.addAction(UIAction { [weak self, weak picker] _ in
        guard let self, let picker else { return }
        self.goal.from = HabitGoal.dayKey(picker.date)
        self.onUpdate(self.goal)
      }, for: .valueChanged)
      stack.addArrangedSubview(picker)
    }

    scheduleButton.showsMenuAsPrimaryAction = true
    scheduleButton.changesSelectionAsPrimaryAction = true
    scheduleButton.accessibilityLabel = String(localized: "Schedule")
    rebuildScheduleMenu()
    stack.addArrangedSubview(scheduleButton)

    weekdayRow.axis = .horizontal
    weekdayRow.distribution = .fillEqually
    weekdayRow.spacing = 4
    let calendar = Calendar.current
    for offset in 0..<7 {
      let day = (calendar.firstWeekday - 1 + offset) % 7 + 1
      let btn = UIButton(type: .system)
      btn.tag = day
      btn.setTitle(calendar.veryShortWeekdaySymbols[day - 1], for: .normal)
      btn.accessibilityLabel = calendar.weekdaySymbols[day - 1]
      btn.layer.cornerRadius = 6
      btn.addTarget(self, action: #selector(toggleWeekday(_:)), for: .touchUpInside)
      weekdayButtons.append((day, btn))
      weekdayRow.addArrangedSubview(btn)
    }
    stack.addArrangedSubview(weekdayRow)

    let targetLabel = UILabel()
    targetLabel.text = String(localized: "Target")
    targetLabel.font = HaruTypography.propertyLabel
    targetLabel.textColor = HaruColors.textPrimary
    targetField.text = goal.target.formatted(.number.grouping(.never))
    targetField.placeholder = String(localized: "Target")
    targetField.keyboardType = .numberPad
    targetField.borderStyle = .roundedRect
    targetField.widthAnchor.constraint(equalToConstant: 72).isActive = true
    targetField.addTarget(self, action: #selector(targetChanged), for: .editingChanged)
    unitButton.showsMenuAsPrimaryAction = true
    unitButton.changesSelectionAsPrimaryAction = true
    unitButton.accessibilityLabel = String(localized: "Unit")
    rebuildUnitMenu()
    let targetRow = UIStackView(arrangedSubviews: [targetLabel, targetField, unitButton])
    targetRow.axis = .horizontal
    targetRow.alignment = .center
    targetRow.spacing = 8
    stack.addArrangedSubview(targetRow)

    let done = UIButton(type: .system)
    done.setTitle(String(localized: "Done"), for: .normal)
    done.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true) }, for: .touchUpInside)
    let footer = UIStackView(arrangedSubviews: [UIView(), done])
    footer.axis = .horizontal
    stack.addArrangedSubview(footer)

    refreshWeekdays()
    let size = stack.systemLayoutSizeFitting(CGSize(width: 248, height: 0),
      withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    preferredContentSize = CGSize(width: 280, height: size.height + 32)
  }

  private func rebuildScheduleMenu() {
    scheduleButton.menu = UIMenu(children: schedules.map { schedule, title in
      UIAction(title: title, state: goal.schedule == schedule ? .on : .off) { [weak self] _ in
        guard let self, self.goal.schedule != schedule else { return }
        self.goal.schedule = schedule
        self.goal.weekdays = schedule == .weekdays ? [Calendar.current.component(.weekday, from: Date())] : []
        self.refreshWeekdays()
        self.onUpdate(self.goal)
      }
    })
  }

  private func rebuildUnitMenu() {
    unitButton.menu = UIMenu(children: units.map { unit, title in
      UIAction(title: title, state: goal.unit == unit ? .on : .off) { [weak self] _ in
        guard let self else { return }
        self.goal.unit = unit
        self.onUpdate(self.goal)
      }
    })
  }

  private func refreshWeekdays() {
    weekdayRow.isHidden = goal.schedule != .weekdays
    for (day, btn) in weekdayButtons {
      let chosen = goal.weekdays.contains(day)
      btn.backgroundColor = chosen ? HaruColors.accent.withAlphaComponent(0.2) : HaruColors.surfaceInput
      btn.setTitleColor(chosen ? HaruColors.accent : HaruColors.textSecondary, for: .normal)
      btn.accessibilityTraits = chosen ? [.button, .selected] : .button
    }
  }

  @objc private func toggleWeekday(_ sender: UIButton) {
    let day = sender.tag
    if goal.weekdays.contains(day) {
      if goal.weekdays.count > 1 { goal.weekdays.removeAll { $0 == day } }
    } else {
      goal.weekdays.append(day)
    }
    refreshWeekdays()
    onUpdate(goal)
  }

  @objc private func targetChanged() {
    if let number = try? Int(targetField.text ?? "", format: .number.grouping(.never), lenient: false) {
      goal.target = min(99999, max(1, number))
      onUpdate(goal)
    }
  }
}
#endif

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
