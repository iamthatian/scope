#if TASKS
  import SwiftUI
  typealias PlanningState<Value> = SwiftUI.State<Value>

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
    var tint: Color {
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
    case schedule = "Plan for"
    case deadline = "Due date"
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
      case .deadline: "⇧ D"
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
      if tool == .graph { showGraph(rows.first?.id); return }
      let request = TaskPanel(tool: tool, rows: rows)
      if [.require, .blocks, .related, .parent].contains(tool), !rows.isEmpty {
        connection = request
      } else {
        panel = request
      }
    }
  }
  extension View {
    func taskPanels(_ w: TaskList) -> some View {
      modifier(TaskSheets(w: w)).modifier(GitHubRefresh(w: w))
    }
  }
  private struct TaskSheets: ViewModifier {
    @ObservedObject var w: TaskList
    func body(content: Content) -> some View {
      content.sheet(item: $w.panel) { p in TaskChooser(w: w, panel: p, tool: p.tool).haruTooltipHost() }
        .overlay(alignment: .topTrailing) {
          Color.clear.frame(width: 1, height: 1)
            .haruAnchoredPopover(
              id: "task-connection-picker",
              isPresented: Binding(
                get: { w.connection != nil },
                set: { if !$0 { w.connection = nil } }
              ), edge: .bottom
            ) {
              if let request = w.connection {
                TaskConnectionPicker(w: w, rows: request.rows, tool: request.tool) {
                  w.connection = nil
                }
              }
            }
            .padding(.top, 36).padding(.trailing, 46)
        }
        .sheet(item: $w.overview) { p in
          ProjectOverview(w: w, project: p, plan: p.planning ?? ProjectPlan()).haruTooltipHost()
        }
    }
  }

  struct TaskProgress: View {
    @ObservedObject var w: TaskList
    let row: Todo
    var showCount = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
      if let c = w.plan.children?[row.id.uuidString], c.count == 2 {
        let expanded = !w.folded.contains(row.id)
        Button {
          w.toggleFold(row.id)
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "arrowtriangle.right.fill")
              .font(.system(size: 8))
              .rotationEffect(.degrees(expanded ? 90 : 0))
              .frame(width: 10, height: 10)
              .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: expanded)
            if showCount { Text("\(c[0])/\(c[1])") }
          }
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(.vertical, 3)
        }.buttonStyle(.borderless)
        .haruTooltip(String(localized: "\(c[0]) of \(c[1]) direct subtasks complete")).accessibilityLabel(
          "\(c[0]) of \(c[1]) direct subtasks complete. Toggle subtasks")
      }
    }
  }

  private struct TaskChooser: View {
    typealias TaskChooserState<Value> = SwiftUI.State<Value>
    @ObservedObject var w: TaskList
    let panel: TaskPanel
    @TaskChooserState var tool: TaskTool
    @TaskChooserState private var query = ""
    @TaskChooserState private var date = Date()
    @TaskChooserState private var original: Todo?
    @TaskChooserState private var cursor = 0
    @FocusState private var typing: Bool
    @Environment(\.dismiss) private var dismiss
    var rows: [Todo] { panel.rows }
    var one: Todo? { rows.first }
    var candidates: [Todo] {
      let exclude = Set(rows.map(\.id))
      return w.items.filter { task in
        !exclude.contains(task.id) && !task.trashed
          && (matches(task.name) || w.catalog.taskIdentifiers(for: task).contains(where: matches))
          && (tool != .release
            || rows.contains { ($0.dependencies ?? []).contains(task.id.uuidString) })
      }
    }
    struct Choice {
      let name: String
      let hint: String
      let activate: () -> Void
      init(_ name: String, _ hint: String = "", activate: @escaping () -> Void) {
        self.name = name
        self.hint = hint
        self.activate = activate
      }
    }
    var choices: [Choice] {
      var result = [Choice]()
      switch tool {
      case .commands:
        if rows.isEmpty {
          for view in ReviewView.allCases where matches(view.rawValue) {
            result.append(
              Choice(view.rawValue, "View") {
                dismiss()
                DispatchQueue.main.async { w.show(view) }
              })
          }
          for p in w.catalog.groups(.project) where matches(p.name) {
            result.append(
              Choice(p.name, "Project") {
                w.browse(group: p.id)
                dismiss()
              })
          }
        }
        for item in options { result.append(Choice(item.rawValue, item.key) { show(item) }) }
      case .move:
        if matches("Inbox") { result.append(Choice("Inbox") { change("project") }) }
        for p in w.catalog.groups(.project) where matches(p.name) {
          result.append(Choice(p.name) { change("project", .project(p.id)) })
        }
      case .tag:
        for t in w.catalog.groups(.tag) where matches(t.name) {
          let applied = rows.allSatisfy { $0.tagIDs?.contains(t.id) == true }
          result.append(
            Choice(t.name, applied ? "Remove" : "Add") {
              if w.organize(rows, applied ? "untag" : "tag", name: t.id) { dismiss() }
            })
        }
      default: break
      }
      return result
    }
    var options: [TaskTool] {
      let tools: [TaskTool] =
        rows.isEmpty
        ? [.shortcuts]
        : rows.count > 1
          ? [
            .priority, .status, .schedule, .deadline, .reminder, .move, .tag, .parent, .require,
            .release, .shortcuts,
          ]
          : TaskTool.allCases.filter { $0 != .commands }
      return tools.filter { matches($0.rawValue) }
    }
    var search: Bool {
      [
        .commands, .rename, .child, .createRelated, .createParent, .createBlocked, .createBlocking,
        .parent, .parentOf, .move, .tag, .require, .release, .blocks, .related, .merge,
      ]
      .contains(tool)
    }
    func matches(_ name: String) -> Bool { query.isEmpty || name.localizedStandardContains(query) }
    func show(_ next: TaskTool) {
      if [.graph, .require, .blocks, .related].contains(next) {
        dismiss()
        DispatchQueue.main.async { w.present(next, rows) }
        return
      }
      query = next == .rename ? (one?.title ?? "") : ""
      cursor = 0
      tool = next
      typing = search
      date =
        (next == .deadline
          ? one?.date
          : next == .reminder ? (one?.reminder ?? Date().addingTimeInterval(3600)) : one?.planned)
        ?? Date()
    }
    var listCount: Int {
      switch tool {
      case .priority: return 4
      case .status: return stages.count
      case .commands, .tag, .move: return choices.count
      case .blocks, .require, .related, .release, .parent, .parentOf, .merge:
        return candidates.count
      default: return 0
      }
    }
    var stages: [Stage] {
      Set(rows.map(\.collectionID)).count == 1
        ? one.flatMap { w.project($0)?.stages } ?? Stage.standard : Stage.standard
    }
    func step(_ delta: Int) { cursor = min(max(0, cursor + delta), max(0, listCount - 1)) }
    func mark(_ active: Bool) -> Color { active ? Kind.tasks.tint.opacity(0.13) : Color.clear }
    func change(_ cmd: String, _ value: TaskValue? = nil) {
      if w.change(rows, cmd, value) { dismiss() }
    }
    func pick(_ target: Todo) {
      guard let one else { return }
      let key = TaskValue.project(target.id.uuidString)
      switch tool {
      case .merge: original = target
      case .related:
        if let data = try? JSONEncoder().encode(target.ref),
          w.organize(rows, "link", data: String(decoding: data, as: UTF8.self))
        {
          dismiss()
        }
      case .blocks:
        if w.change([target], "require", .project(one.id.uuidString)) { dismiss() }
      case .parentOf:
        if w.change([target], "parent", .project(one.id.uuidString)) { dismiss() }
      case .parent: change("parent", key)
      case .release: change("release", key)
      default: change("require", key)
      }
    }
    func submit() {
      if [.commands, .move, .tag].contains(tool) {
        let matches = choices
        if matches.indices.contains(cursor) { matches[cursor].activate() }
      } else if tool == .priority {
        change("priority", cursor == 0 ? nil : .number(cursor))
      } else if tool == .status, stages.indices.contains(cursor) {
        change("stage", .stage(stages[cursor]))
      } else if tool == .rename, let one {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, var updated = w.item(one.id) {
          updated.title = trimmed
          w.save(updated)
          dismiss()
        }
      } else if tool.isCreationPrompt, let one,
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        let kind: TaskList.RelatedCreationKind =
          switch tool {
          case .createRelated: .related
          case .createParent: .parent
          case .createBlocked: .blocked
          case .createBlocking: .blocking
          default: .subtask
          }
        if w.createRelatedTask(title: query, from: one, kind: kind) { dismiss() }
      } else if [.parent, .parentOf, .blocks, .related, .require, .release, .merge].contains(tool),
        candidates.indices.contains(cursor)
      {
        pick(candidates[cursor])
      }
    }
    var body: some View {
      NavigationStack {
        VStack(alignment: .leading, spacing: 0) {
          if !rows.isEmpty {
            Text(rows.count == 1 ? rows[0].name : "\(rows.count) selected").font(.callout)
              .foregroundStyle(.secondary).lineLimit(1).padding(.horizontal).padding(.bottom, 10)
          }
          if search {
            let promptPlaceholder: String =
              switch tool {
              case .rename: "Task title"
              case .child: "Subtask name"
              case .createRelated: "Related task name"
              case .createParent: "Parent task name"
              case .createBlocked: "Blocked task name"
              case .createBlocking: "Blocking task name"
              default: "Search"
              }
            let isPrompt = tool.isCreationPrompt || tool == .rename
            HStack {
              Image(systemName: tool == .rename ? "pencil" : tool.isCreationPrompt ? "plus" : "magnifyingglass")
                .foregroundStyle(.secondary)
              TextField(promptPlaceholder, text: $query).textFieldStyle(
                .plain
              ).focused($typing).onSubmit(submit)
              if isPrompt {
                HaruButton(tool == .rename ? "Save" : "Add", action: submit)
                  .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
              }
            }.padding(12).background(.quaternary, in: .rect(cornerRadius: 10)).padding(.horizontal)
              .padding(.bottom, 8)
          }
          if !tool.isCreationPrompt && tool != .rename {
            ScrollViewReader { reader in
              List { content }.listStyle(.plain).buttonStyle(.plain)
                .onChange(of: cursor) { reader.scrollTo(cursor, anchor: .center) }
            }
          }
          if let error = w.error { Text(error).font(.callout).foregroundStyle(HaruColors.validationError).padding() }
        }.navigationTitle(tool.rawValue)
          .onChange(of: query) { cursor = 0 }
          .onChange(of: tool) { cursor = 0 }
          #if os(macOS)
            .onMoveCommand { direction in
              if direction == .down { step(1) } else if direction == .up { step(-1) }
            }
            .background {
              if tool == .priority || tool == .status {
                HaruButton("Apply", action: submit).keyboardShortcut(.defaultAction).hidden()
              }
            }
          #endif
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              HaruButton("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if panel.tool == .commands && tool != .commands {
              ToolbarItem(placement: .primaryAction) { HaruButton("Commands") { show(.commands) } }
            }
          }
          .onAppear {
            typing = search
            if tool == .rename { query = one?.title ?? "" }
            date =
              (tool == .deadline
                ? one?.date
                : tool == .reminder
                  ? (one?.reminder ?? Date().addingTimeInterval(3600)) : one?.planned)
              ?? Date()
          }
          .confirmationDialog(
            "Merge into \(original?.name ?? "original")?",
            isPresented: Binding(get: { original != nil }, set: { if !$0 { original = nil } }),
            presenting: original
          ) { target in
            HaruButton("Merge", role: .destructive) {
              if let one, w.restructure(one, "merge", target: target) { dismiss() }
            }
          } message: { _ in
            Text(
              "Append the description, transfer subtasks and redirect dependents. The duplicate stays in Canceled."
            )
          }
      }
      #if os(macOS)
        .frame(
          width: 450,
          height: (tool.isCreationPrompt || tool == .rename) ? 150 : 400)
      #else
        .presentationDetents(
          (tool.isCreationPrompt || tool == .rename) ? [.height(180)] : [.medium, .large])
      #endif
    }
    @ViewBuilder var content: some View {
      switch tool {
      case .commands, .move, .tag:
        let menu = choices
        if menu.isEmpty { Text("No matches").foregroundStyle(.secondary) }
        ForEach(Array(menu.enumerated()), id: \.offset) { i, item in
          Button(action: item.activate) {
            HStack {
              Text(item.name)
              Spacer()
              Text(item.hint).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
          }
          .haruTooltip(item.name).id(i).listRowBackground(mark(cursor == i))
        }
      case .shortcuts:
        LabeledContent("Move / extend selection", value: "↑ ↓  /  ⇧ ↑ ↓")
        LabeledContent("Open / close", value: "Return  /  Esc")
        LabeledContent("Favorite / Pin", value: "⌥ F")
        LabeledContent("Subscribe / Unsubscribe", value: "⇧ S")
        LabeledContent("Delete", value: "⌘ ⌫")
        ForEach(TaskTool.allCases.filter { !$0.key.isEmpty }, id: \.self) { option in
          LabeledContent(option.rawValue, value: option.key)
        }
      case .schedule, .deadline:
        HaruDatePickerContent(
          selectedDate: date,
          configuration: HaruDatePickerConfiguration(
            allowsClearing: true,
            allowsTime: false,
            allowsNaturalLanguage: true,
            presets: HaruDatePreset.standardTaskPresets,
            dismissOnSelect: true
          ),
          onClear: { change(tool == .deadline ? "deadline" : "schedule") },
          onDismiss: { dismiss() },
          onSelect: { picked in
            date = picked
            change(tool == .deadline ? "deadline" : "schedule", .date(picked))
          }
        )
      case .reminder:
        HaruDatePickerContent(
          selectedDate: date,
          configuration: .reminder,
          onClear: {
            w.setReminder(rows, to: nil)
            dismiss()
          },
          onDismiss: { dismiss() },
          onSelect: { picked in
            date = picked
            w.setReminder(rows, to: picked)
          }
        )
      case .priority:
        ForEach(0...3, id: \.self) { i in
          HaruButton(verbatim: ["None", "Low", "Medium", "High"][i]) {
            change("priority", i == 0 ? nil : .number(i))
          }.id(i).listRowBackground(mark(cursor == i))
        }
      case .status:
        ForEach(Array(stages.enumerated()), id: \.element.id) { i, s in
          Button {
            change("stage", .stage(s))
          } label: {
            Label(s.name, systemImage: s.symbol).foregroundStyle(s.tint)
          }
          .haruTooltip(s.name).id(i).listRowBackground(mark(cursor == i))
        }
      case .preview:
        if let one {
          TaskSummary(row: one, scope: w.scope)
          Text(one.body.isEmpty ? "No description" : one.body).textSelection(.enabled)
        }
      case .github:
        if let one { GitHubLinkEditor(w: w, row: one, address: one.githubURL ?? "") }
      case .history:
        let events = Array((one?.activity ?? []).reversed())
        if events.isEmpty { Text("No property changes recorded.").foregroundStyle(.secondary) }
        ForEach(events.indices, id: \.self) { i in
          let e = events[i]
          VStack(alignment: .leading) {
            Text(e.at, format: .dateTime.month().day().hour().minute()).font(.caption)
              .foregroundStyle(.secondary)
            Text(
              w.activityFieldLabel(e.key) + "  " + w.describeActivityValue(e.from, key: e.key, task: one)
                + " → " + w.describeActivityValue(e.to, key: e.key, task: one))
          }
        }
      case .promote, .checklist:
        Text(
          tool == .promote
            ? "Create a project with this task and its subtasks. Their links and history stay intact."
            : "Move unchecked list items into subtasks. Checked items and other text stay in the description."
        )
        HaruButton(verbatim: tool.rawValue) {
          if let one, w.restructure(one, tool == .promote ? "promote" : "checklist") { dismiss() }
        }.buttonStyle(.borderedProminent)
      case .child, .createRelated, .createParent, .createBlocked, .createBlocking, .rename, .graph:
        EmptyView()
      default:
        if candidates.isEmpty { Text("No matching tasks").foregroundStyle(.secondary) }
        ForEach(Array(candidates.enumerated()), id: \.element.id) { i, task in
          Button {
            pick(task)
          } label: {
            VStack(alignment: .leading) {
              if let identifier = w.catalog.identifier(for: task) {
                Text(verbatim: identifier).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
              }
              Text(task.name)
              if let p = task.collectionID {
                Text(w.catalog.label(p)).foregroundStyle(.secondary).font(.caption)
              }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
          }
          .haruTooltip(task.name).id(i).listRowBackground(mark(cursor == i))
        }
      }
    }
  }

  extension TaskList {
    func activityFieldLabel(_ key: String) -> String {
      switch key {
      case "date": return "Due date"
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

  private extension TaskComment {
    @MainActor var parts: [(text: AttributedString, fileID: String?)] {
      let doc = RichDocument(body: body, runs: runs, embeds: embeds ?? [])
      let value = doc.body as NSString
      let storage = doc.attributed()
      Formatting.paint(storage, base: EditorFont.systemFont(ofSize: 14))
      func fragment(_ range: NSRange) -> AttributedString {
        let part = storage.attributedSubstring(from: range)
        #if os(macOS)
          return (try? AttributedString(part, including: \.appKit)) ?? AttributedString(part.string)
        #else
          return (try? AttributedString(part, including: \.uiKit)) ?? AttributedString(part.string)
        #endif
      }
      var result: [(AttributedString, String?)] = []
      var offset = 0
      for embed in doc.embeds where embed.offset >= offset && embed.offset < value.length {
        guard value.character(at: embed.offset) == 0xfffc else { continue }
        if offset < embed.offset {
          result.append((fragment(NSRange(location: offset, length: embed.offset - offset)), nil))
        }
        result.append(("", embed.id))
        offset = embed.offset + 1
      }
      if offset < value.length { result.append((fragment(NSRange(location: offset, length: value.length - offset)), nil)) }
      let placed = Set((embeds ?? []).map(\.id))
      for id in attachmentIDs ?? [] where !placed.contains(id) { result.append(("", id)) }
      return result
    }
  }

  struct TaskActivitySection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var w: TaskList
    let row: Todo
    @PlanningState private var draft = ""
    @PlanningState private var files: [String: Data]?
    @PlanningState private var media: DraftMedia?
    #if os(macOS)
      @StateObject private var commentEditor = DraftEditor()
    #endif
    @StateObject private var presenter = AttachmentPresenter<Todo>()
    @PlanningState private var expandedGroups = Set<String>()
    @FocusState private var composerFocused: Bool

    private enum RawEntry {
      case created(Date)
      case change(Int, TaskEvent)
      case comment(TaskComment)

      var date: Date {
        switch self {
        case .created(let d): d
        case .change(_, let e): e.at
        case .comment(let c): c.at
        }
      }
    }

    private enum GroupedEntry: Identifiable {
      case created(Date)
      case changeGroup(id: String, events: [(Int, TaskEvent)])
      case comment(TaskComment)

      var id: String {
        switch self {
        case .created: "created"
        case .changeGroup(let id, _): id
        case .comment(let c): "comment-\(c.id)"
        }
      }
    }

    private var groupedEntries: [GroupedEntry] {
      var raw = [RawEntry]()
      if let created = row.created {
        raw.append(.created(created))
      }
      for (i, event) in (row.activity ?? []).enumerated() {
        raw.append(.change(i, event))
      }
      for comment in row.comments ?? [] {
        raw.append(.comment(comment))
      }
      raw.sort { $0.date < $1.date }

      var result = [GroupedEntry]()
      var pendingChanges = [(Int, TaskEvent)]()

      func flushChanges() {
        guard !pendingChanges.isEmpty else { return }
        let first = pendingChanges[0]
        let groupID = "changes-\(first.0)-\(first.1.at.timeIntervalSinceReferenceDate)"
        result.append(.changeGroup(id: groupID, events: pendingChanges))
        pendingChanges.removeAll()
      }

      for entry in raw {
        switch entry {
        case .created(let d):
          flushChanges()
          result.append(.created(d))
        case .change(let i, let e):
          pendingChanges.append((i, e))
        case .comment(let c):
          flushChanges()
          result.append(.comment(c))
        }
      }
      flushChanges()
      return result
    }

    private func submitComment() {
      if w.addComment(draft, to: row, files: files ?? [:], media: media) {
        media = nil
        files = nil
        draft = ""
      }
    }

    private struct SemanticChange: Identifiable {
      let id: String
      let summary: String
      let at: Date
    }

    private func semanticChanges(from events: [(Int, TaskEvent)]) -> [SemanticChange] {
      var result = [SemanticChange]()
      var i = 0
      while i < events.count {
        let (idx, event) = events[i]
        let next = i + 1 < events.count ? events[i + 1] : nil
        let isPairedCompletion: Bool = {
          guard let next, abs(next.1.at.timeIntervalSince(event.at)) <= 2 else { return false }
          let keys = Set([event.key, next.1.key])
          return keys == ["status", "completed"] || keys == ["status", "canceled"]
        }()
        if isPairedCompletion, let next {
          let pair = [event, next.1]
          if let comp = pair.first(where: { $0.key == "completed" }) {
            let becameDone = !comp.to.isEmpty
            result.append(
              SemanticChange(
                id: "sem-\(idx)",
                summary: becameDone ? "Completed" : "Reopened",
                at: next.1.at))
          } else if let canc = pair.first(where: { $0.key == "canceled" }) {
            let becameCanceled = !canc.to.isEmpty
            result.append(
              SemanticChange(
                id: "sem-\(idx)",
                summary: becameCanceled ? "Canceled" : "Restored",
                at: next.1.at))
          }
          i += 2
          continue
        }
        let summary: String = {
          if event.key == "completed" {
            return !event.to.isEmpty ? "Completed" : "Reopened"
          }
          if event.key == "canceled" {
            return !event.to.isEmpty ? "Canceled" : "Restored"
          }
          let field = w.activityFieldLabel(event.key)
          let toVal = w.describeActivityValue(event.to, key: event.key, task: row)
          if event.key == "status" {
            if toVal == "Done" { return "Completed" }
            if w.describeActivityValue(event.from, key: event.key, task: row) == "Done"
              && event.to.isEmpty
            {
              return "Reopened"
            }
          }
          if event.to.isEmpty || toVal == "None" {
            return "\(field) cleared"
          }
          if event.from.isEmpty {
            return "\(field) set to \(toVal)"
          }
          return "\(field) changed to \(toVal)"
        }()
        result.append(SemanticChange(id: "sem-\(idx)", summary: summary, at: event.at))
        i += 1
      }
      return result
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("Activity")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
          Spacer()
          if !row.trashed && (row.reminder != nil || row.placeAlert != nil || row.snoozedUntil != nil || !row.isSubscribed) {
            Button {
              w.toggleSubscribed([row])
            } label: {
              Label(
                row.isSubscribed ? "Subscribed" : "Subscribe",
                systemImage: row.isSubscribed ? "bell.fill" : "bell.slash"
              )
              .font(.caption.weight(.medium))
              .foregroundStyle(row.isSubscribed ? Kind.tasks.tint : .secondary)
            }
            .buttonStyle(.plain)
            .haruTooltip(
              row.isSubscribed ? String(localized: "Unsubscribe from task reminders") : String(localized: "Subscribe to task reminders"),
              shortcut: .init(parsing: "⇧S")
            )
          }
        }

        if !groupedEntries.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(groupedEntries) { entry in
              switch entry {
              case .created(let date):
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                  Text("Created")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                  Text("·")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                  Text(date, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .haruTooltip(date.formatted(date: .abbreviated, time: .shortened))
                }
              case .changeGroup(let groupID, let events):
                let changes = semanticChanges(from: events)
                let isExpanded = expandedGroups.contains(groupID)
                let latest = changes.last?.at ?? Date()
                VStack(alignment: .leading, spacing: 6) {
                  Button {
                    withAnimation(HaruMotion.taskChange(reduceMotion: reduceMotion)) {
                      if isExpanded {
                        expandedGroups.remove(groupID)
                      } else {
                        expandedGroups.insert(groupID)
                      }
                    }
                  } label: {
                    HStack(spacing: 6) {
                      Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 10)
                      Text(
                        changes.count == 1
                          ? (changes[0].summary)
                          : "\(changes.count) changes"
                      )
                      .font(.caption)
                      .foregroundStyle(.secondary)
                      Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                      Text(latest, format: .relative(presentation: .named))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .haruTooltip(latest.formatted(date: .abbreviated, time: .shortened))
                    }
                    .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .haruTooltip(isExpanded ? "Collapse changes" : "Expand changes")

                  if isExpanded && changes.count > 1 {
                    VStack(alignment: .leading, spacing: 5) {
                      ForEach(changes) { change in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                          Text(change.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                          Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                          Text(change.at, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .haruTooltip(change.at.formatted(date: .abbreviated, time: .shortened))
                        }
                      }
                    }
                    .padding(.leading, 16)
                  }
                }
              case .comment(let comment):
                VStack(alignment: .leading, spacing: 6) {
                  HStack(spacing: 8) {
                    Text(comment.at, format: .relative(presentation: .named))
                      .font(.caption)
                      .foregroundStyle(.secondary)
                      .haruTooltip(comment.at.formatted(date: .abbreviated, time: .shortened))
                    Spacer()
                    if !row.trashed {
                      Button {
                        w.deleteComment(comment.id, from: row)
                      } label: {
                        Image(systemName: "trash")
                          .font(.caption)
                          .foregroundStyle(.tertiary)
                      }
                      .buttonStyle(.plain)
                      .haruTooltip(String(localized: "Delete comment"))
                      .accessibilityLabel("Delete comment")
                    }
                  }
                  let parts = comment.parts
                  ForEach(parts.indices, id: \.self) { index in
                    let part = parts[index]
                    if let id = part.fileID {
                    let record = row.attachments?[id]
                    InlineAttachmentCard(attachment: AttachmentFactory.makeEmbed(
                      id: id, library: w, rowID: row.id, presenter: presenter))
                      .frame(height: record?.kind == .image || record?.kind == .video ? 200 : 82)
                    } else {
                      Text(part.text).font(.body).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                  }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(HaruColors.primaryTone(opacity: 0.03), in: .rect(cornerRadius: 8))
              }
            }
          }
        }

        if !row.trashed {
          #if os(iOS)
            DraftFileList(files: $files)
          #endif
          HStack(alignment: .bottom, spacing: 8) {
            #if os(macOS)
            DraftPaperclip(editor: commentEditor)
            DraftWritingView(w: w, editor: commentEditor, text: $draft, media: $media,
              files: $files, placeholder: String(localized: "Write a comment…"))
              .onReceive(commentEditor.owner.$focused) { composerFocused = $0 }
              .onAppear { commentEditor.owner.view.submitDraft = submitComment }
              .onDisappear { commentEditor.owner.view.submitDraft = nil }
            #else
            DraftFileButton(files: $files)
            TextField("Write a comment…", text: $draft, axis: .vertical)
              .textFieldStyle(.plain)
              .focusEffectDisabled(true)
              .lineLimit(1...6)
              .focused($composerFocused)
              .modifier(DraftFileInput(files: $files))
              .onSubmit {
                submitComment()
              }
            #endif
            Button(action: submitComment) {
              Image(systemName: "arrow.up.circle.fill")
                .font(.title3)
                .foregroundStyle(
                  files?.isEmpty != false && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? HaruColors.secondaryTone(opacity: 0.35) : Kind.tasks.tint
                )
            }
            .buttonStyle(.plain)
            .disabled(files?.isEmpty != false && draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #if os(iOS)
              .keyboardShortcut(.return, modifiers: .command)
            #endif
            .haruTooltip(String(localized: "Send comment"), shortcut: .init(parsing: "⌘↩"))
            .accessibilityLabel("Send comment")
          }
          .padding(.horizontal, 4)
          .padding(.vertical, 5)
          .background(
            HaruColors.primaryTone(opacity: composerFocused || !draft.isEmpty ? 0.05 : 0),
            in: .rect(cornerRadius: 8))
        }
      }
      .attachmentPresenter(presenter, library: w, rowID: row.id)
    }
  }
#endif
