#if TASKS
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class RepeatEditor: TaskFormController {
  convenience init(w: TaskList, task: Todo) {
    self.init(rule: task.recurrence, date: task.scheduledStart ?? task.date) {
      w.change([task], "repeat", $0.map(TaskValue.rule))
    }
  }
  convenience init(w: TaskList, group: CollectionRecord) {
    self.init(rule: group.recurrence, date: nil) { rule in
      var copy = group
      copy.recurrence = rule
      return w.saveGroup(copy)
    }
  }
  init(rule: RepeatRule?, date: Date?, apply: @escaping (RepeatRule?) -> Bool) {
    super.init(nibName: nil, bundle: nil)
    let start = rule?.cursor ?? date ?? Date()
    var draft = rule ?? RepeatRule(anchor: start, cursor: start)
    draft.anchor = start
    form.label("Repeat", heading: true)
    form.date(start) { draft.anchor = $0 }
    let units = ["day", "week", "weekdays", "month", "lastWeekday", "year"]
    form.choice("Frequency", ["Daily", "Weekly", "Selected weekdays", "Monthly", "Last weekday", "Yearly"],
      index: units.firstIndex(of: draft.unit) ?? 0) { draft.unit = units[$0] }
    form.text("Interval", value: String(draft.interval)) { draft.interval = min(999, max(1, Int($0) ?? 1)) }
    form.label("Selected weekdays")
    for (i, name) in Calendar.current.weekdaySymbols.enumerated() {
      let bit = 1 << i
      form.choice(name, [name + " · Off", name + " · On"], index: draft.days & bit == 0 ? 0 : 1) { index in
        if index == 1 { draft.days |= bit } else { draft.days &= ~bit }
      }
    }
    form.choice("Count from", ["Scheduled date", "Completion"], index: draft.after ? 1 : 0) { draft.after = $0 == 1 }
    form.choice("Checklist", ["Keep checklist", "Reset checklist"], index: draft.reset ? 1 : 0) { draft.reset = $0 == 1 }
    form.text("Occurrence limit", value: draft.limit.map(String.init) ?? "") { draft.limit = Int($0).map { max(1, $0) } }
    form.choice("End", ["No end", "End on date"], index: draft.until == nil ? 0 : 1) { draft.until = $0 == 0 ? nil : draft.anchor.addingTimeInterval(86400) }
    form.date(draft.until ?? start) { draft.until = Calendar.current.dateInterval(of: .day, for: $0)?.end }
    form.button("Save", primary: true) { [weak self] in
      if draft.unit != "year" { draft.calendar = nil }
      if draft.unit == "weekdays" { draft.interval = 1 }
      guard draft.days != 0, draft.until.map({ $0 > draft.anchor }) ?? true else { self?.form.label("Check dates and selected days."); return }
      draft.index = 0
      draft.cursor = draft.anchor
      if apply(draft) { self?.close() }
    }
    if rule != nil { form.button("Stop repeating") { [weak self] in if apply(nil) { self?.close() } } }
    form.button("Cancel") { [weak self] in self?.close() }
  }
  required init?(coder: NSCoder) { nil }
}

final class BatchBar: TaskForm {
  init(w: TaskList) {
    super.init()
    #if os(macOS)
    orientation = .horizontal
    alignment = .centerY
    wantsLayer = true
    layer?.backgroundColor = HaruColors.surfacePopover.cgColor
    layer?.cornerRadius = HaruMetrics.popoverCornerRadius
    #else
    axis = .horizontal
    alignment = .center
    backgroundColor = HaruColors.surfacePopover
    #endif
    distribution = .fillEqually
    func action(_ name: String, _ symbol: String, _ run: @escaping () -> Void) {
      #if os(macOS)
      addArrangedSubview(DesktopButton(symbol, label: name, action: run))
      #else
      let button = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: symbol)) { _ in run() })
      button.accessibilityLabel = name
      addArrangedSubview(button)
      #endif
    }
    action("Select all", "checkmark.circle") { w.selectAll(w.displayedRows) }
    action("Complete or reopen", "checkmark") {
      let rows = w.selectedTasks()
      if rows.contains(where: { $0.completed != nil || $0.canceled != nil }) { w.bulkReopen(rows) }
      else { w.change(rows, "complete") }
    }
    action("Schedule", "calendar") { w.present(.schedule, w.selectedTasks()) }
    action("Priority", "flag") { w.present(.priority, w.selectedTasks()) }
    action("Labels", "tag") { w.present(.tag, w.selectedTasks()) }
    action("Move", "folder") { w.present(.move, w.selectedTasks()) }
    action("Trash", "trash") { w.change(w.selectedTasks(), "trash") }
    action("Clear selection", "xmark") { w.endSelection() }
  }
  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { fatalError("Programmatic selection bar") }
  #endif
}

#if os(iOS)
extension TaskList {
  func taskMenu(for row: Todo) -> UIMenu {
    var items = [UIMenuElement]()
    if let identifier = catalog.identifier(for: row) {
      items.append(UIAction(title: "Copy identifier") { _ in UIPasteboard.general.string = identifier })
    }
    items.append(UIAction(title: "Copy link") { _ in UIPasteboard.general.url = Kind.tasks.entityURL(row.id) })
    for tool in [TaskTool.rename, .child, .status, .priority, .schedule, .move, .tag, .related, .require, .parent, .graph, .history, .github] {
      items.append(UIAction(title: tool.rawValue) { [weak self] _ in self?.present(tool, [row]) })
    }
    items.append(UIAction(title: "Move to Trash", attributes: .destructive) { [weak self] _ in self?.change([row], "trash") })
    return UIMenu(children: items)
  }
}
#endif
#endif
