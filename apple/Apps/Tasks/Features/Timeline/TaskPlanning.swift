#if TASKS
import Combine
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
    form.label(String(localized: "Repeat"), heading: true)
    form.date(start) { draft.anchor = $0 }
    let units = ["day", "week", "weekdays", "month", "lastWeekday", "year"]
    let unitOptions = [
      String(localized: "Daily"), String(localized: "Weekly"),
      String(localized: "Selected weekdays"), String(localized: "Monthly"),
      String(localized: "Last weekday"), String(localized: "Yearly"),
    ]
    form.choice(
      String(localized: "Frequency"), unitOptions,
      index: units.firstIndex(of: draft.unit) ?? 0
    ) { draft.unit = units[$0] }
    form.text(String(localized: "Interval"), value: String(draft.interval)) {
      draft.interval = min(999, max(1, Int($0) ?? 1))
    }
    form.label(String(localized: "Selected weekdays"))
    for (i, name) in Calendar.current.weekdaySymbols.enumerated() {
      let bit = 1 << i
      let off = String(localized: "\(name) · Off")
      let on = String(localized: "\(name) · On")
      form.choice(name, [off, on], index: draft.days & bit == 0 ? 0 : 1) { index in
        if index == 1 { draft.days |= bit } else { draft.days &= ~bit }
      }
    }
    form.choice(
      String(localized: "Count from"),
      [String(localized: "Scheduled date"), String(localized: "Completion")],
      index: draft.after ? 1 : 0
    ) { draft.after = $0 == 1 }
    form.choice(
      String(localized: "Checklist"),
      [String(localized: "Keep checklist"), String(localized: "Reset checklist")],
      index: draft.reset ? 1 : 0
    ) { draft.reset = $0 == 1 }
    form.text(String(localized: "Occurrence limit"), value: draft.limit.map(String.init) ?? "") {
      draft.limit = Int($0).map { max(1, $0) }
    }
    form.choice(
      String(localized: "End"),
      [String(localized: "No end"), String(localized: "End on date")],
      index: draft.until == nil ? 0 : 1
    ) { draft.until = $0 == 0 ? nil : draft.anchor.addingTimeInterval(86400) }
    form.date(draft.until ?? start) {
      draft.until = Calendar.current.dateInterval(of: .day, for: $0)?.end
    }
    form.button(String(localized: "Save"), primary: true) { [weak self] in
      if draft.unit != "year" { draft.calendar = nil }
      if draft.unit == "weekdays" { draft.interval = 1 }
      guard draft.days != 0, draft.until.map({ $0 > draft.anchor }) ?? true else {
        self?.form.label(String(localized: "Check dates and selected days."))
        return
      }
      draft.index = 0
      draft.cursor = draft.anchor
      if apply(draft) { self?.close() }
    }
    if rule != nil {
      form.button(String(localized: "Stop repeating")) { [weak self] in
        if apply(nil) { self?.close() }
      }
    }
    form.button(String(localized: "Cancel")) { [weak self] in self?.close() }
  }
  required init?(coder: NSCoder) { nil }
}

final class BatchBar: TaskForm {
  private struct Command {
    let title: String
    let symbol: String?
    let destructive: Bool
    let action: () -> Void
  }

  private let w: TaskList
  private var subscription: AnyCancellable?

  init(w: TaskList) {
    self.w = w
    super.init()
    #if os(macOS)
      orientation = .horizontal
      alignment = .centerY
      spacing = 2
      wantsLayer = true
      layer?.backgroundColor = HaruColors.surfacePopover.cgColor
      layer?.cornerRadius = HaruMetrics.popoverCornerRadius
      detachesHiddenViews = true
    #else
      axis = .horizontal
      alignment = .center
      spacing = 2
      backgroundColor = HaruColors.surfacePopover
      layer.cornerRadius = 14
      layer.cornerCurve = .continuous
    #endif
    distribution = .fill
    refresh()
    subscription = w.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] in self?.refresh() }
  }
  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { fatalError("Programmatic selection bar") }
  #endif

  private func refresh() {
    clear()
    let w = self.w
    let visibleRows = w.visible
    let visibleIDs = Set(visibleRows.map(\.id))
    let rows = w.selectedTasks()
    guard !rows.isEmpty else { return }
    let hiddenCount = rows.filter { !visibleIDs.contains($0.id) }.count
    let visibleCount = rows.count - hiddenCount
    let allSelected = !visibleRows.isEmpty && visibleCount == visibleRows.count
    let hasActive = rows.contains { $0.completed == nil && $0.canceled == nil }
    let hasClosed = rows.contains { $0.completed != nil || $0.canceled != nil }
    let canSelectSubtree = w.hasUnselectedDescendants(in: rows)

    let countText =
      hiddenCount > 0
      ? String(localized: "\(rows.count) selected · \(hiddenCount) hidden")
      : String(localized: "\(rows.count) selected")
    addArrangedSubview(makeCountLabel(countText))

    addArrangedSubview(
      makeButton(
        allSelected ? String(localized: "Deselect all") : String(localized: "Select all"),
        "checkmark.circle", tint: HaruColors.textPrimary
      ) {
        if allSelected { w.endSelection() } else { w.selectAll(visibleRows) }
      })

    if hasActive {
      addArrangedSubview(
        makeButton(
          String(localized: "Complete selected tasks"), "checkmark.circle", tint: Kind.tasks.tint
        ) {
          w.bulkComplete(rows)
        })
    } else if hasClosed {
      addArrangedSubview(
        makeButton(
          String(localized: "Reopen selected tasks"), "arrow.uturn.backward.circle", tint: Kind.tasks.tint
        ) {
          w.bulkReopen(rows)
        })
    }

    if canSelectSubtree {
      addArrangedSubview(
        makeButton(
          String(localized: "Select parent and all descendants"), "checklist", tint: HaruColors.textPrimary
        ) {
          w.selectSubtree(of: rows)
        })
    }

    addArrangedSubview(
      makeButton(String(localized: "Schedule selected tasks"), "calendar", tint: HaruColors.textPrimary) {
        w.present(.schedule, rows)
      })
    addArrangedSubview(
      makeButton(String(localized: "Priority"), "flag", tint: HaruColors.textPrimary) {
        w.present(.priority, rows)
      })
    addArrangedSubview(
      makeButton(String(localized: "Labels"), "tag", tint: HaruColors.textPrimary) {
        w.present(.tag, rows)
      })
    addArrangedSubview(
      makeButton(
        String(localized: "Move selected tasks to a project"), "folder", tint: HaruColors.textPrimary
      ) {
        w.present(.move, rows)
      })

    let deleteTitle =
      hiddenCount > 0
      ? String(localized: "Delete \(rows.count) tasks (\(hiddenCount) hidden)")
      : String(localized: "Delete")
    addArrangedSubview(
      makeButton(deleteTitle, "trash", tint: HaruColors.destructive) {
        let preview = TaskRestructurePreview.delete(rows: rows, hiddenCount: hiddenCount)
        TaskConfirmation.confirm(
          title: preview.title, message: preview.message, confirm: preview.confirm,
          destructive: true, host: self
        ) {
          let current = rows.compactMap { w.item($0.id) }.filter { !$0.trashed }
          if !current.isEmpty { w.change(current, "trash") }
        }
      })

    let overflow = overflowCommands(
      rows: rows, visibleRows: visibleRows, hiddenCount: hiddenCount,
      allSelected: allSelected, hasActive: hasActive, hasClosed: hasClosed,
      canSelectSubtree: canSelectSubtree
    )
    addArrangedSubview(makeOverflowButton(overflow))

    addArrangedSubview(
      makeButton(String(localized: "Clear selection"), "xmark", tint: HaruColors.textSecondary) {
        w.endSelection()
      })
  }

  private func overflowCommands(
    rows: [Todo], visibleRows: [Todo], hiddenCount: Int, allSelected: Bool,
    hasActive: Bool, hasClosed: Bool, canSelectSubtree: Bool
  ) -> [Command] {
    var commands = [Command]()
    let w = self.w
    let stages = w.availableStages(for: rows)
    if !stages.isEmpty {
      commands.append(
        Command(title: String(localized: "Workflow stage"), symbol: nil, destructive: false) {})
      for stage in stages {
        commands.append(
          Command(title: stage.name, symbol: stage.symbol, destructive: false) {
            w.change(rows, "stage", .stage(stage))
          })
      }
    }
    commands.append(
      Command(
        title: String(localized: "Add dependency…"), symbol: "arrow.triangle.branch", destructive: false
      ) {
        w.present(.require, rows)
      })
    commands.append(
      Command(
        title: allSelected ? String(localized: "Deselect all") : String(localized: "Select all"),
        symbol: "checkmark.square", destructive: false
      ) {
        if allSelected { w.endSelection() } else { w.selectAll(visibleRows) }
      })
    if canSelectSubtree {
      commands.append(
        Command(title: String(localized: "Select subtree"), symbol: "checklist", destructive: false) {
          w.selectSubtree(of: rows)
        })
    }
    commands.append(
      Command(
        title: String(localized: "Invert selection"), symbol: "arrow.triangle.2.circlepath",
        destructive: false
      ) {
        w.invertSelection(visibleRows)
      })
    if hasClosed && hasActive {
      commands.append(
        Command(title: String(localized: "Reopen"), symbol: "arrow.uturn.backward", destructive: false) {
          w.bulkReopen(rows)
        })
    }
    commands.append(
      Command(title: String(localized: "Duplicate"), symbol: "plus.square.on.square", destructive: false) {
        w.duplicateSelected(rows)
      })
    commands.append(
      Command(title: String(localized: "Copy task links"), symbol: "link", destructive: false) {
        w.copyLinks(rows)
      })
    let cancelTitle =
      hiddenCount > 0
      ? String(localized: "Cancel \(rows.count) tasks (\(hiddenCount) hidden)")
      : String(localized: "Cancel tasks")
    commands.append(
      Command(title: cancelTitle, symbol: "xmark.circle", destructive: false) {
        w.change(rows, "cancel")
      })
    return commands
  }

  private func makeCountLabel(_ text: String) -> PlatformView {
    #if os(macOS)
      let label = NSTextField(labelWithString: text)
      label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
      label.textColor = Kind.tasks.tint
      label.setContentHuggingPriority(.required, for: .horizontal)
      label.setContentCompressionResistancePriority(.required, for: .horizontal)
      label.setAccessibilityLabel(text)
      return label
    #else
      let label = UILabel()
      label.text = text
      label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
      label.textColor = Kind.tasks.tint
      label.adjustsFontForContentSizeCategory = true
      label.setContentHuggingPriority(.required, for: .horizontal)
      label.setContentCompressionResistancePriority(.required, for: .horizontal)
      label.accessibilityLabel = text
      return label
    #endif
  }

  private func makeButton(
    _ label: String, _ symbol: String, tint: PlatformColor, action: @escaping () -> Void
  ) -> PlatformView {
    #if os(macOS)
      return DesktopButton(symbol, label: label, tint: tint, action: action)
    #else
      let button = UIButton(
        type: .system,
        primaryAction: UIAction(image: UIImage(systemName: symbol)) { _ in action() })
      button.tintColor = tint
      button.accessibilityLabel = label
      return button
    #endif
  }

  private func makeOverflowButton(_ commands: [Command]) -> PlatformView {
    #if os(macOS)
      let button = DesktopButton(
        "ellipsis", label: String(localized: "More actions"), tint: HaruColors.textPrimary
      ) {}
      button.run = { [weak button] in
        button?.presentActions { menu in
          for command in commands {
            menu.add(
              command.title, command.symbol, enabled: command.symbol != nil,
              destructive: command.destructive
            ) {
              command.action()
            }
          }
        }
      }
      return button
    #else
      var items = [UIMenuElement]()
      for command in commands {
        if command.symbol == nil {
          let header = UIAction(title: command.title, attributes: .disabled) { _ in }
          items.append(header)
        } else {
          items.append(
            UIAction(
              title: command.title,
              image: command.symbol.flatMap { UIImage(systemName: $0) },
              attributes: command.destructive ? [.destructive] : []
            ) { _ in
              command.action()
            })
        }
      }
      let button = UIButton(type: .system)
      button.setImage(UIImage(systemName: "ellipsis"), for: .normal)
      button.tintColor = HaruColors.textPrimary
      button.accessibilityLabel = String(localized: "More actions")
      button.showsMenuAsPrimaryAction = true
      button.menu = UIMenu(children: items)
      return button
    #endif
  }
}

#if os(iOS)
extension TaskList {
  func taskMenu(for row: Todo) -> UIMenu {
    var items = [UIMenuElement]()
    func action(
      _ title: String, _ symbol: String? = nil, destructive: Bool = false,
      _ run: @escaping () -> Void
    ) -> UIAction {
      UIAction(
        title: title,
        image: symbol.flatMap { UIImage(systemName: $0) },
        attributes: destructive ? [.destructive] : []
      ) { _ in
        run()
      }
    }
    if let identifier = catalog.identifier(for: row) {
      items.append(
        action(String(localized: "Copy identifier"), "number") {
          UIPasteboard.general.string = identifier
        })
    }
    items.append(
      action(String(localized: "Copy link"), "link") {
        UIPasteboard.general.url = Kind.tasks.entityURL(row.id)
      })
    let closed = row.completed != nil || row.canceled != nil
    var tools: [TaskTool] = [
      .rename, .child, .status, .priority, .schedule, .reminder, .move, .tag, .related, .require,
      .blocks, .parent, .parentOf, .github, .graph, .history, .preview,
    ]
    if row.dependencies?.isEmpty == false { tools.insert(.release, at: 7) }
    if !closed { tools += [.merge, .checklist, .promote] }
    for tool in tools {
      let title = tool.title
      let enabled = tool != .child || canAddSubtask(to: row.id)
      let item = action(title, "circle") { [weak self] in self?.present(tool, [row]) }
      if !enabled { item.attributes = .disabled }
      items.append(item)
    }
    items.append(
      action(String(localized: "Duplicate"), "plus.square.on.square") { [weak self] in
        self?.duplicate(row)
      })
    items.append(action(String(localized: "Copy title"), "textformat") { [weak self] in
      self?.copyTitles([row])
    })
    items.append(action(String(localized: "Copy as Markdown"), "text.badge.checkmark") { [weak self] in
      self?.copyMarkdown([row])
    })
    items.append(action(String(localized: "Copy ID"), "number") { [weak self] in
      self?.copyIDs([row])
    })
    if row.parentID != nil {
      items.append(action(String(localized: "Remove parent"), "minus.circle") { [weak self] in
        self?.change([row], "parent")
      })
    }
    if row.canceled != nil {
      items.append(action(String(localized: "Reopen"), "arrow.uturn.backward") { [weak self] in
        self?.change([row], "restore")
      })
    } else if row.completed == nil {
      items.append(action(String(localized: "Cancel task"), "xmark.circle") { [weak self] in
        self?.change([row], "cancel")
      })
    }
    items.append(
      action(String(localized: "Move to Trash"), "trash", destructive: true) { [weak self] in
        self?.change([row], "trash")
      })
    return UIMenu(children: items)
  }
}
#endif
#endif
