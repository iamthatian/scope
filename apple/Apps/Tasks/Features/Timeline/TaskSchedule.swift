#if TASKS
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension TaskList {
  var scheduleScope: String { viewPlaceKey }
  var scheduleGrouping: String {
    get {
      if let saved = timelineGroup { return saved }
      return group.isEmpty ? "List" : "None"
    }
    set { timelineGroup = newValue }
  }
  var scheduleRows: [Todo] {
    matchingRows.filter { !$0.trashed && $0.canceled == nil &&
      ($0.completed == nil || timelineCompleted || recentlyCompleted.contains($0.id)) }
  }

  func editSchedule(_ rows: [Todo], edge: ScheduleEdit.Edge, days: Int) {
    guard days != 0, !rows.isEmpty, !Privacy.shared.locked else { return }
    let current = tasksByID
    guard rows.allSatisfy({ current[$0.id]?.revision == $0.revision && !$0.trashed }) else {
      error = String(localized: "A task changed during the drag. Please try again.")
      return
    }
    if !change(rows, "schedule", .interval(.init(edge: edge, days: days))) { reload() }
  }
}

extension TaskList {
  func timelineMarks() -> [ScheduleMark] {
    let lists = Dictionary(uniqueKeysWithValues: catalog.groups(.project).map { ($0.id, $0) })
    return scheduleRows.flatMap { marks($0, list: lists[$0.collectionID ?? ""], grouping: scheduleGrouping) } + habitScheduleMarks()
  }
  private func marks(_ row: Todo, list: CollectionRecord?, grouping: String) -> [ScheduleMark] {
    guard let date = row.taskDate else { return [] }
    let id = row.id.uuidString
    let heading: String
    let group: String
    switch grouping {
    case "List":
      heading = list?.name ?? String(localized: "Inbox")
      group = list?.id ?? "inbox"
    case "Section":
      heading = row.section ?? String(localized: "No section")
      group = heading
    case "Status":
      let stage = self.stage(row)
      heading = stage.name
      group = stage.id
    case "Priority":
      heading = String(localized: "Priority \(row.priority ?? 0)")
      group = heading
    default: heading = ""; group = ""
    }
    let tint = timelineColors && list?.color != nil ? list?.listTintColor ?? HaruColors.statusNeutral : HaruColors.statusNeutral
    let result = [ScheduleMark(id: id, title: row.name, start: date.start, last: date.last,
      kind: date.end == nil ? .deadline : .work, task: row, group: group, heading: heading, tint: tint)]
    return result
  }
}


#if os(macOS)
final class TaskCompletionButton: NSButton {
  private let w: TaskList
  private let id: UUID
  private var panel: BoardPanel?
  init(w: TaskList, row: Todo, size: CGFloat = 14) {
    self.w = w
    id = row.id
    super.init(frame: .zero)
    let state = w.statePresentation(for: row)
    image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: state.accessibilityLabel)?
      .withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    isBordered = false
    contentTintColor = state.tint
    target = self
    action = #selector(performToggle)
    isEnabled = !row.trashed && !w.isReadOnly(row.id)
    setAccessibilityLabel(state.accessibilityLabel)
  }
  required init?(coder: NSCoder) { nil }
  @objc private func performToggle() {
    guard let row = w.item(id), !Privacy.shared.locked else { return }
    if w.statePresentation(for: row).isWorkflow {
      panel = BoardCommands(w: w, row: row).editor(.status)
      panel?.show(from: self, rect: bounds)
    } else { w.toggle(row) }
  }
}
#else
final class TaskCompletionButton: UIButton {
  init(w: TaskList, row: Todo, size: CGFloat = 14) {
    super.init(frame: .zero)
    let state = w.statePresentation(for: row)
    setImage(UIImage(systemName: state.symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size)), for: .normal)
    tintColor = state.tint
    accessibilityLabel = state.accessibilityLabel
    isEnabled = !row.trashed && !w.isReadOnly(row.id)
    addAction(UIAction { _ in
      guard let current = w.item(row.id), !Privacy.shared.locked else { return }
      if state.isWorkflow { w.present(.status, [current]) } else { w.toggle(current) }
    }, for: .touchUpInside)
  }
  required init?(coder: NSCoder) { nil }
}

final class ScheduleArrangement: TaskFormController {
  init(w: TaskList) {
    super.init(nibName: nil, bundle: nil)
    form.label("Unscheduled", heading: true)
    var selected = Set<UUID>()
    let tasks = w.scheduleRows.filter { $0.scheduledStart == nil && $0.completed == nil }
    let results = TaskForm()
    func update(_ query: String) {
      results.clear()
      for task in tasks where query.isEmpty || task.name.localizedStandardContains(query) {
        results.button(task.name, selected.contains(task.id) ? "checkmark.circle" : "circle") {
          selected.formSymmetricDifference([task.id])
          update(query)
        }
      }
    }
    form.text("Search tasks", changed: update)
    form.button("Due date", "calendar") { [weak self] in
      let rows = tasks.filter { selected.contains($0.id) }
      if !rows.isEmpty { self?.close(); w.present(.schedule, rows) }
    }
    form.append(results)
    update("")
  }
  required init?(coder: NSCoder) { nil }
}
#endif
#endif
