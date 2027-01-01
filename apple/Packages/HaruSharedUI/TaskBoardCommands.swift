#if TASKS && os(macOS)
import AppKit

@MainActor struct BoardAction {
  let title: String
  let symbol: String?
  let symbolTint: NSColor?
  let selected: Bool
  var enabled: Bool
  var disabledReason: String?
  let children: [BoardAction]
  let glyph: TaskPriorityGlyph?
  let run: () -> Void

  init(_ title: String, _ symbol: String? = nil, symbolTint: NSColor? = nil,
    selected: Bool = false, enabled: Bool = true, children: [BoardAction] = [],
    glyph: TaskPriorityGlyph? = nil, run: @escaping () -> Void = {}) {
    self.title = title
    self.symbol = symbol
    self.symbolTint = symbolTint
    self.selected = selected
    self.enabled = enabled
    self.children = children
    self.glyph = glyph
    self.run = run
  }
}

@MainActor struct BoardCommands {
  let w: TaskList
  let row: Todo
  var targets: [Todo]? = nil
  private var rows: [Todo] { targets ?? [row] }
  private typealias Action = BoardAction

  private func stages() -> [BoardAction] {
    let current = rows.count == 1 ? w.stage(row).id : nil
    let defaultOpenID = w.defaultActiveStage(for: row).id
    return w.availableStages(for: rows).map { stage in
      let tint: NSColor = if stage.category == "done" {
        boardColor(HaruColors.statusDone)
      } else if stage.category == "canceled" {
        boardColor(HaruColors.statusNeutral)
      } else if stage.id == defaultOpenID && stage.category == "ready" {
        .secondaryLabelColor
      } else {
        boardColor(stage.tint)
      }
      return Action(stage.name, stage.symbol, symbolTint: tint, selected: current == stage.id) {
        if current != stage.id { w.change(rows, "stage", .stage(stage)) }
      }
    }
  }

  private func priorities() -> [BoardAction] {
    [TaskPriorityGlyph.high, .medium, .low, .none].map { glyph in
      let value = glyph.rawValue
      return Action(glyph.title, (row.priority ?? 0) == value ? "checkmark" : nil, glyph: glyph) {
        w.change(rows, "priority", value == 0 ? nil : .number(value))
      }
    }
  }

  private func tags() -> [BoardAction] {
    w.catalog.groups(.tag).map { tag in
      let applied = rows.allSatisfy { w.item($0.id)?.tagIDs?.contains(tag.id) == true }
      return Action(w.catalog.label(tag.id), "tag", symbolTint: TagColor.resolved(tag.color).map(boardColor), selected: applied) {
        w.organize(rows.compactMap { w.item($0.id) }, applied ? "untag" : "tag", name: tag.id)
      }
    }
  }

  func editor(_ key: TaskLinePriority) -> BoardPanel {
    switch key {
    case .status:
      return BoardPanel(
        actions: stages(),
        width: HaruMetrics.Menu.width,
        header: String(localized: "Change status…"),
        showKeyboardHints: true
      )
    case .priority: return BoardPanel(actions: priorities(), width: HaruMetrics.Menu.compactWidth)
    case .date:
      return BoardPanel(date: rows.count == 1 ? row.taskDate : nil) { date in
        w.change(rows, "schedule", date.map(TaskValue.taskDate))
      }
    case .project:
      let items = w.destinationOptions().map { option in
        let id = option.id
        return Action(option.title, option.systemImage, symbolTint: option.color.map(boardColor),
          selected: id == (row.collectionID ?? "__inbox__"),
          enabled: option.isEnabled) {
            if id != (row.collectionID ?? "__inbox__") { w.assign(row, to: id == "__inbox__" ? nil : id) }
          }
      }
      return BoardPanel(actions: items, width: HaruMetrics.Menu.width, search: "Search projects…")
    case .labels:
      let picker = BoardPanel(actions: tags(), width: HaruMetrics.Menu.width, search: "Search labels…")
      picker.reload = { tags() }
      picker.create = { name in
        if let tag = w.createTag(named: name), let current = w.item(row.id) {
          w.organize([current], "tag", name: tag.id)
        }
      }
      return picker
    case .milestone:
      let first = Action("No milestone", row.milestoneID == nil ? "checkmark" : nil) { w.change(rows, "milestone") }
      let choices = (w.project(row)?.milestones ?? []).map { option in
        Action(option.name, row.milestoneID == option.id ? "checkmark" : nil) {
          w.change(rows, "milestone", .project(option.id))
        }
      }
      return BoardPanel(actions: [first] + choices, width: HaruMetrics.Menu.width)
    case .estimate:
      var choices = [10, 15, 25, 30, 45, 60, 90, 120].map { (n: Int) -> Action in
        Action(n == 90 ? "1h 30m" : n >= 60 ? "\(n / 60)h" : "\(n) min", n == row.estimate ? "checkmark" : nil) {
          if var current = w.item(row.id) { current.estimate = n; w.save(current) }
        }
      }
      if row.estimate != nil {
        choices.append(Action("Clear estimate") {
          if var current = w.item(row.id) { current.estimate = nil; w.save(current) }
        })
      }
      return BoardPanel(actions: choices, width: HaruMetrics.Menu.compactWidth)
    case .effort:
      let scale = w.effectiveScale(for: row) == "Fibonacci" ? [0, 1, 2, 3, 5, 8, 13] : [0, 1, 2, 3, 4, 5]
      return BoardPanel(actions: scale.map { points in
        Action(points == 0 ? "Clear effort" : "\(points) pt", points == (row.effort ?? 0) ? "checkmark" : nil) {
          if var current = w.item(row.id) { current.effort = points == 0 ? nil : points; w.save(current) }
        }
      }, width: HaruMetrics.Menu.compactWidth)
    default: preconditionFailure("A read-only Board property cannot open an editor")
    }
  }

  func menu(up: (() -> Void)?, down: (() -> Void)?, rename: (() -> Void)? = nil,
            selection: BoardAction? = nil) -> [BoardAction] {
    if row.trashed { return [Action("Restore", "arrow.uturn.backward") { w.trash(row) }] }
    let single = rows.count == 1
    let closed = row.completed != nil || row.canceled != nil
    let calendar = Calendar.current
    let tomorrow = calendar.date(byAdding: .day, value: 1, to: .now)
    func tool(_ label: String, _ key: TaskTool, _ symbol: String? = nil) -> BoardAction {
      var action = Action(label, symbol) { w.present(key, rows) }
      if key == .child && !w.canAddSubtask(to: row.id) {
        action.enabled = false
        action.disabledReason = TaskList.taskDepthHint
      }
      return action
    }
    func dates(_ command: String) -> [BoardAction] {
      var choices = [Action("Today", "sun.max") { w.change(rows, command, .date(.now)) }]
      if let tomorrow { choices.append(Action("Tomorrow", "sunrise") { w.change(rows, command, .date(tomorrow)) }) }
      if let next = calendar.date(byAdding: .day, value: 7, to: .now) {
        choices.append(Action("Next week", "calendar") { w.change(rows, command, .date(next)) })
      }
      choices.append(tool("Choose date…", .schedule))
      choices.append(Action(command == "schedule" ? "Clear date" : "Clear due date") { w.change(rows, command) })
      return choices
    }
    var commands = [BoardAction]()
    if single && w.canRequestFocus(for: row.id) {
      commands.append(Action("Start focus", "play.fill") { w.requestFocus(for: row.id) })
    }
    if single && row.recurrence != nil && !closed { commands.append(Action("Track as habit", "repeat.circle") { w.trackHabit(row) }) }
    if single { commands.append(tool("Add connection…", .related, "link")) }
    if rows.contains(where: { w.hasWorkflow(for: $0) }) {
      commands.append(Action("Status", "circle.dashed", children: stages()))
    } else {
      commands.append(Action(
        closed ? String(localized: "Reopen") : String(localized: "Complete"),
        closed ? "arrow.uturn.backward.circle" : "checkmark.circle"
      ) {
        w.change(rows, closed ? "reopen" : "complete")
      })
    }
    commands.append(Action("Priority", "flag", children: priorities()))
    commands.append(Action("Due date", "calendar", children: dates("schedule")))
    commands.append(Action("Labels", "tag", children: tags() + [tool("Choose labels…", .tag)]))
    let projects = [Action("Inbox") { w.change(rows, "project") }] + w.catalog.groups(.project).map { group in
      Action(group.name) { w.change(rows, "project", .project(group.id)) }
    }
    commands.append(Action("Project", "folder", children: projects))
    let notes = single ? w.linkedNotes(for: row) : []
    var more = [tool("Add pull request…", .github, "arrow.triangle.merge")]
    let create = Action(notes.isEmpty ? "Add document" : "New document in Notes", "doc.badge.plus") {
      w.openNewDocumentInNotes(for: row)
    }
    let links = notes.map { note in
      Action("Open note \(note.id.uuidString.prefix(8))", "arrow.up.right") { w.openNoteInNotes(note) }
    }
    more.append(notes.isEmpty ? create : Action("Document", "doc.text", children: [create] + links))
    if let rename { more.append(Action("Rename…", "pencil", run: rename)) }
    else { more.append(tool("Rename…", .rename, "pencil")) }
    if single {
      commands.append(Action("More properties", "ellipsis.circle", children: more))
      commands.append(Action("Create related", "plus.square.on.square", children: [
        tool("Issue…", .createRelated), tool("Sub-issue…", .child), tool("Parent issue…", .createParent),
        tool("Blocked issue…", .createBlocked), tool("Blocking issue…", .createBlocking)]))
    }
    var mark = [tool("Sub-issue of…", .parent)]
    if single { mark.insert(tool("Parent of…", .parentOf), at: 0) }
    if single && row.parentID != nil { mark.append(Action("Remove parent") { w.change(rows, "parent") }) }
    mark += [tool("Related to…", .related), tool("Blocked by…", .require)]
    if single { mark += [tool("Blocking…", .blocks), tool("Duplicate of…", .merge)] }
    commands.append(Action("Mark as", "flag.fill", children: mark))
    var copy = [BoardAction]()
    if single && w.catalog.identifier(for: row) != nil {
      copy.append(Action("Copy identifier") { w.copyIdentifier(row) })
      copy.append(Action("Copy identifier with title") { w.copyIdentifier(row, withTitle: true) })
    }
    copy += [Action("Copy link") { w.copyLinks(rows) }, Action("Copy title") { w.copyTitles(rows) },
      Action("Copy as Markdown") { w.copyMarkdown(rows) }, Action("Copy ID") { w.copyIDs(rows) }]
    commands.append(Action("Copy", "doc.on.doc", children: copy))
    if single {
      commands.append(Action("Convert to", "arrow.triangle.2.circlepath", children: [
        tool("Project…", .promote), Action("Template…") { w.template(row.id.uuidString, revision: row.revision, saving: true) },
        Action("Recurring task…") { w.repeatTask = row }]))
    }
    commands.append(Action("Make a copy…", "plus.square.on.square") {
      if single { w.duplicate(row) } else { w.duplicateSelected(rows) }
    })
    if single {
      if w.canOpenBeside {
        commands.append(Action("Open beside", "rectangle.split.2x1") { w.openBeside(.task(row.id)) })
      }
      var open = [Action("Open") { w.selected = row.id }, tool("Quick preview", .preview),
        tool("Connections", .graph), tool("Activity", .history)] + links
      if let ref = GitHubReference(row.githubURL ?? "") {
        open.append(Action("Open on GitHub", "globe") { NSWorkspace.shared.open(ref.url) })
      }
      commands.append(Action("Open", "arrow.up.right.square", children: open))
    }
    commands.append(Action(rows.allSatisfy(\.pinned) ? "Remove favorite" : "Favorite", "star") { w.togglePinned(rows) })
    commands.append(Action(rows.allSatisfy(\.isSubscribed) ? "Unsubscribe" : "Subscribe", "bell") { w.toggleSubscribed(rows) })
    var reminders = [Action("In 1 hour") { w.setReminder(rows, to: Date().addingTimeInterval(3600)) },
      Action("In 3 hours") { w.setReminder(rows, to: Date().addingTimeInterval(10800)) }]
    if let tomorrow, let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) {
      reminders.append(Action("Tomorrow at 9:00 AM") { w.setReminder(rows, to: morning) })
    }
    if let monday = calendar.nextDate(after: .now, matching: DateComponents(hour: 9, minute: 0, second: 0, weekday: 2),
      matchingPolicy: .nextTime) {
      reminders.append(Action("Next week (Mon 9:00 AM)") { w.setReminder(rows, to: monday) })
    }
    reminders.append(tool("Choose date & time…", .reminder))
    if rows.contains(where: { $0.reminder != nil }) {
      reminders += [Action("Snooze 10 min") { w.change(rows, "snooze", .number(10)) },
        Action("Snooze 1 hour") { w.change(rows, "snooze", .number(60)) },
        Action("Clear reminder") { w.setReminder(rows, to: nil) }]
    }
    commands.append(Action("Remind me", "bell", children: reminders))
    commands.append(Action(closed ? "Reopen" : "Complete", "checkmark.circle") {
      if single { w.toggle(row) } else if closed { w.bulkReopen(rows) } else { w.bulkComplete(rows) }
    })
    if let selection { commands.append(selection) }
    if let up { commands.append(Action("Move up", "arrow.up", run: up)) }
    if let down { commands.append(Action("Move down", "arrow.down", run: down)) }
    if row.canceled == nil { commands.append(Action("Cancel task", "xmark.circle") { w.change(rows, "cancel") }) }
    commands.append(Action("Delete", "trash") { w.change(rows, "trash") })
    return commands
  }
}
#endif
