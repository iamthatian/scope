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
      switch color {
      case "orange": .orange
      case "gray": .secondary
      case "purple": .purple
      case "blue": .blue
      case "red": .red
      default: Kind.tasks.tint
      }
    }
  }
  enum TaskTool: String, CaseIterable {
    case commands = "Commands"
    case preview = "Preview"
    case child = "Add subtask"
    case parent = "Change parent"
    case priority = "Priority"
    case status = "Status"
    case schedule = "Plan for"
    case deadline = "Deadline"
    case move = "Move to project"
    case tag = "Tags"
    case require = "Blocked by"
    case blocks = "Blocks"
    case related = "Related"
    case release = "Remove blocker"
    case merge = "Merge into"
    case checklist = "Convert checklist"
    case promote = "Convert to project"
    case github = "GitHub link"
    case history = "Activity"
    case shortcuts = "Keyboard shortcuts"
    var key: String {
      switch self {
      case .commands: "⌘ K"
      case .priority: "P"
      case .schedule: "D"
      case .move: "M"
      case .status: "S"
      case .tag: "T"
      case .preview: "Space"
      case .child: "⇧ Return"
      case .shortcuts: "?"
      default: ""
      }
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
          ? visible.filter { selection.contains($0.id) }
          : [item(selected ?? highlighted)].compactMap { $0 })
      guard rows.allSatisfy({ !$0.trashed }) || tool == .shortcuts else { return }
      panel = TaskPanel(tool: tool, rows: rows)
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
      content.sheet(item: $w.panel) { p in TaskChooser(w: w, panel: p, tool: p.tool) }
        .sheet(item: $w.overview) { p in
          ProjectOverview(w: w, project: p, plan: p.planning ?? ProjectPlan())
        }
    }
  }

  struct TaskProgress: View {
    @ObservedObject var w: TaskList
    let row: Todo
    var body: some View {
      if let c = w.plan.children?[row.id.uuidString], c.count == 2 {
        Button {
          if !w.folded.insert(row.id).inserted { w.folded.remove(row.id) }
        } label: {
          Label(
            "\(c[0])/\(c[1])",
            systemImage: w.folded.contains(row.id) ? "chevron.right" : "chevron.down"
          )
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(.vertical, 3)
        }.buttonStyle(.borderless).accessibilityLabel(
          "\(c[0]) of \(c[1]) subtasks complete. Toggle subtasks")
      }
    }
  }

  struct TaskConnections: View {
    @ObservedObject var w: TaskList
    let row: Todo
    let open: (Todo) -> Void
    @PlanningState private var graph = false
    var children: [Todo] {
      w.items.filter { !$0.trashed && $0.parentID == row.id.uuidString }.sorted {
        ($0.position ?? Int.max, $0.name) < ($1.position ?? Int.max, $1.name)
      }
    }
    var related: [Todo] {
      let ids = Set(row.links.filter { $0.target.domain == .tasks }.map(\.target.id))
      return w.items.filter { other in
        !other.trashed && other.id != row.id
          && (ids.contains(other.id) || other.links.contains { $0.target == row.ref }
            || row.body.contains(other.referenceText) || other.body.contains(row.referenceText)
            || other.duplicateOf == row.id.uuidString)
      }
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        if let ref = GitHubReference(row.githubURL ?? "") {
          Button { w.present(.github, [row]) } label: {
            Label {
              Text(ref.label)
              if let state = row.githubState, row.githubWatch == true {
                Text(state.capitalized).foregroundStyle(.secondary)
              }
            } icon: {
              Image(systemName: ref.pull ? "arrow.triangle.merge" : "circle.dotted")
            }
          }.foregroundStyle(Kind.tasks.tint)
        }
        Button("Explore connections", systemImage: "arrow.triangle.branch") { graph = true }
          .foregroundStyle(Kind.tasks.tint)
          .disabled(row.revision == 0 || row.trashed)
          .sheet(isPresented: $graph) { GraphSheet(w: w, focus: row.id, projection: .dependencies) }
        if let p = row.parentID { link("Parent", p) }
        if let p = row.duplicateOf { link("Original", p) }
        ForEach(row.dependencies ?? [], id: \.self) { id in
          if w.plan.dependencyConflicts?[row.id.uuidString]?.contains(id) == true {
            link("Cycle · ignored", id)
          } else {
            link(w.item(UUID(uuidString: id))?.completed == nil ? "Blocked by" : "Resolved", id)
          }
        }
        ForEach(w.plan.reverse?[row.id.uuidString] ?? [], id: \.self) { id in
          link(row.completed == nil ? "Blocks" : "Unblocked", id.uuidString)
        }
        ForEach(related) { r in
          link(r.duplicateOf == nil ? "Related" : "Duplicate", r.id.uuidString)
        }
        let tasks = children
        if !tasks.isEmpty {
          DisclosureGroup {
            ForEach(tasks) { child in
              HStack {
                Button {
                  _ = w.change([child], "toggle")
                } label: {
                  Image(systemName: child.completed == nil ? "circle" : "checkmark.circle.fill")
                }.disabled(child.canceled != nil).accessibilityLabel("Toggle " + child.name)
                Button(child.name) { open(child) }.strikethrough(child.completed != nil)
                Spacer()
              }.padding(.vertical, 4)
            }
            Toggle(
              "Complete when all subtasks finish",
              isOn: Binding(
                get: { row.autoFinish == true },
                set: { w.binding(row, \.autoFinish).wrappedValue = $0 })
            ).font(.callout)
            Button("Add subtask", systemImage: "plus") { w.present(.child, [row]) }
          } label: {
            let c = w.plan.children?[row.id.uuidString] ?? [0, 0]
            Text("Subtasks   \(c[0])/\(c[1])").font(.callout.weight(.medium))
          }
        }
      }.buttonStyle(.plain)
    }
    @ViewBuilder func link(_ title: String, _ key: String) -> some View {
      let task = w.item(UUID(uuidString: key))
      HStack(alignment: .firstTextBaseline) {
        Text(title).font(.caption).foregroundStyle(.secondary)
        Button(task?.name ?? "Unavailable") { if let task { open(task) } }.foregroundStyle(
          Kind.tasks.tint
        ).disabled(task == nil)
        Spacer()
        if let task,
          let direct = row.links.first(where: { $0.target == task.ref && $0.relation == .related }),
          title == "Related"
        {
          Button {
            w.organize([row], "unlink", name: direct.id.uuidString)
          } label: {
            Image(systemName: "xmark")
          }.accessibilityLabel("Remove related task")
        }
        if (row.dependencies ?? []).contains(key) {
          Button {
            w.change([row], "release", .project(key))
          } label: {
            Image(systemName: "xmark")
          }.accessibilityLabel("Remove dependency")
        }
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
        !exclude.contains(task.id) && !task.trashed && matches(task.name)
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
                DispatchQueue.main.async { w.review = view }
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
          ? [.priority, .status, .schedule, .deadline, .move, .tag, .require, .release, .shortcuts]
          : TaskTool.allCases.filter { $0 != .commands }
      return tools.filter { matches($0.rawValue) }
    }
    var search: Bool {
      [.commands, .child, .parent, .move, .tag, .require, .release, .blocks, .related, .merge]
        .contains(tool)
    }
    func matches(_ name: String) -> Bool { query.isEmpty || name.localizedStandardContains(query) }
    func show(_ next: TaskTool) {
      query = ""
      cursor = 0
      tool = next
      typing = search
      date = (next == .deadline ? one?.date : one?.planned) ?? Date()
    }
    var listCount: Int {
      switch tool {
      case .priority: return 4
      case .status: return stages.count
      case .commands, .tag, .move: return choices.count
      case .blocks, .require, .related, .release, .parent, .merge: return candidates.count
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
      } else if tool == .child, let one,
        !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        w.subtaskTitle = query
        w.subtaskParent = one.id
        w.addSubtask()
        if w.subtaskParent == nil { dismiss() }
      } else if [.parent, .blocks, .related, .require, .release, .merge].contains(tool),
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
            HStack {
              Image(systemName: tool == .child ? "plus" : "magnifyingglass").foregroundStyle(
                .secondary)
              TextField(tool == .child ? "Subtask name" : "Search", text: $query).textFieldStyle(
                .plain
              ).focused($typing).onSubmit(submit)
              if tool == .child { Button("Add", action: submit).disabled(query.isEmpty) }
            }.padding(12).background(.quaternary, in: .rect(cornerRadius: 10)).padding(.horizontal)
              .padding(.bottom, 8)
          }
          if tool != .child {
            ScrollViewReader { reader in
              List { content }.listStyle(.plain).buttonStyle(.plain)
                .onChange(of: cursor) { reader.scrollTo(cursor, anchor: .center) }
            }
          }
          if let error = w.error { Text(error).font(.callout).foregroundStyle(.red).padding() }
        }.navigationTitle(tool.rawValue)
          .onChange(of: query) { cursor = 0 }
          .onChange(of: tool) { cursor = 0 }
          #if os(macOS)
            .onMoveCommand { direction in
              if direction == .down { step(1) } else if direction == .up { step(-1) }
            }
            .background {
              if tool == .priority || tool == .status {
                Button("Apply", action: submit).keyboardShortcut(.defaultAction).hidden()
              }
            }
          #endif
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if panel.tool == .commands && tool != .commands {
              ToolbarItem(placement: .primaryAction) { Button("Commands") { show(.commands) } }
            }
          }
          .onAppear {
            typing = search
            date = (tool == .deadline ? one?.date : one?.planned) ?? Date()
          }
          .confirmationDialog(
            "Merge into \(original?.name ?? "original")?",
            isPresented: Binding(get: { original != nil }, set: { if !$0 { original = nil } }),
            presenting: original
          ) { target in
            Button("Merge", role: .destructive) {
              if let one, w.restructure(one, "merge", target: target) { dismiss() }
            }
          } message: { _ in
            Text(
              "Append the description, transfer subtasks and redirect dependents. The duplicate stays in Canceled."
            )
          }
      }
      #if os(macOS)
        .frame(width: 450, height: tool == .child ? 150 : 400)
      #else
        .presentationDetents(tool == .child ? [.height(180)] : [.medium, .large])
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
          }.id(i).listRowBackground(mark(cursor == i))
        }
      case .shortcuts:
        LabeledContent("Move / extend selection", value: "↑ ↓  /  ⇧ ↑ ↓")
        LabeledContent("Open / close", value: "Return  /  Esc")
        ForEach(TaskTool.allCases.filter { !$0.key.isEmpty }, id: \.self) { option in
          LabeledContent(option.rawValue, value: option.key)
        }
      case .schedule, .deadline:
        DatePicker("Day", selection: $date, displayedComponents: .date).datePickerStyle(.graphical)
        HStack {
          Button("Clear") { change(tool == .deadline ? "deadline" : "schedule") }
          Spacer()
          Button("Apply") { change(tool == .deadline ? "deadline" : "schedule", .date(date)) }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        }
      case .priority:
        ForEach(0...3, id: \.self) { i in
          Button(["None", "Low", "Medium", "High"][i]) {
            change("priority", i == 0 ? nil : .number(i))
          }.id(i).listRowBackground(mark(cursor == i))
        }
      case .status:
        ForEach(Array(stages.enumerated()), id: \.element.id) { i, s in
          Button {
            change("stage", .stage(s))
          } label: {
            Label(s.name, systemImage: s.symbol).foregroundStyle(s.tint)
          }.id(i).listRowBackground(mark(cursor == i))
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
            Text(e.key.capitalized + "  " + describe(e.from, e.key) + " → " + describe(e.to, e.key))
          }
        }
      case .promote, .checklist:
        Text(
          tool == .promote
            ? "Create a project with this task and its subtasks. Their links and history stay intact."
            : "Move unchecked list items into subtasks. Checked items and other text stay in the description."
        )
        Button(tool.rawValue) {
          if let one, w.restructure(one, tool == .promote ? "promote" : "checklist") { dismiss() }
        }.buttonStyle(.borderedProminent)
      case .child: EmptyView()
      default:
        if [.require, .blocks, .related].contains(tool), rows.count == 1 {
          Picker("Relation", selection: $tool) {
            ForEach([TaskTool.require, .blocks, .related], id: \.self) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.segmented)
        }
        if candidates.isEmpty { Text("No matching tasks").foregroundStyle(.secondary) }
        ForEach(Array(candidates.enumerated()), id: \.element.id) { i, task in
          Button {
            pick(task)
          } label: {
            VStack(alignment: .leading) {
              Text(task.name)
              if let p = task.collectionID {
                Text(w.catalog.label(p)).foregroundStyle(.secondary).font(.caption)
              }
            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
          }.id(i).listRowBackground(mark(cursor == i))
        }
      }
    }
    func describe(_ raw: String, _ key: String) -> String {
      if raw == "null" { return "None" }
      if ["date", "planned", "completed", "canceled"].contains(key), let n = Double(raw) {
        return Date(timeIntervalSinceReferenceDate: n).formatted(date: .abbreviated, time: .omitted)
      }
      let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
      if let ids = try? JSONDecoder().decode([UUID].self, from: Data(raw.utf8)) {
        return ids.compactMap { w.item($0)?.name }.joined(separator: ", ")
      }
      if let id = UUID(uuidString: name), let task = w.item(id) { return task.name }
      if let milestone = one.flatMap({ w.project($0)?.milestones.first { $0.id == name } }) {
        return milestone.name
      }
      return w.catalog.paths[name] ?? one.flatMap {
        w.project($0)?.stages.first { $0.id == name }?.name
      } ?? Stage.standard.first { $0.id == name }?.name ?? name
    }
  }
#endif
