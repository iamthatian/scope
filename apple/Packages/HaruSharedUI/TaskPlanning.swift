#if TASKS
  import SwiftUI

  private final class RuleDraft: ObservableObject {
    @Published var rule: RepeatRule
    init(_ existing: RepeatRule?, _ proposed: Date?) {
      let date = existing?.cursor ?? proposed ?? Date()
      rule = existing ?? RepeatRule(anchor: date, cursor: date)
      rule.anchor = date
    }
  }
  struct RepeatEditor: View {
    @ObservedObject var w: TaskList
    let repeating: Bool
    let project: Bool
    let apply: (RepeatRule?) -> Bool
    @StateObject private var draft: RuleDraft
    @Environment(\.dismiss) private var dismiss
    init(w: TaskList, task: Todo) {
      self.w = w
      project = false
      repeating = task.recurrence != nil
      apply = { rule in w.change([task], "repeat", rule.map(TaskValue.rule)) }
      _draft = StateObject(wrappedValue: RuleDraft(task.recurrence, task.planned ?? task.date))
    }
    init(w: TaskList, group: CollectionRecord) {
      self.w = w
      project = true
      repeating = group.recurrence != nil
      apply = { rule in
        var updated = group
        updated.recurrence = rule
        return w.saveGroup(updated)
      }
      _draft = StateObject(wrappedValue: RuleDraft(group.recurrence, nil))
    }
    var body: some View {
      NavigationStack {
        Form {
          DatePicker("First occurrence", selection: $draft.rule.anchor)
          Picker("Repeat", selection: $draft.rule.unit) {
            Text("Days").tag("day")
            Text("Weeks").tag("week")
            Text("Selected weekdays").tag("weekdays")
            Text("Months").tag("month")
            Text("Last " + draft.rule.anchor.formatted(.dateTime.weekday(.wide)) + " of the month")
              .tag("lastWeekday")
            Text("Years").tag("year")
          }
          if draft.rule.unit == "year", let calendar = draft.rule.calendar {
            LabeledContent("Calendar", value: calendar)
          }
          if draft.rule.unit == "weekdays" {
            HStack {
              ForEach(0..<7, id: \.self) { i in
                let bit = 1 << i
                Button(Calendar.current.shortWeekdaySymbols[(i + 1) % 7]) {
                  draft.rule.days ^= bit
                }.tint(draft.rule.days & bit == 0 ? Color.secondary : Color.accentColor)
              }
            }.buttonStyle(.borderedProminent).controlSize(.small)
          } else {
            Stepper("Interval  \(draft.rule.interval)", value: $draft.rule.interval, in: 1...999)
          }
          Toggle("Count from completion", isOn: $draft.rule.after)
          Toggle("Reset checklist", isOn: $draft.rule.reset)
          if let count = draft.rule.limit {
            Stepper(
              "Occurrences  \(count)",
              value: Binding(get: { draft.rule.limit ?? 1 }, set: { draft.rule.limit = $0 }),
              in: 1...99999)
            Button("Remove count limit") { draft.rule.limit = nil }
          } else {
            Button("Limit occurrences") { draft.rule.limit = 5 }
          }
          if let end = draft.rule.until {
            DatePicker(
              "Through",
              selection: Binding(
                get: { end.addingTimeInterval(-1) },
                set: { draft.rule.until = Calendar.current.dateInterval(of: .day, for: $0)?.end }),
              displayedComponents: .date)
            Button("Remove end date") { draft.rule.until = nil }
          } else {
            Button("Set end date") {
              draft.rule.until =
                Calendar.current.dateInterval(of: .day, for: draft.rule.anchor)?.end
            }
          }
          Text(draft.rule.zone).foregroundStyle(.secondary)
          if repeating {
            Button("Stop repeating", role: .destructive) {
              if apply(nil) { dismiss() }
            }
          }
          if let error = w.error { Text(error).foregroundStyle(.red) }
        }.formStyle(.grouped).navigationTitle(project ? "Repeat project" : "Repeat task")
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
              Button("Save") {
                var rule = draft.rule
                if rule.unit != "year" { rule.calendar = nil }
                if rule.unit == "weekdays" { rule.interval = 1 }
                rule.index = 0
                rule.cursor = rule.anchor
                if apply(rule) { dismiss() }
              }.disabled(
                draft.rule.days == 0 || (draft.rule.until.map { $0 <= draft.rule.anchor } ?? false))
            }
          }
      }
      #if os(macOS)
        .frame(width: 460, height: 500)
      #endif
    }
  }

  struct NewFromTemplate: View {
    @ObservedObject var w: TaskList
    var body: some View {
      if !w.templates.isEmpty {
        Menu {
          ForEach(w.templates) { t in
            Button(t.name, systemImage: t.projectTemplate == true ? "folder" : "checklist") {
              w.template(t.id, revision: t.revision, saving: false)
            }
          }
          Divider()
          Menu("Remove template") {
            ForEach(w.templates) { t in
              Button(t.name, role: .destructive) {
                var next = t
                next.removed = true
                w.saveGroup(next)
              }
            }
          }
        } label: {
          Label("New from template", systemImage: "doc.on.doc")
        }.labelStyle(.iconOnly).fixedSize().help("New from template")
      }
    }
  }
  struct BatchBar: View {
    @ObservedObject var w: TaskList
    private var rows: [Todo] { w.visible.filter { w.selection.contains($0.id) } }
    private var controls: some View {
      Group {
        Button("Select all") { w.selection = Set(w.visible.map(\.id)) }
        Menu("Plan") {
          Button("Today") { w.change(rows, "schedule", .date(Date())) }
          if let next = Calendar.current.date(byAdding: .day, value: 1, to: Date()) {
            Button("Tomorrow") { w.change(rows, "schedule", .date(next)) }
          }
          Button("Clear planned date") { w.change(rows, "schedule") }
        }.disabled(rows.isEmpty)
        Menu("Move") {
          Button("Inbox") { w.change(rows, "project") }
          ForEach(w.catalog.groups(.project)) { group in
            Button(group.name) { w.change(rows, "project", .project(group.id)) }
          }
        }.disabled(rows.isEmpty)
        Menu("More", systemImage: "ellipsis.circle") {
          Button(w.scope == .done ? "Reopen" : w.scope == .canceled ? "Restore" : "Complete") {
            w.change(
              rows, "stage",
              .stage(Stage.standard[w.scope == .done || w.scope == .canceled ? 1 : 3]))
          }
          ForEach(
            [TaskTool.priority, .status, .deadline, .schedule, .require, .release], id: \.self
          ) { tool in
            Button(tool.rawValue + "…") { w.present(tool, rows) }
          }
          TagActions(library: w, rows: rows)
          Button("Move to Trash", role: .destructive) { w.change(rows, "trash") }
        }.labelStyle(.iconOnly).menuIndicator(.hidden).disabled(rows.isEmpty)
      }.fixedSize()
    }
    private var count: some View { Text("\(rows.count) selected").font(.headline) }
    private var end: some View { Button("End selection") { w.endSelection() } }
    var body: some View {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          count
          Spacer()
          controls
          end
        }
        VStack(spacing: 10) {
          HStack {
            count
            Spacer()
            end
          }
          HStack(spacing: 14) {
            controls
            Spacer()
          }
        }
        VStack(alignment: .leading) {
          count
          controls
          end
        }
      }.buttonStyle(.borderless)
    }
  }
#endif
#if TASKS
  struct TaskOptions: View {
    @ObservedObject var w: TaskList
    let row: Todo
    var body: some View {
      if row.canceled != nil {
        Button("Restore task") { w.change([row], "restore") }
      } else if row.completed == nil {
        if row.focusStart != nil {
          Button("Stop focus timer") { w.change([row], "stop") }
        } else {
          Menu("Start Pomodoro") {
            ForEach([15, 25, 45, 60], id: \.self) { minutes in
              Button("\(minutes) min × 4") {
                if w.change([row], "focus", .number(minutes)) { w.review = .focus }
              }
            }
          }
          Button("Start focus timer") { w.change([row], "focus") }
        }
        Button("Repeat…") { w.repeatTask = row }
        if row.recurrence != nil { Button("Skip occurrence") { w.change([row], "skip") } }
        Button(row.waiting == true ? "Stop waiting" : "Mark waiting") {
          w.binding(row, \.waiting).wrappedValue = row.waiting != true
        }
        Button(row.someday == true ? "Remove from Someday" : "Someday") {
          w.binding(row, \.someday).wrappedValue = row.someday != true
        }
        Button("Add subtask…") { w.present(.child, [row]) }
        Button("Link task…") { w.present(.require, [row]) }
        Menu("Organize task") {
          Button("GitHub link…") { w.present(.github, [row]) }
          Button("Change parent…") { w.present(.parent, [row]) }
          if row.parentID != nil { Button("Remove parent") { w.change([row], "parent") } }
          Button("Convert checklist to subtasks…") { w.present(.checklist, [row]) }
          Button("Convert to project…") { w.present(.promote, [row]) }
          Button("Save task and subtasks as template") {
            w.template(row.id.uuidString, revision: row.revision, saving: true)
          }
          Button("Merge into another task…") { w.present(.merge, [row]) }
        }
        if w.scope == .today || !w.group.isEmpty {
          Button("Move up") { w.move(row, -1) }
          Button("Move down") { w.move(row, 1) }
        }
        Button("Cancel task") { w.change([row], "cancel") }
      }
      if let sessions = row.sessions, !sessions.isEmpty {
        Menu("Work sessions") {
          ForEach(sessions.indices.reversed(), id: \.self) { i in
            let session = sessions[i]
            Text(
              session.start.formatted() + " · "
                + Duration.seconds(session.end.timeIntervalSince(session.start)).formatted(
                  .time(pattern: .hourMinuteSecond)))
          }
        }
      }
      if let history = row.history, !history.isEmpty {
        Menu("Occurrence history") {
          ForEach(history.indices.reversed(), id: \.self) { i in
            let event = history[i]
            Text(
              event.scheduled.formatted(date: .abbreviated, time: .omitted)
                + (event.skipped ? " • Skipped " : " • Done ") + event.at.formatted())
          }
        }
      }
    }
  }
#endif

#if TASKS
  struct ProjectOptions: View {
    @ObservedObject var w: TaskList
    let group: CollectionRecord
    var body: some View {
      Menu {
        Button("Project overview…") { w.overview = group }
        Button("Project board") { w.review = .board }
        Toggle(
          "Sequential",
          isOn: Binding(
            get: { group.sequential == true },
            set: { on in
              var next = group
              next.sequential = on
              w.saveGroup(next)
            }))
        Button("Duplicate project") { w.projectAction(group, copy: true) }
        Button("Save project as template") {
          w.template(group.id, revision: group.revision, saving: true)
        }
        Button("Repeat project…") { w.repeatProject = group }
        if let rule = group.recurrence {
          Text(
            "Cycle \(rule.index+1) • " + rule.cursor.formatted(date: .abbreviated, time: .omitted))
          Button("Finish cycle and advance") { w.projectAction(group, copy: false) }
        }
      } label: {
        Label("Project options", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
      }
      .disabled(group.revision == 0)
    }
  }

  private final class PropertyState: ObservableObject { @Published var open = false }
  struct TaskProperties: View {
    @ObservedObject var w: TaskList
    let row: Todo
    @StateObject private var state = PropertyState()
    func field(_ path: WritableKeyPath<Todo, String?>) -> Binding<String> {
      let b = w.binding(row, path)
      return Binding(get: { b.wrappedValue ?? "" }, set: { b.wrappedValue = $0.isEmpty ? nil : $0 })
    }
    var body: some View {
      Button("Properties", systemImage: "slider.horizontal.3") { state.open = true }.popover(
        isPresented: $state.open
      ) {
        VStack(alignment: .leading, spacing: 12) {
          TextField("Section", text: field(\.section))
          Menu {
            ForEach(w.project(row)?.stages ?? Stage.standard) { s in
              Button(s.name, systemImage: s.symbol) {
                if w.change([row], "stage", .stage(s)) { state.open = false }
              }
            }
          } label: {
            Label(w.stage(row).name, systemImage: w.stage(row).symbol)
          }
          if let milestones = w.project(row)?.milestones, !milestones.isEmpty {
            Picker("Milestone", selection: w.binding(row, \.milestoneID)) {
              Text("None").tag(nil as String?)
              ForEach(milestones) { m in Text(m.name).tag(Optional(m.id)) }
            }
          } else if row.milestone == true {
            Button("Remove milestone flag") { w.binding(row, \.milestone).wrappedValue = nil }
          }
          Picker("Effort", selection: w.binding(row, \.effort)) {
            Text("None").tag(nil as Int?)
            let scale =
              w.project(row)?.scale == "Fibonacci" ? [1, 2, 3, 5, 8, 13] : [1, 2, 3, 4, 5]
            ForEach(Array(Set(scale + [row.effort].compactMap { $0 })).sorted(), id: \.self) {
              Text("\($0)").tag(Optional($0))
            }
          }
          if let changes = row.activity, !changes.isEmpty {
            Button("Activity…") {
              state.open = false
              w.present(.history, [row])
            }
          }
        }.textFieldStyle(.roundedBorder).padding().frame(idealWidth: 300)
      }
    }
  }
#endif
