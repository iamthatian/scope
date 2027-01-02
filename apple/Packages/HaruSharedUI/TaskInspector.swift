#if TASKS
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class TaskPropertiesInspector: TaskFormController {
  private let w: TaskList
  private let id: UUID
  private var changes: AnyCancellable?
  #if os(macOS)
  private var panel: BoardPanel?
  #endif
  init(w: TaskList, row: Todo) {
    self.w = w
    id = row.id
    super.init(nibName: nil, bundle: nil)
    refresh()
    changes = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
  }
  required init?(coder: NSCoder) { nil }
  private var previous: Todo?
  private func refresh() {
    guard let row = w.item(id), previous?.revision != row.revision else { return }
    previous = row
    form.clear()
    let w = self.w
    let editable = !row.trashed && !w.isReadOnly(row.id)
    func property(_ label: String, _ icon: String, _ value: String, _ key: TaskLinePriority, _ tool: TaskTool?) {
      let title = label + "     " + value
      guard editable else { form.label(title); return }
      #if os(macOS)
      let button = BoardButton(title, symbol: icon) {}
      button.font = HaruTypography.propertyLabel
      button.contentTintColor = HaruColors.textPrimary
      button.haruTip = w.propertyPreview(key, for: row)
      button.click = { [weak self, weak button] in
        guard let self, let button else { return }
        self.panel = BoardCommands(w: w, row: row).editor(key)
        self.panel?.show(from: button, rect: button.bounds)
      }
      form.append(button, height: HaruMetrics.TaskDetail.rowHeight)
      #else
      if let tool { form.button(title, icon) { [weak self] in self?.close(); w.present(tool, [row]) } }
      else { form.label(title) }
      #endif
    }
    let stage = w.stage(row)
    property("Status", stage.symbol, stage.name, .status, .status)
    property("Priority", "flag", TaskPriorityGlyph(priority: row.priority).title, .priority, .priority)
    property("List", "folder", row.collectionID.map(w.catalog.label) ?? "Inbox", .project, .move)
    property("Due date", "calendar", row.taskDate?.label ?? "None", .date, .schedule)
    let labels = (row.tagIDs ?? []).map(w.catalog.label)
    property("Labels", "tag", labels.isEmpty ? "None" : labels.joined(separator: ", "), .labels, .tag)
    #if os(macOS)
    property("Estimate", "clock", row.estimate.map(formatTaskDuration) ?? "None", .estimate, nil)
    property("Effort", "chart.bar", row.effort.map(String.init) ?? "None", .effort, nil)
    if let milestones = w.project(row)?.milestones, !milestones.isEmpty {
      property("Milestone", "diamond", milestones.first { $0.id == row.milestoneID }?.name ?? "None", .milestone, nil)
    }
    #else
    if editable {
      let estimates = [0, 10, 15, 25, 30, 45, 60, 90, 120]
      form.label("Estimate")
      form.choice("Estimate", estimates.map { $0 == 0 ? "None" : formatTaskDuration($0) },
        index: estimates.firstIndex(of: row.estimate ?? 0) ?? 0) { i in
          if var task = w.item(row.id) { task.estimate = i == 0 ? nil : estimates[i]; w.save(task) }
        }
      let points = [0, 1, 2, 3, 5, 8, 13]
      form.label("Effort")
      form.choice("Effort", points.map { "\($0) pt" }, index: points.firstIndex(of: row.effort ?? 0) ?? 0) { i in
        if var task = w.item(row.id) { task.effort = i == 0 ? nil : points[i]; w.save(task) }
      }
    }
    #endif
    if editable {
      form.button("Reminder   " + (row.reminder?.formatted() ?? "None"), "bell") { w.present(.reminder, [row]) }
      form.button("Repeat   " + (row.recurrence?.unit ?? "Never"), "repeat") { w.repeatTask = row }
      form.button("Start focus", "timer") { w.requestFocus(for: row.id) }
      form.button("Parent task", "arrow.up.left") { w.present(.parent, [row]) }
      form.button("Related tasks", "link") { w.present(.related, [row]) }
      form.button("Blocked by", "hand.raised") { w.present(.require, [row]) }
      form.button("GitHub", "link") { w.present(.github, [row]) }
    }
    for blocker in w.blockingTaskNames(for: row) { form.label(blocker) }
    form.button("Activity", "clock.arrow.circlepath") { w.present(.history, [row]) }
    if let date = row.created { form.label("Created " + date.formatted()) }
    #if os(iOS)
    form.button("Done") { [weak self] in self?.close() }
    #endif
  }
}

final class TaskFocusView: TaskFormController {
  init(w: TaskList, target: UUID? = nil) {
    super.init(nibName: nil, bundle: nil)
    let owner = w.focusOwner
    if owner.hasActiveFocus {
      form.label(owner.activeFocusTask?.name ?? "Focus session", heading: true)
      form.button(owner.focusPausedAt == nil ? "Pause" : "Resume") { owner.toggleFocusPause() }
      form.button("Finish session", primary: true) { [weak self] in owner.finishFocus(); self?.close() }
    } else {
      let id = target ?? w.requestedFocusTask ?? w.prospectiveFocusTarget
      form.label(w.item(id)?.name ?? "Focus", heading: true)
      let modes = TaskList.FocusTimerMode.allCases
      var mode = TaskList.FocusTimerMode.pomodoro
      var minutes = 25
      form.choice("Mode", modes.map(\.title), index: 0) { mode = modes[$0] }
      form.text("Minutes", value: "25") { minutes = max(1, min(1440, Int($0) ?? 25)) }
      form.button("Start focus", "play.fill", primary: true) { [weak self] in
        if w.startFocus(mode: mode, minutes: minutes, target: id) { w.focusRequest = nil; self?.close() }
      }
    }
    form.button("Cancel") { [weak self] in w.focusRequest = nil; self?.close() }
  }
  required init?(coder: NSCoder) { nil }
}
#endif
