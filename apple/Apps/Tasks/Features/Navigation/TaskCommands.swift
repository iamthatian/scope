#if TASKS
import Combine
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

  extension Stage {
    var symbol: String {
      switch category {
      case "started": "circle.lefthalf.filled"
      case "backlog": "circle.dashed"
      case "done": "checkmark.circle.fill"
      case "canceled": "xmark.circle"
      default: "circle"
      }
    }
    var tint: HaruColors.Native {
      HaruColors.namedColor(color) ?? Kind.tasks.tint
    }
  }

  enum TaskTool: String, CaseIterable {
    case commands = "Commands"
    case preview = "Preview"
    case rename = "Rename"
    case child = "Add subtask"
    case createRelated = "Create related task"
    case createParent = "Create parent task"
    case createBlocked = "Create blocked task"
    case createBlocking = "Create blocking task"
    case parent = "Parent task"
    case parentOf = "Parent of"
    case priority = "Priority"
    case status = "Status"
    case schedule = "Due date"
    case reminder = "Remind me"
    case move = "Move to project"
    case tag = "Labels"
    case require = "Blocked by"
    case blocks = "Blocks"
    case related = "Related to"
    case release = "Remove blocker"
    case merge = "Duplicate of"
    case checklist = "Convert checklist"
    case promote = "Convert to project"
    case github = "GitHub link"
    case graph = "Connections"
    case history = "Activity"
    case shortcuts = "Keyboard shortcuts"

    var title: String {
      switch self {
      case .commands: String(localized: "Commands")
      case .preview: String(localized: "Preview")
      case .rename: String(localized: "Rename")
      case .child: String(localized: "Add subtask")
      case .createRelated: String(localized: "Create related task")
      case .createParent: String(localized: "Create parent task")
      case .createBlocked: String(localized: "Create blocked task")
      case .createBlocking: String(localized: "Create blocking task")
      case .parent: String(localized: "Parent task")
      case .parentOf: String(localized: "Parent of")
      case .priority: String(localized: "Priority")
      case .status: String(localized: "Status")
      case .schedule: String(localized: "Due date")
      case .reminder: String(localized: "Remind me")
      case .move: String(localized: "Move to project")
      case .tag: String(localized: "Labels")
      case .require: String(localized: "Blocked by")
      case .blocks: String(localized: "Blocks")
      case .related: String(localized: "Related to")
      case .release: String(localized: "Remove blocker")
      case .merge: String(localized: "Duplicate of")
      case .checklist: String(localized: "Convert checklist")
      case .promote: String(localized: "Convert to project")
      case .github: String(localized: "GitHub link")
      case .graph: String(localized: "Connections")
      case .history: String(localized: "Activity")
      case .shortcuts: String(localized: "Keyboard shortcuts")
      }
    }

    var key: String {
      switch self {
      case .commands: "⌘ K"
      case .priority: "P"
      case .schedule: "D"
      case .reminder: "⇧ H"
      case .move: "⇧ P"
      case .status: "S"
      case .tag: "L / T"
      case .preview: "Space"
      case .rename: "⇧ R"
      case .child: "⌘ ⇧ O"
      case .parent: "⌘ ⇧ P"
      case .related: "M then R"
      case .require: "M then B"
      case .blocks: "M then X"
      case .merge: "M then M"
      case .shortcuts: "?"
      default: ""
      }
    }

    var isCreationPrompt: Bool {
      [.child, .createRelated, .createParent, .createBlocked, .createBlocking].contains(self)
    }

    /// Operations that resolve a related task destination rather than editing a value.
    var isConnection: Bool {
      [.parent, .parentOf, .require, .blocks, .related, .release, .merge].contains(self)
    }
  }

  struct TaskPanel: Identifiable {
    let id = UUID()
    let tool: TaskTool
    let rows: [Todo]
  }

  extension TaskList {
    func present(_ tool: TaskTool, _ targets: [Todo]? = nil) {
      let rows =
        targets
        ?? (selecting
          ? selectedTasks()
          : [item(selected ?? highlighted)].compactMap { $0 })
      guard rows.allSatisfy({ !$0.trashed }) || tool == .shortcuts else { return }
      if tool == .child, let parent = rows.first, !canAddSubtask(to: parent.id) { return }
      if tool == .graph { showGraph(rows.first?.id); return }
      let request = TaskPanel(tool: tool, rows: rows)
      if tool.isConnection, !rows.isEmpty {
        connection = request
      } else {
        panel = request
      }
    }
  }

  // MARK: - Native confirmation and restructuring previews

  @MainActor
  enum TaskConfirmation {
    static func confirm(
      title: String,
      message: String,
      confirm: String,
      destructive: Bool = false,
      host: AnyObject?,
      action: @escaping @MainActor () -> Void
    ) {
      #if os(macOS)
        let window: NSWindow?
        if let view = host as? NSView {
          window = view.window
        } else if let controller = host as? NSViewController {
          window = controller.view.window
        } else if let hostWindow = host as? NSWindow {
          window = hostWindow
        } else {
          window = NSApp.keyWindow ?? NSApp.mainWindow
        }
        ConfirmationPresenter.present(
          LocalizedStringResource(stringLiteral: title),
          message: LocalizedStringResource(stringLiteral: message),
          confirm: LocalizedStringResource(stringLiteral: confirm),
          destructive: destructive,
          in: window
        ) {
          action()
        }
      #else
        var presenter: UIViewController?
        if let controller = host as? UIViewController {
          presenter = controller
        } else if let view = host as? UIView {
          presenter = view.taskPresenter
        }
        if presenter == nil {
          let root = UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }
            .first
          var top = root
          while let presented = top?.presentedViewController { top = presented }
          presenter = top
        }
        guard let presenter else { return }
        ConfirmationPresenter.present(
          LocalizedStringResource(stringLiteral: title),
          message: LocalizedStringResource(stringLiteral: message),
          confirm: LocalizedStringResource(stringLiteral: confirm),
          destructive: destructive,
          from: presenter
        ) {
          action()
        }
      #endif
    }
  }

  #if os(iOS)
    private extension UIView {
      var taskPresenter: UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
          if let controller = current as? UIViewController { return controller }
          responder = current.next
        }
        return nil
      }
    }
  #endif

  @MainActor enum TaskRestructurePreview {
    struct Confirmation {
      let title: String
      let message: String
      let confirm: String
    }

    static func merge(w: TaskList, source: Todo, target: Todo) -> Confirmation {
      let subtasks = w.items.filter { !$0.trashed && $0.parentID == source.id.uuidString }.count
      let dependents = w.items.filter { row in
        !row.trashed && row.id != source.id && row.id != target.id
          && (row.dependencies ?? []).contains(source.id.uuidString)
      }.count
      let title = String(localized: "Merge into \(target.name)?")
      let summary = String(
        localized:
          "Append the description, transfer subtasks and redirect dependents. The duplicate stays in Canceled."
      )
      let destination = String(localized: "Destination: \(target.name)")
      let transferred =
        subtasks == 1
        ? String(localized: "Transferred content: description, 1 subtask")
        : String(localized: "Transferred content: description, \(subtasks) subtasks")
      let redirected =
        dependents == 1
        ? String(localized: "Redirected relationships: 1 dependent")
        : String(localized: "Redirected relationships: \(dependents) dependents")
      return Confirmation(
        title: title,
        message: [summary, destination, transferred, redirected].joined(separator: "\n\n"),
        confirm: String(localized: "Merge")
      )
    }

    static func promoteSummary(w: TaskList, row: Todo) -> String {
      let descendants = w.descendantIDs(of: [row.id]).count
      let summary = String(
        localized: "Create a project with this task and its subtasks. Their links and history stay intact.")
      let hierarchy: String = if descendants == 0 {
        String(localized: "Project: \(row.name) · this task only")
      } else if descendants == 1 {
        String(localized: "Project: \(row.name) · this task and 1 subtask")
      } else {
        String(localized: "Project: \(row.name) · this task and \(descendants) subtasks")
      }
      return summary + "\n\n" + hierarchy
    }

    static func checklistSummary(row: Todo) -> (message: String, items: [String]) {
      let items = checklistItems(in: row.body)
      let summary = String(
        localized:
          "Move unchecked list items into subtasks. Checked items and other text stay in the description."
      )
      let heading: String = if items.isEmpty {
        String(localized: "No unchecked list items found.")
      } else if items.count == 1 {
        String(localized: "1 unchecked item will become a subtask:")
      } else {
        String(localized: "\(items.count) unchecked items will become subtasks:")
      }
      let list = items.map { "• " + $0 }.joined(separator: "\n")
      return (items.isEmpty ? summary + "\n\n" + heading : summary + "\n\n" + heading + "\n" + list, items)
    }

    /// Mirrors the unchecked checklist forms accepted by the Rust restructuring path.
    static func checklistItems(in body: String) -> [String] {
      var result = [String]()
      var fence = false
      for rawLine in body.components(separatedBy: .newlines) {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
          fence.toggle()
          continue
        }
        guard !fence else { continue }
        var candidate = rawLine.drop(while: { $0 == " " || $0 == "\t" })
        if let first = candidate.first, "-*+•".contains(first) {
          let after = candidate.dropFirst()
          if after.first == " " || after.first == "\t" { candidate = after.dropFirst() }
        }
        let title: Substring
        if candidate.hasPrefix("[ ] ") {
          title = candidate.dropFirst(4)
        } else if candidate.hasPrefix("☐ ") {
          title = candidate.dropFirst(2)
        } else {
          continue
        }
        let value = String(title).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("\u{fffc}"), !value.contains("haru-file:") else { continue }
        result.append(value)
      }
      return result
    }

    static func delete(rows: [Todo], hiddenCount: Int) -> Confirmation {
      let title: String
      if rows.count == 1, let row = rows.first {
        title = String(localized: "Delete \"\(row.name)\"?")
      } else {
        title = String(localized: "Delete \(rows.count) tasks?")
      }
      var lines = [String]()
      if rows.count == 1 {
        lines.append(String(localized: "This task will be moved to Trash."))
      } else {
        lines.append(String(localized: "\(rows.count) tasks will be moved to Trash."))
      }
      if hiddenCount > 0 {
        lines.append(
          hiddenCount == 1
            ? String(localized: "Includes 1 selected task hidden from the current view.")
            : String(localized: "Includes \(hiddenCount) selected tasks hidden from the current view.")
        )
      }
      return Confirmation(
        title: title,
        message: lines.joined(separator: " "),
        confirm: String(localized: "Delete")
      )
    }
  }

  // MARK: - Activity projection

  /// Framework-independent projection of raw task activity into transaction-bounded,
  /// semantic history groups consumed by both AppKit and UIKit.
  enum TaskActivityProjection {
    enum RawEntry {
      case created(Date)
      case change(Int, TaskEvent)

      var date: Date {
        switch self {
        case .created(let date): date
        case .change(_, let event): event.at
        }
      }

      var order: Int {
        switch self {
        case .created: -1
        case .change(let index, _): index
        }
      }
    }

    enum GroupedEntry: Identifiable {
      case created(Date)
      case changeGroup(id: String, events: [(Int, TaskEvent)])

      var id: String {
        switch self {
        case .created: "created"
        case .changeGroup(let id, _): id
        }
      }
    }

    struct SemanticChange: Identifiable {
      let id: String
      let summary: String
      let at: Date
    }

    static func groupedEntries(for row: Todo) -> [GroupedEntry] {
      var raw = [RawEntry]()
      if let created = row.created {
        raw.append(.created(created))
      }
      for (index, event) in (row.activity ?? []).enumerated() {
        raw.append(.change(index, event))
      }
      raw.sort { left, right in
        if left.date != right.date { return left.date < right.date }
        return left.order < right.order
      }

      var result = [GroupedEntry]()
      var pendingChanges = [(Int, TaskEvent)]()

      for entry in raw {
        switch entry {
        case .created(let date):
          flushChanges(&pendingChanges, into: &result)
          result.append(.created(date))
        case .change(let index, let event):
          if let first = pendingChanges.first?.1.at,
            !Calendar.current.isDate(first, inSameDayAs: event.at)
              || event.at.timeIntervalSince(first) > 300
          {
            flushChanges(&pendingChanges, into: &result)
          }
          pendingChanges.append((index, event))
        }
      }
      flushChanges(&pendingChanges, into: &result)
      return result
    }

    static func flushChanges(
      _ pendingChanges: inout [(Int, TaskEvent)],
      into result: inout [GroupedEntry]
    ) {
      guard !pendingChanges.isEmpty else { return }
      let first = pendingChanges[0]
      let groupID = "changes-\(first.0)-\(first.1.at.timeIntervalSinceReferenceDate)"
      result.append(.changeGroup(id: groupID, events: pendingChanges))
      pendingChanges.removeAll()
    }

    static func semanticChanges(
      from events: [(Int, TaskEvent)],
      fieldLabel: (String) -> String,
      valueLabel: (String, String) -> String
    ) -> [SemanticChange] {
      var result = [SemanticChange]()
      var index = 0
      while index < events.count {
        let (eventIndex, event) = events[index]
        let next = index + 1 < events.count ? events[index + 1] : nil
        let isPairedCompletion: Bool = {
          guard let next, abs(next.1.at.timeIntervalSince(event.at)) <= 2 else { return false }
          let keys = Set([event.key, next.1.key])
          return keys == ["status", "completed"] || keys == ["status", "canceled"]
        }()
        if isPairedCompletion, let next {
          let pair = [event, next.1]
          if let completed = pair.first(where: { $0.key == "completed" }) {
            result.append(
              SemanticChange(
                id: "sem-\(eventIndex)",
                summary: isSet(completed.to)
                  ? String(localized: "Completed") : String(localized: "Reopened"),
                at: next.1.at
              )
            )
          } else if let canceled = pair.first(where: { $0.key == "canceled" }) {
            result.append(
              SemanticChange(
                id: "sem-\(eventIndex)",
                summary: isSet(canceled.to)
                  ? String(localized: "Canceled") : String(localized: "Restored"),
                at: next.1.at
              )
            )
          }
          index += 2
          continue
        }

        let summary: String = {
          if event.key == "completed" {
            return isSet(event.to) ? String(localized: "Completed") : String(localized: "Reopened")
          }
          if event.key == "canceled" {
            return isSet(event.to) ? String(localized: "Canceled") : String(localized: "Restored")
          }
          let field = fieldLabel(event.key)
          let toValue = valueLabel(event.to, event.key)
          if event.key == "status" {
            if toValue == String(localized: "Done") { return String(localized: "Completed") }
            if valueLabel(event.from, event.key) == String(localized: "Done"), isCleared(event.to, toValue) {
              return String(localized: "Reopened")
            }
          }
          if isCleared(event.to, toValue) {
            return String(localized: "\(field) cleared")
          }
          if !isSet(event.from) {
            return String(localized: "\(field) set to \(toValue)")
          }
          return String(localized: "\(field) changed to \(toValue)")
        }()
        result.append(SemanticChange(id: "sem-\(eventIndex)", summary: summary, at: event.at))
        index += 1
      }
      return result
    }

    private static func isSet(_ raw: String) -> Bool {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      return !trimmed.isEmpty && trimmed != "null" && trimmed != "\"\"" && trimmed != "[]"
    }

    private static func isCleared(_ raw: String, _ value: String) -> Bool {
      !isSet(raw) || value == String(localized: "None")
    }
  }

  extension TaskList {
    func activityFieldLabel(_ key: String) -> String {
      switch key {
      case "date", "taskDate": return String(localized: "Due date")
      case "planned": return String(localized: "Planned")
      case "collectionID": return String(localized: "Project")
      case "tagIDs": return String(localized: "Labels")
      case "parentID": return String(localized: "Parent")
      case "dependencies": return String(localized: "Blocked by")
      case "milestoneID": return String(localized: "Milestone")
      case "githubState": return String(localized: "GitHub")
      case "subscribed": return String(localized: "Notifications")
      case "pinned": return String(localized: "Favorite")
      case "priority": return String(localized: "Priority")
      case "status": return String(localized: "Status")
      case "completed": return String(localized: "Completed")
      case "canceled": return String(localized: "Canceled")
      case "estimate": return String(localized: "Estimate")
      case "effort": return String(localized: "Effort")
      default: return key.capitalized
      }
    }

    func describeActivityValue(_ raw: String, key: String, task: Todo?) -> String {
      if raw == "null" {
        if key == "subscribed" { return String(localized: "Subscribed") }
        return String(localized: "None")
      }
      if key == "subscribed" {
        return raw == "false" ? String(localized: "Unsubscribed") : String(localized: "Subscribed")
      }
      if key == "pinned" {
        return raw == "true" ? String(localized: "Pinned") : String(localized: "Unpinned")
      }
      if key == "priority" {
        switch raw {
        case "1": return String(localized: "Low")
        case "2": return String(localized: "Medium")
        case "3": return String(localized: "High")
        default: return raw
        }
      }
      if key == "taskDate", let date = try? JSONDecoder().decode(TaskDate.self, from: Data(raw.utf8)) {
        return date.label
      }
      if ["date", "planned", "completed", "canceled"].contains(key), let n = Double(raw) {
        return Date(timeIntervalSinceReferenceDate: n).formatted(date: .abbreviated, time: .omitted)
      }
      let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
      if let ids = try? JSONDecoder().decode([UUID].self, from: Data(raw.utf8)) {
        if ids.isEmpty { return String(localized: "None") }
        return ids.compactMap { item($0)?.name }.joined(separator: ", ")
      }
      if let id = UUID(uuidString: name), let target = item(id) { return target.name }
      if let milestone = task.flatMap({ project($0)?.milestones.first { $0.id == name } }) {
        return milestone.name
      }
      if name.isEmpty { return String(localized: "None") }
      return catalog.paths[name] ?? task.flatMap {
        project($0)?.stages.first { $0.id == name }?.name
      } ?? Stage.standard.first { $0.id == name }?.name ?? name
    }
  }

  /// Shared native presentation for grouped activity; AppKit and UIKit render the same projection.
  final class TaskActivityHistory: TaskForm {
    private let w: TaskList
    private var row: Todo
    private var expandedGroups = Set<String>()

    init(w: TaskList, row: Todo) {
      self.w = w
      self.row = row
      super.init()
      rebuild()
    }
    #if os(macOS)
    required init?(coder: NSCoder) { nil }
    #else
    required init(coder: NSCoder) { fatalError("Programmatic activity history") }
    #endif

    func update(row: Todo) {
      self.row = row
      rebuild()
    }

    private func rebuild() {
      clear()
      let entries = TaskActivityProjection.groupedEntries(for: row)
      guard !entries.isEmpty else {
        label(String(localized: "No property changes recorded."))
        return
      }
      let fieldLabel: (String) -> String = { [w] key in w.activityFieldLabel(key) }
      let valueLabel: (String, String) -> String = { [w, row] value, key in
        w.describeActivityValue(value, key: key, task: row)
      }
      for entry in entries {
        switch entry {
        case .created(let date):
          label(
            String(localized: "Created") + " · "
              + date.formatted(.relative(presentation: .named)))
        case .changeGroup(let groupID, let events):
          let changes = TaskActivityProjection.semanticChanges(
            from: events, fieldLabel: fieldLabel, valueLabel: valueLabel)
          if changes.count == 1, let change = changes.first {
            label(change.summary + " · " + change.at.formatted(.relative(presentation: .named)))
          } else {
            let expanded = expandedGroups.contains(groupID)
            let latest = changes.last?.at ?? events.last?.1.at ?? Date()
            let title = String(localized: "\(changes.count) changes") + " · "
              + latest.formatted(.relative(presentation: .named))
            button(title, expanded ? "chevron.down" : "chevron.right") { [weak self] in
              guard let self else { return }
              if self.expandedGroups.contains(groupID) {
                self.expandedGroups.remove(groupID)
              } else {
                self.expandedGroups.insert(groupID)
              }
              self.rebuild()
            }
            if expanded {
              for change in changes {
                label(
                  "  " + change.summary + " · "
                    + change.at.formatted(.relative(presentation: .named)))
              }
            }
          }
        }
      }
    }
  }

  // MARK: - Task chooser

final class TaskChooser: TaskFormController {
  private let w: TaskList
  private let panel: TaskPanel
  private let tool: TaskTool
  init(w: TaskList, panel: TaskPanel, tool: TaskTool) {
    self.w = w
    self.panel = panel
    self.tool = tool
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }

  private var rows: [Todo] { panel.rows }
  private var row: Todo? { rows.first }

  private var availableTools: [TaskTool] {
    if rows.isEmpty { return [.shortcuts] }
    if rows.count > 1 {
      return [.priority, .status, .schedule, .reminder, .move, .tag, .parent, .require, .release, .shortcuts]
    }
    return TaskTool.allCases.filter { action in
      guard action != .commands else { return false }
      if action == .child, let row, !w.canAddSubtask(to: row.id) { return false }
      return true
    }
  }

  override func loadView() {
    super.loadView()
    let w = self.w, rows = self.rows, tool = self.tool
    let done: () -> Void = { [weak self] in self?.close() }
    form.label(rows.count > 1 ? String(localized: "\(rows.count) selected") : tool.title, heading: true)
    form.button(String(localized: "Cancel"), "xmark", run: done)
    func change(_ command: String, _ value: TaskValue? = nil) {
      if w.change(rows, command, value) { done() }
    }

    if tool == .shortcuts {
      form.label(String(localized: "Move / extend selection") + "    ↑ ↓  /  ⇧ ↑ ↓")
      form.label(String(localized: "Open / close") + "    Return  /  Esc")
      form.label(String(localized: "Favorite / Pin") + "    ⌥ F")
      form.label(String(localized: "Subscribe / Unsubscribe") + "    ⇧ S")
      form.label(String(localized: "Delete") + "    ⌘ ⌫")
      for action in TaskTool.allCases where !action.key.isEmpty {
        form.label(action.title + "    " + action.key)
      }
      return
    }

    if tool == .commands {
      for action in availableTools where action != .shortcuts {
        form.button(action.title) {
          done()
          DispatchQueue.main.async { w.present(action, rows) }
        }
      }
      return
    }

    guard let row = rows.first else { return }
    switch tool {
    case .schedule:
      form.append(TaskDateEditor(rows.count == 1 ? row.taskDate : nil) { date in
        change("schedule", date.map(TaskValue.taskDate))
      })
    case .reminder:
      if rows.count > 1 { form.label(String(localized: "\(rows.count) selected")) }
      var date = row.reminder ?? Date().addingTimeInterval(3600)
      form.date(date) { date = $0 }
      form.button(String(localized: "Save"), primary: true) {
        w.setReminder(rows, to: date)
        done()
      }
      form.button(String(localized: "Clear")) {
        w.setReminder(rows, to: nil)
        done()
      }
    case .priority:
      for glyph in TaskPriorityGlyph.allCases {
        form.button(glyph.title) { change("priority", glyph == .none ? nil : .number(glyph.rawValue)) }
      }
    case .status:
      for stage in w.availableStages(for: rows) {
        form.button(stage.name, stage.symbol) { change("stage", .stage(stage)) }
      }
    case .move:
      form.append(
        TaskOptionSearchForm(
          options: w.destinationOptions(),
          placeholder: String(localized: "Search projects…"),
          emptyOptions: String(localized: "No projects available"),
          emptyMatches: String(localized: "No matching projects")
        ) { id in
          change("project", id == "__inbox__" ? nil : .project(id))
        })
    case .tag:
      for tag in w.catalog.labels() {
        let applied = rows.allSatisfy { $0.tagIDs?.contains(tag.id) == true }
        form.button(tag.name, applied ? "checkmark" : "tag") {
          if w.organize(rows, applied ? "untag" : "tag", name: tag.id) { done() }
        }
      }
      form.button(String(localized: "Manage labels")) {
        done()
        w.managingLabels = true
      }
    case .preview:
      form.label(row.name, heading: true)
      form.label(row.body.isEmpty ? String(localized: "No description") : row.body)
    case .history:
      form.append(TaskActivityHistory(w: w, row: row))
    case .checklist:
      let preview = TaskRestructurePreview.checklistSummary(row: row)
      form.label(preview.message)
      if !preview.items.isEmpty {
        form.button(String(localized: "Convert checklist to subtasks…"), primary: true) {
          if w.restructure(row, "checklist") { done() }
        }
      }
    case .promote:
      form.label(TaskRestructurePreview.promoteSummary(w: w, row: row))
      form.button(String(localized: "Convert to project…"), primary: true) {
        if w.restructure(row, "promote") { done() }
      }
    case .github:
      form.editGitHub(w, row: row, done: done)
    case .rename, .child, .createRelated, .createParent, .createBlocked, .createBlocking:
      var value = tool == .rename ? row.title : ""
      let placeholder: String = switch tool {
      case .rename: String(localized: "Task title")
      case .child: String(localized: "Subtask name")
      case .createRelated: String(localized: "Related task name")
      case .createParent: String(localized: "Parent task name")
      case .createBlocked: String(localized: "Blocked task name")
      case .createBlocking: String(localized: "Blocking task name")
      default: String(localized: "Task title")
      }
      form.text(placeholder, value: value) { value = $0 }
      form.button(
        tool == .rename ? String(localized: "Save") : String(localized: "Add"), primary: true
      ) {
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        if tool == .rename, var current = w.item(row.id) {
          current.title = title
          w.save(current)
          done()
          return
        }
        let kind: TaskList.RelatedCreationKind = switch tool {
        case .createRelated: .related
        case .createParent: .parent
        case .createBlocked: .blocked
        case .createBlocking: .blocking
        default: .subtask
        }
        if w.createRelatedTask(title: title, from: row, kind: kind) { done() }
      }
    case .blocks, .release, .require, .parent, .parentOf, .related, .merge:
      form.append(
        TaskConnectionSearchForm(w: w, rows: rows, tool: tool) { target in
          TaskConnectionActions.perform(
            w: w, rows: rows, target: target, tool: tool, host: self
          ) {
            done()
          }
        })
    case .graph, .commands, .shortcuts: break
    }
  }
}

final class TaskActivityPopover: TaskFormController {
  typealias GroupedEntry = TaskActivityProjection.GroupedEntry

  private let w: TaskList
  private var row: Todo
  private let history: TaskActivityHistory
  private var observation: AnyCancellable?

  static func groupedEntries(for row: Todo) -> [GroupedEntry] {
    TaskActivityProjection.groupedEntries(for: row)
  }

  init(w: TaskList, row: Todo) {
    self.w = w
    self.row = row
    history = TaskActivityHistory(w: w, row: row)
    super.init(nibName: nil, bundle: nil)
    observation = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
      guard let self, let current = self.w.item(self.row.id) else { return }
      self.row = current
      self.history.update(row: current)
    }
  }
  required init?(coder: NSCoder) { nil }

  override func loadView() {
    super.loadView()
    form.label(String(localized: "Activity"), heading: true)
    form.append(history)
    form.button(String(localized: "Done")) { [weak self] in self?.close() }
  }
}

final class TaskCommentsSection: TaskForm {
  private let w: TaskList
  private let id: UUID
  private var snapshot: Todo
  private var editor = DraftEditor()
  private let history = TaskForm()
  private let presenter = AttachmentPresenter<Todo>()
  private var observation: AnyCancellable?
  private var focusObservations = [AnyCancellable]()
  private var writing: DraftWritingView?
  private var controls: TaskForm?
  private var draft = ""
  private var files: [String: Data]?
  private var media: DraftMedia?
  private var comments: [TaskComment] = []
  private var isCommentFocused = false
  private var historyAttached = false
  private var writingAttached = false
  private var controlsAttached = false
  #if os(macOS)
    private var widthConstraints = [ObjectIdentifier: NSLayoutConstraint]()
  #endif

  init(w: TaskList, row: Todo) {
    self.w = w
    self.id = row.id
    self.snapshot = row
    super.init()
    #if os(macOS)
      detachesHiddenViews = true
    #endif
    observation = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
      guard let self else { return }
      let wasReadOnly = self.isReadOnly
      let current = self.w.item(self.id) ?? self.snapshot
      self.snapshot = current
      let readOnlyChanged = wasReadOnly != self.isReadOnly
      self.refreshHistory(current, force: readOnlyChanged)
      if readOnlyChanged { self.updatePresentation() }
    }
    refreshHistory(row, updateLayout: false)
    if isReadOnly {
      updatePresentation()
    } else {
      rebuildComposer()
    }
  }
  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { fatalError("Programmatic comments") }
  #endif

  #if os(macOS)
    override func invalidateIntrinsicContentSize() {
      super.invalidateIntrinsicContentSize()
      superview?.needsLayout = true
    }
  #endif

  private var isReadOnly: Bool { snapshot.trashed || w.isReadOnly(id) }

  private var hasDraftContent: Bool {
    !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || files?.isEmpty == false
      || media?.records.isEmpty == false
      || media?.placements.isEmpty == false
  }

  private func rebuildComposer() {
    focusObservations.forEach { $0.cancel() }
    focusObservations.removeAll()
    detachWriting()
    detachControls()
    #if os(macOS)
      editor.owner.view.submitDraft = nil
    #endif
    editor = DraftEditor()
    let writing = DraftWritingView(
      w: w, editor: editor, text: draft, media: media, files: files,
      placeholder: String(localized: "Write a comment…")
    ) { [weak self] text, media, files in
      guard let self else { return }
      self.draft = text
      self.media = media
      self.files = files
      self.updatePresentation()
    }
    self.writing = writing
    let controls = TaskForm()
    #if os(macOS)
      controls.orientation = .horizontal
      controls.alignment = .centerY
      controls.spacing = 4
      editor.owner.view.submitDraft = { [weak self] in self?.post() }
      controls.addArrangedSubview(DraftPaperclip(w: w, editor: editor))
      controls.addArrangedSubview(
        DesktopButton(
          "arrow.up.circle.fill", label: String(localized: "Send comment"), tint: Kind.tasks.tint
        ) { [weak self] in
          self?.post()
        })
    #else
      controls.axis = .horizontal
      controls.alignment = .center
      controls.spacing = 6
      controls.addArrangedSubview(DraftPaperclip(w: w, editor: editor))
      let send = UIButton(
        type: .system,
        primaryAction: UIAction(image: UIImage(systemName: "arrow.up.circle.fill")) { [weak self] _ in
          self?.post()
        })
      send.accessibilityLabel = String(localized: "Send comment")
      send.tintColor = Kind.tasks.tint
      controls.addArrangedSubview(send)
      focusObservations = [
        NotificationCenter.default.publisher(
          for: UITextView.textDidBeginEditingNotification, object: writing.textView
        ).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.setFocused(true) },
        NotificationCenter.default.publisher(
          for: UITextView.textDidEndEditingNotification, object: writing.textView
        ).receive(on: DispatchQueue.main).sink { [weak self] _ in self?.setFocused(false) },
      ]
    #endif
    self.controls = controls
    #if os(macOS)
      focusObservations = [
        editor.owner.$focused.receive(on: DispatchQueue.main).sink { [weak self] focused in
          self?.setFocused(focused)
        }
      ]
    #endif
    updatePresentation()
  }

  private func setFocused(_ focused: Bool) {
    guard isCommentFocused != focused else { return }
    isCommentFocused = focused
    updatePresentation()
  }

  private func updatePresentation() {
    if !comments.isEmpty { attachHistory() } else { detachHistory() }
    guard !isReadOnly else {
      isCommentFocused = false
      detachWriting()
      detachControls()
      invalidateAndLayout()
      return
    }
    if writing == nil {
      rebuildComposer()
      return
    }
    attachWriting()
    if isCommentFocused || hasDraftContent {
      attachControls()
    } else {
      detachControls()
    }
    invalidateAndLayout()
  }

  private func invalidateAndLayout() {
    invalidateIntrinsicContentSize()
    #if os(macOS)
      needsLayout = true
      superview?.needsLayout = true
    #else
      setNeedsLayout()
      superview?.setNeedsLayout()
    #endif
  }

  private func attachHistory() {
    guard !historyAttached else { return }
    attachView(history, at: 0)
    historyAttached = true
  }

  private func detachHistory() {
    guard historyAttached || history.superview != nil else { return }
    detachView(history)
    historyAttached = false
  }

  private func attachWriting() {
    guard let writing, !writingAttached else { return }
    attachView(writing)
    writingAttached = true
  }

  private func detachWriting() {
    guard writingAttached || writing?.superview != nil, let writing else { return }
    detachView(writing)
    writingAttached = false
  }

  private func attachControls() {
    guard let controls, !controlsAttached else { return }
    attachView(controls)
    controlsAttached = true
  }

  private func detachControls() {
    guard controlsAttached || controls?.superview != nil, let controls else { return }
    detachView(controls)
    controlsAttached = false
  }

  private func attachView(_ view: PlatformView, at index: Int? = nil) {
    if view.superview != nil, index == nil, arrangedSubviews.contains(view) { return }
    if let index, arrangedSubviews.contains(view) {
      removeArrangedSubview(view)
    }
    if let index {
      insertArrangedSubview(view, at: min(index, arrangedSubviews.count))
    } else {
      addArrangedSubview(view)
    }
    #if os(macOS)
      let key = ObjectIdentifier(view)
      if let constraint = widthConstraints[key] {
        constraint.isActive = true
      } else {
        let constraint = view.widthAnchor.constraint(equalTo: widthAnchor)
        constraint.isActive = true
        widthConstraints[key] = constraint
      }
    #endif
  }

  private func detachView(_ view: PlatformView) {
    #if os(macOS)
      let key = ObjectIdentifier(view)
      if let constraint = widthConstraints.removeValue(forKey: key) {
        constraint.isActive = false
      }
    #endif
    removeArrangedSubview(view)
    view.removeFromSuperview()
  }

  private func refreshHistory(_ row: Todo, updateLayout: Bool = true, force: Bool = false) {
    let entries = (row.comments ?? []).sorted { $0.at < $1.at }
    guard entries != comments || force else { return }
    comments = entries
    history.clear()
    for comment in entries {
      history.label(comment.at.formatted())
      let doc = RichDocument(body: comment.body, runs: comment.runs, embeds: comment.embeds ?? [])
      let storage = doc.attributed()
      Formatting.paint(storage, base: EditorFont.systemFont(ofSize: 14))
      let placed = Set(doc.embeds.map(\.id))
      var offset = 0
      func fragment(_ end: Int) {
        guard end > offset, end <= storage.length else { return }
        let text = storage.attributedSubstring(from: NSRange(location: offset, length: end - offset))
        #if os(macOS)
        let field = NSTextField(wrappingLabelWithString: "")
        field.isSelectable = true
        field.attributedStringValue = text
        #else
        let field = UILabel()
        field.numberOfLines = 0
        field.attributedText = text
        #endif
        history.append(field)
      }
      func attachment(_ key: String) {
        let file = row.attachments?[key]
        let embed = AttachmentFactory.makeEmbed(id: key, library: w, rowID: id, presenter: presenter)
        history.append(InlineMediaView(attachment: embed, presentation: AttachmentPresentation()),
          height: file?.kind == .image || file?.kind == .video ? 200 : 82)
      }
      for embed in doc.embeds where embed.offset >= offset && embed.offset < storage.length {
        fragment(embed.offset)
        attachment(embed.id)
        offset = embed.offset + 1
      }
      fragment(storage.length)
      for key in comment.attachmentIDs ?? [] where !placed.contains(key) { attachment(key) }
      if !isReadOnly {
        history.button(String(localized: "Delete comment"), "trash") { [weak w] in
          w?.deleteComment(comment.id, from: row)
        }
      }
    }
    if updateLayout { updatePresentation() }
  }

  private func post() {
    guard let row = w.item(id),
      w.addComment(draft, to: row, files: files ?? [:], media: media)
    else { return }
    let current = w.item(id) ?? row
    draft = ""
    files = nil
    media = nil
    isCommentFocused = false
    refreshHistory(current, updateLayout: false)
    rebuildComposer()
  }

  #if os(macOS)
    var hasVisibleContent: Bool {
      !comments.isEmpty || !isReadOnly
    }

    func preferredHeight(for width: CGFloat) -> CGFloat {
      guard hasVisibleContent else { return 0 }
      let target = max(1, width)
      if abs(frame.width - target) > 0.5 { frame.size.width = target }
      layoutSubtreeIfNeeded()
      return ceil(max(0, fittingSize.height))
    }
  #endif
}

#if os(macOS)
  extension TaskCommentsSection: TaskDetailSection {}
#endif
#endif
