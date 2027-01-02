#if TASKS
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class TaskComposerView: TaskFormController {
  private let w: TaskList
  private let coordinator: TaskComposerCoordinator
  private var field: TaskTitleField?
  private var editor = DraftEditor()
  private var focusObservation: AnyCancellable?
  #if os(macOS)
  private var panel: BoardPanel?
  private var submitObservation: AnyCancellable?
  #endif
  private var subscription: AnyCancellable?

  init(w: TaskList, coordinator: TaskComposerCoordinator) {
    self.w = w
    self.coordinator = coordinator
    super.init(nibName: nil, bundle: nil)
    #if os(iOS)
    isModalInPresentation = true
    #endif
  }
  required init?(coder: NSCoder) { nil }

  override func loadView() {
    super.loadView()
    #if os(macOS)
    preferredContentSize = CGSize(width: 560, height: 248)
    #endif
    render()
    focusObservation = coordinator.$focusTitleNonce.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self, let field = self.field else { return }
      #if os(macOS)
      self.view.window?.makeFirstResponder(field.field)
      #else
      field.field.becomeFirstResponder()
      #endif
    }
    subscription = coordinator.$pendingDiscardPrompt.removeDuplicates().dropFirst()
      .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.render() }
  }
  #if os(macOS)
  override func viewDidAppear() {
    super.viewDidAppear()
    if let field { view.window?.makeFirstResponder(field.field) }
  }
  override func cancelOperation(_ sender: Any?) { cancelDraft() }
  #else
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    field?.field.becomeFirstResponder()
  }
  #endif

  private func cancelDraft() {
    coordinator.requestDismiss()
    if !coordinator.isPresented && coordinator.pendingDiscardPrompt == nil { close() }
  }

  private func render() {
    form.clear()
    let c = coordinator, w = self.w
    if let prompt = c.pendingDiscardPrompt {
      form.label(prompt.title, heading: true)
      form.label(prompt.message)
      if case .replaceRetainedDraft(let context, _) = prompt {
        form.button("Continue draft", primary: true) { c.resumeRetainedDraft(in: w) }
        form.button("Replace draft") { c.confirmReplaceRetainedDraft(with: context, in: w) }
      } else {
        if prompt == .dismissWithChanges {
          form.button("Save draft", primary: true) { [weak self] in c.confirmSaveDraftAndDismiss(); self?.close() }
        }
        form.button("Discard") { [weak self] in c.confirmDiscardDraft(); self?.close() }
      }
      form.button("Cancel") { [weak self] in c.cancelDiscardPrompt(); if !c.isPresented { self?.close() } }
      return
    }
    let habit = c.draft.habitGoal != nil
    #if os(macOS)
    preferredContentSize = CGSize(width: 560, height: habit ? 470 : 248)
    #endif
    let title = TaskTitleField(value: c.draft.title, placeholder: habit ? "Habit name" : "What needs to be done?", size: 18) { c.draft.title = $0 }
    let completion = TaskCompletionController()
    completion.configure(library: w, enableDuplicates: true) { c.prepareCompletionAction($0, in: w) }
    if !habit { title.completion = completion }
    title.submit = { [weak self] in self?.save(false) }
    field = title
    form.append(title, height: 38)
    let writing = DraftWritingView(w: w, editor: editor, text: c.draft.description,
      media: c.draft.media, files: c.draft.files, placeholder: String(localized: "Description")) { text, media, files in
        c.draft.description = text
        c.draft.media = media
        c.draft.files = files
      }
    form.append(writing)
    writing.heightAnchor.constraint(greaterThanOrEqualToConstant: 66).isActive = true
    #if os(macOS)
    editor.owner.view.submitDraft = { [weak self] in self?.save(false) }
    if !habit {
      form.append(toolbar(), height: 34)
      if let error = c.validationError ?? c.revalidationNotice { form.label(error) }
      return
    }
    #else
    form.append(DraftPaperclip(w: w, editor: editor), height: 38)
    #endif
    let destinations = w.destinationOptions(recent: c.recentProjectIDs)
    form.choice("List", destinations.map(\.title), index: destinations.firstIndex { $0.id == (c.effectiveProjectID ?? "__inbox__") } ?? 0) { [weak self] index in
      let id = destinations[index].id
      c.selectDestination(id == "__inbox__" ? nil : id, in: w)
      self?.render()
    }
    if let goal = c.draft.habitGoal {
      habitControls(goal)
    } else {
      let stages = (w.catalog.effectiveWorkflowStages(for: c.effectiveProjectID) ?? []).filter { $0.category != "done" && $0.category != "canceled" }
      if !stages.isEmpty { form.choice("Status", stages.map(\.name), index: stages.firstIndex { $0.id == c.effectiveStatusID } ?? 0) { index in
        c.setStatus(stages[index], defaultStageID: stages.first(where: { $0.category == "ready" })?.id ?? stages.first?.id ?? "ready")
      } }
      form.choice("Priority", TaskPriorityGlyph.allCases.map(\.title), index: c.effectivePriority ?? 0) { c.setPriority($0 == 0 ? nil : $0) }
      form.button(c.effectiveTaskDate?.label ?? "Due date", "calendar") { [weak self] in
        self?.form.clear()
        self?.form.append(TaskDateEditor(c.effectiveTaskDate) { [weak self] in c.setTaskDate($0); self?.render() })
        self?.form.button("Back") { [weak self] in self?.render() }
      }
    }
    form.button(habit ? "Add habit" : "Add task", primary: true) { [weak self] in self?.save(false) }
    form.button("Cancel") { [weak self] in self?.cancelDraft() }
    if !habit {
      form.button("Add and continue", "plus") { [weak self] in self?.save(true) }
      form.button("More properties", "ellipsis") { [weak self] in self?.properties() }
    }
    if let error = c.validationError ?? c.revalidationNotice { form.label(error) }
  }

  private func habitControls(_ goal: HabitGoal) {
    let c = coordinator
    form.date(HabitGoal.localDate(goal.from) ?? Date()) { c.draft.habitGoal?.from = HabitGoal.dayKey($0) }
    let schedules: [HabitGoal.Schedule] = [.daily, .weekdays, .weekly]
    form.choice("Schedule", ["Daily", "Specific days", "Weekly goal"], index: schedules.firstIndex(of: goal.schedule) ?? 0) { [weak self] i in
      c.draft.habitGoal?.schedule = schedules[i]
      c.draft.habitGoal?.weekdays = i == 1 ? [Calendar.current.component(.weekday, from: .now)] : []
      self?.render()
    }
    if goal.schedule == .weekdays {
      for day in 1...7 {
        let selected = goal.weekdays.contains(day)
        form.button(Calendar.current.weekdaySymbols[day - 1], selected ? "checkmark.circle.fill" : "circle") { [weak self] in
          if selected && goal.weekdays.count > 1 { c.draft.habitGoal?.weekdays.removeAll { $0 == day } }
          else if !selected { c.draft.habitGoal?.weekdays.append(day) }
          self?.render()
        }
      }
    }
    form.text("Target", value: String(goal.target)) { c.draft.habitGoal?.target = max(1, Int($0) ?? 1) }
    form.choice("Unit", ["Check-ins", "Minutes"], index: goal.unit == .count ? 0 : 1) { c.draft.habitGoal?.unit = $0 == 0 ? .count : .minutes }
    form.label("Reminder")
    let start = Calendar.current.startOfDay(for: .now)
    form.date(start.addingTimeInterval(Double(c.draft.habitReminder ?? 540) * 60)) { date in
      c.draft.habitReminder = Calendar.current.component(.hour, from: date) * 60 + Calendar.current.component(.minute, from: date)
    }
    form.button("No reminder") { c.draft.habitReminder = nil }
  }

  #if os(macOS)
  private func toolbar() -> NSStackView {
    let bar = NSStackView()
    bar.orientation = .horizontal
    bar.spacing = 8
    let c = coordinator, w = self.w
    let project = c.effectiveProjectID.flatMap(w.catalog.activeGroup)
    let destination = BoardButton(project?.name ?? "Inbox", symbol: project?.listIconName ?? "tray") {}
    destination.contentTintColor = project?.listTintColor ?? HaruColors.textSecondary
    destination.click = { [weak self, weak destination] in
      guard let self, let destination else { return }
      let actions = w.destinationOptions(recent: c.recentProjectIDs).map { option in
        BoardAction(option.title, option.systemImage, symbolTint: option.color,
          selected: option.id == (c.effectiveProjectID ?? "__inbox__")) { [weak self] in
          c.selectDestination(option.id == "__inbox__" ? nil : option.id, in: w)
          self?.render()
        }
      }
      self.panel = BoardPanel(actions: actions, width: HaruMetrics.Menu.width, search: "Search lists…")
      self.panel?.show(from: destination, rect: destination.bounds)
    }
    bar.addArrangedSubview(destination)
    bar.addArrangedSubview(DraftPaperclip(w: w, editor: editor))
    let date = BoardButton(c.effectiveTaskDate?.label ?? "Due date", symbol: "calendar") {}
    date.click = { [weak self, weak date] in
      guard let self, let date else { return }
      self.panel = BoardPanel(date: c.effectiveTaskDate) { [weak self] in c.setTaskDate($0); self?.render() }
      self.panel?.show(from: date, rect: date.bounds)
    }
    bar.addArrangedSubview(date)
    let priority = DesktopButton("flag", label: "Priority", tint: TaskPriorityGlyph(priority: c.effectivePriority).color) {}
    priority.run = { [weak self, weak priority] in
      guard let self, let priority else { return }
      let actions = TaskPriorityGlyph.allCases.map { glyph in
        BoardAction(glyph.title, selected: glyph.rawValue == (c.effectivePriority ?? 0), glyph: glyph) { [weak self] in
          c.setPriority(glyph == .none ? nil : glyph.rawValue)
          self?.render()
        }
      }
      self.panel = BoardPanel(actions: actions, width: HaruMetrics.Menu.compactWidth)
      self.panel?.show(from: priority, rect: priority.bounds)
    }
    bar.addArrangedSubview(priority)
    bar.addArrangedSubview(DesktopButton("plus", label: "More properties") { [weak self] in self?.properties() })
    bar.addArrangedSubview(NSView())
    bar.addArrangedSubview(DesktopButton("xmark", label: "Cancel") { [weak self] in self?.cancelDraft() })
    let submit = DesktopButton("arrow.up.circle.fill", label: "Create task", tint: Kind.tasks.tint) { [weak self] in
      self?.save(NSApp.currentEvent?.modifierFlags.contains(.shift) == true)
    }
    submit.image = submit.image?.withSymbolConfiguration(.init(pointSize: 22, weight: .regular))
    submit.keyEquivalent = "\r"
    submit.keyEquivalentModifierMask = [.command]
    submitObservation = c.$draft.map { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
      .removeDuplicates().sink { [weak submit] valid in submit?.isEnabled = valid }
    bar.addArrangedSubview(submit)
    return bar
  }
  #endif

  private func properties() {
    form.clear()
    let c = coordinator
    #if os(macOS)
    preferredContentSize = CGSize(width: 560, height: 480)
    #endif
    let stages = (w.catalog.effectiveWorkflowStages(for: c.effectiveProjectID) ?? []).filter { $0.category != "done" && $0.category != "canceled" }
    if !stages.isEmpty {
      form.choice("Status", stages.map(\.name), index: stages.firstIndex { $0.id == c.effectiveStatusID } ?? 0) { i in
        c.setStatus(stages[i], defaultStageID: stages.first { $0.category == "ready" }?.id ?? stages[0].id)
      }
    }
    form.button("Back", "chevron.left") { [weak self] in self?.render() }
    form.text("Estimate in minutes", value: c.effectiveDuration.map(String.init) ?? "") { c.setDuration(Int($0)) }
    form.text("Add subtask", value: c.pendingSubtaskText) { c.pendingSubtaskText = $0 }
    form.label("Reminder")
    form.date(c.effectiveReminder ?? Date()) { c.setReminder($0) }
    form.button("Clear reminder") { c.setReminder(nil) }
    let parents = w.items.filter { !$0.trashed && $0.completed == nil && $0.canceled == nil }
    form.choice("Parent", ["No parent"] + parents.map(\.name),
      index: (parents.firstIndex { $0.id.uuidString == c.effectiveParentID } ?? -1) + 1) { c.setParent($0 == 0 ? nil : parents[$0 - 1]) }
    let units = ["day", "week", "month", "year"]
    form.choice("Repeat", ["Never", "Daily", "Weekly", "Monthly", "Yearly"], index: (units.firstIndex(of: c.effectiveRecurrence?.unit ?? "") ?? -1) + 1) { index in
      let date = c.effectiveTaskDate?.start ?? Date()
      var rule = RepeatRule(anchor: date, cursor: date)
      if index > 0 { rule.unit = units[index - 1] }
      c.setRecurrence(index == 0 ? nil : rule)
    }
    for label in w.catalog.labels() {
      form.button(label.name, c.effectiveTagIDs.contains(label.id) ? "checkmark" : "tag") { [weak self] in
        c.toggleTag(label.id); self?.properties()
      }
    }
  }

  private func save(_ more: Bool) {
    guard coordinator.submit(in: w, continueAdding: more) else {
      form.label(coordinator.validationError ?? w.error ?? "Check the task details.")
      return
    }
    if more { editor = DraftEditor(); render() } else { close() }
  }
}
#endif
