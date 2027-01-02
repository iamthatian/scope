#if TASKS
import Combine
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
      if [.require, .blocks, .related, .parent].contains(tool), !rows.isEmpty {
        connection = request
      } else {
        panel = request
      }
    }
  }
  extension TaskList {
    func activityFieldLabel(_ key: String) -> String {
      switch key {
      case "date", "taskDate": return "Due date"
      case "planned": return "Planned"
      case "collectionID": return "Project"
      case "tagIDs": return "Labels"
      case "parentID": return "Parent"
      case "milestoneID": return "Milestone"
      case "githubState": return "GitHub"
      case "subscribed": return "Notifications"
      default: return key.capitalized
      }
    }

    func describeActivityValue(_ raw: String, key: String, task: Todo?) -> String {
      if raw == "null" {
        if key == "subscribed" { return "Subscribed" }
        return "None"
      }
      if key == "subscribed" {
        return raw == "false" ? "Unsubscribed" : "Subscribed"
      }
      if key == "pinned" {
        return raw == "true" ? "Pinned" : "Unpinned"
      }
      if key == "priority" {
        switch raw {
        case "1": return "Low"
        case "2": return "Medium"
        case "3": return "High"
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
        return ids.compactMap { item($0)?.name }.joined(separator: ", ")
      }
      if let id = UUID(uuidString: name), let target = item(id) { return target.name }
      if let milestone = task.flatMap({ project($0)?.milestones.first { $0.id == name } }) {
        return milestone.name
      }
      return catalog.paths[name] ?? task.flatMap {
        project($0)?.stages.first { $0.id == name }?.name
      } ?? Stage.standard.first { $0.id == name }?.name ?? name
    }
  }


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
  override func loadView() {
    super.loadView()
    let rows = panel.rows, w = self.w, tool = self.tool
    let done: () -> Void = { [weak self] in self?.close() }
    form.label(tool.rawValue, heading: true)
    form.button("Cancel", "xmark", run: done)
    func change(_ command: String, _ value: TaskValue? = nil) {
      if w.change(rows, command, value) { done() }
    }
    if tool == .shortcuts || tool == .commands {
      for action in TaskTool.allCases where action != .commands {
        if tool == .shortcuts {
          if !action.key.isEmpty { form.label(action.rawValue + "   " + action.key) }
        } else {
          form.button(action.rawValue) {
            done()
            DispatchQueue.main.async { w.present(action, rows) }
          }
        }
      }
      return
    }
    guard let row = rows.first else { return }
    switch tool {
    case .schedule:
      form.append(TaskDateEditor(rows.count == 1 ? row.taskDate : nil) { change("schedule", $0.map(TaskValue.taskDate)) })
    case .reminder:
      var date = Date()
      form.date(date) { date = $0 }
      form.button("Save", primary: true) { w.setReminder(rows, to: date); done() }
      form.button("Clear") { w.setReminder(rows, to: nil); done() }
    case .priority:
      for glyph in TaskPriorityGlyph.allCases {
        form.button(glyph.title) { change("priority", glyph == .none ? nil : .number(glyph.rawValue)) }
      }
    case .status:
      for stage in w.availableStages(for: rows) { form.button(stage.name, stage.symbol) { change("stage", .stage(stage)) } }
    case .move:
      for option in w.destinationOptions() {
        form.button(option.title, option.systemImage) { change("project", option.id == "__inbox__" ? nil : .project(option.id)) }
      }
    case .tag:
      for tag in w.catalog.labels() {
        let applied = rows.allSatisfy { $0.tagIDs?.contains(tag.id) == true }
        form.button(tag.name, applied ? "checkmark" : "tag") {
          if w.organize(rows, applied ? "untag" : "tag", name: tag.id) { done() }
        }
      }
      form.button("Manage labels") { done(); w.managingLabels = true }
    case .preview:
      form.label(row.name, heading: true)
      form.label(row.body)
    case .history: form.addHistory(w: w, row: row)
    case .checklist, .promote:
      form.button(tool.rawValue, primary: true) {
        if w.restructure(row, tool == .promote ? "promote" : "checklist") { done() }
      }
    case .github:
      form.editGitHub(w, row: row, done: done)
    case .rename, .child, .createRelated, .createParent, .createBlocked, .createBlocking:
      var value = tool == .rename ? row.title : ""
      form.text("Task title", value: value) { value = $0 }
      form.button("Save", primary: true) {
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
      let candidates = w.items.filter { !$0.trashed && $0.id != row.id }
      for target in candidates where tool != .release || row.dependencies?.contains(target.id.uuidString) == true {
        form.button(target.name) {
          if tool == .release { change("release", .project(target.id.uuidString)) }
          else if tool == .parentOf {
            if w.connectTasks([target], to: row, tool: .parent) { done() }
          } else if w.connectTasks(rows, to: target, tool: tool) { done() }
        }
      }
    case .graph, .commands, .shortcuts: break
    }
  }
}

extension TaskForm {
  func addHistory(w: TaskList, row: Todo) {
    if let created = row.created { label("Created  " + created.formatted()) }
    for event in (row.activity ?? []).reversed() {
      let before = w.describeActivityValue(event.from, key: event.key, task: row)
      let after = w.describeActivityValue(event.to, key: event.key, task: row)
      label(event.at.formatted() + "  " + w.activityFieldLabel(event.key) + "  " + before + " → " + after)
    }
  }
}

final class TaskActivityPopover: TaskFormController {
  init(w: TaskList, row: Todo) {
    super.init(nibName: nil, bundle: nil)
    form.label("Activity", heading: true)
    form.addHistory(w: w, row: row)
    form.button("Done") { [weak self] in self?.close() }
  }
  required init?(coder: NSCoder) { nil }
}

final class TaskCommentsSection: TaskForm {
  private let w: TaskList
  private let id: UUID
  private var editor = DraftEditor()
  private let history = TaskForm()
  private let presenter = AttachmentPresenter<Todo>()
  private var observation: AnyCancellable?
  private var draft = ""
  private var files: [String: Data]?
  private var media: DraftMedia?
  private var comments: [TaskComment] = []

  init(w: TaskList, row: Todo) {
    self.w = w
    self.id = row.id
    super.init()
    configure(row)
    observation = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
      guard let self, let current = self.w.item(self.id) else { return }
      self.refreshHistory(current)
    }
  }
  private func configure(_ row: Todo) {
    clear()
    append(history)
    refreshHistory(row)
    if !row.trashed && !w.isReadOnly(id) {
      let writing = DraftWritingView(w: w, editor: editor, text: draft, media: media, files: files,
        placeholder: String(localized: "Write a comment…")) { [weak self] text, media, files in
          self?.draft = text
          self?.media = media
          self?.files = files
        }
      append(writing)
      writing.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
      #if os(macOS)
      editor.owner.view.submitDraft = { [weak self] in self?.post() }
      let controls = NSStackView()
      controls.orientation = .horizontal
      controls.addArrangedSubview(DraftPaperclip(w: w, editor: editor))
      controls.addArrangedSubview(DesktopButton("arrow.up.circle.fill", label: "Post", tint: Kind.tasks.tint) { [weak self] in self?.post() })
      #else
      let controls = UIStackView()
      controls.addArrangedSubview(DraftPaperclip(w: w, editor: editor))
      controls.addArrangedSubview(UIButton(type: .system, primaryAction: UIAction(title: "Post") { [weak self] _ in self?.post() }))
      #endif
      append(controls, height: HaruMetrics.controlHeight)
    }
  }
  private func post() {
    guard let row = w.item(id), w.addComment(draft, to: row, files: files ?? [:], media: media) else { return }
    draft = ""
    files = nil
    media = nil
    editor = DraftEditor()
    configure(w.item(id) ?? row)
  }
  private func refreshHistory(_ row: Todo) {
    let entries = (row.comments ?? []).sorted { $0.at < $1.at }
    guard entries != comments else { return }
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
      if !row.trashed && !w.isReadOnly(id) {
        history.button("Delete comment", "trash") { [weak w] in w?.deleteComment(comment.id, from: row) }
      }
    }
  }
  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { fatalError("Programmatic comments") }
  #endif
}
#endif
