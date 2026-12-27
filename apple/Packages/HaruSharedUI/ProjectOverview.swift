#if TASKS
  import SwiftUI

  typealias ProjectOverviewState<Value> = SwiftUI.State<Value>
  import Charts
  struct ProjectOverview: View {
    @ObservedObject var w: TaskList
    let project: CollectionRecord
    @ProjectOverviewState var plan: ProjectPlan
    @Environment(\.dismiss) private var dismiss
    @ProjectOverviewState private var page = 0
    @ProjectOverviewState private var warning = ""
    @ProjectOverviewState private var insights: ProjectInsights?
    @Environment(\.openURL) private var openURL
    var body: some View {
      NavigationStack {
        VStack(spacing: 0) {
          Picker("Project", selection: $page) {
            Text("Overview").tag(0)
            Text("Milestones").tag(1)
            Text("Workflow").tag(2)
          }.pickerStyle(.segmented).labelsHidden().padding()
          Form {
            if page == 0 { summary } else if page == 1 { milestones } else { workflow }
          }.formStyle(.grouped)
          if !warning.isEmpty { Text(warning).foregroundStyle(.red).padding() }
        }.navigationTitle(project.name)
          .onAppear {
            do {
              insights = try TaskAccess.report(day: Date(), visible: []).insights?[project.id]
            } catch { warning = error.localizedDescription }
          }
          .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
              Button("Save") {
                var updated = project
                updated.planning = plan
                if w.saveGroup(updated) {
                  dismiss()
                } else {
                  warning = w.error ?? "Reopen this project to refresh."
                }
              }
            }
          }
      }
      #if os(macOS)
        .frame(width: 520, height: 580)
      #endif
    }
    @ViewBuilder var summary: some View {
      Section {
        VStack(alignment: .leading, spacing: 10) {
          Text(project.name).font(.system(.title2, design: .serif, weight: .semibold))
          TextField("Add a short project summary", text: $plan.summary, axis: .vertical)
            .labelsHidden().textFieldStyle(.plain).lineLimit(1...6)
          if let n = w.plan.progress[project.id] {
            ProgressView(value: Double(n[0]), total: Double(max(1, n[1]))).tint(Kind.tasks.tint)
            HStack {
              Text("\(n[0]) of \(n[1]) tasks")
              Spacer()
              if let e = w.plan.effort?[project.id], e != n { Text("\(e[0]) of \(e[1]) points") }
            }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
          }
        }.padding(.vertical, 6)
      }
      Section {
        Picker("Status", selection: $plan.status) {
          ForEach(["Planned", "Active", "Paused", "Completed", "Canceled"], id: \.self) { Text($0) }
        }
        Picker("Health", selection: $plan.health) {
          ForEach(["On track", "At risk", "Off track"], id: \.self) { Text($0) }
        }
        Picker("Priority", selection: $plan.priority) {
          ForEach(0...3, id: \.self) { i in Text(["None", "Low", "Medium", "High"][i]).tag(i) }
        }
        TextField("Labels", text: $plan.labels, prompt: Text("Optional"))
        date("Start", $plan.start)
        date("Target", $plan.target)
      }
      if let insights {
        Section {
          DisclosureGroup("Progress and estimates") {
            TaskInsights(info: insights, stages: plan.stages)
          }
        }
      }
      if plan.status == "Completed"
        || (w.plan.progress[project.id].map { $0[0] > 0 && $0[0] == $0[1] } ?? false)
      {
        Section {
          Button("Reflect in Journal", systemImage: "book.closed") {
            if let url = URL(string: "haru-journal://reflect/project") {
              openURL(url) { opened in
                if !opened { warning = "Open Haru Journal on this device to start a reflection." }
              }
            }
          }
        } footer: {
          Text("Opens a private draft with three prompts. Project data stays in Tasks.")
        }
      }
      Section("Project note") {
        TextField("Paste a Haru Notes link", text: $plan.note)
        if let url = URL(string: plan.note), url.scheme == "haru-notes", url.host == "note",
          UUID(uuidString: url.lastPathComponent) != nil
        {
          Button("Open in Notes", systemImage: "arrow.up.right") { openURL(url) }
        }
      }
      let others = w.catalog.groups(.project).filter { $0.id != project.id && $0.revision > 0 }
      if !others.isEmpty {
        Section {
          DisclosureGroup("Depends on  ·  \(plan.requires.count)") {
            ForEach(others) { p in
              Toggle(
                p.name,
                isOn: Binding(
                  get: { plan.requires.contains(p.id) },
                  set: { on in
                    plan.requires.removeAll { $0 == p.id }
                    if on { plan.requires.append(p.id) }
                  }))
            }
          }
          ForEach(others.filter { $0.planning?.requires.contains(project.id) == true }) { p in
            LabeledContent("Blocks", value: p.name)
          }
        }
      }
    }
    func date(_ title: String, _ binding: Binding<Date?>) -> some View {
      HStack {
        if let d = binding.wrappedValue {
          DatePicker(
            title,
            selection: Binding(
              get: { binding.wrappedValue ?? d }, set: { binding.wrappedValue = $0 }),
            displayedComponents: .date)
          Button("Clear") { binding.wrappedValue = nil }.buttonStyle(.borderless)
        } else {
          Button("Set " + title.lowercased() + " date") { binding.wrappedValue = Date() }
        }
      }
    }
    func progress(_ n: [Int], _ unit: String) -> some View {
      ProgressView("\(n[0]) of \(n[1]) \(unit)", value: Double(n[0]), total: Double(max(1, n[1])))
        .font(.callout.monospacedDigit())
    }
    @ViewBuilder var milestones: some View {
      if plan.milestones.isEmpty {
        Text("Group tasks around a target, then assign them from task properties.").foregroundStyle(
          .secondary)
      }
      ForEach($plan.milestones) { $m in
        Section {
          TextField("Milestone name", text: $m.name)
          date("Target", $m.target)
          let n = w.plan.milestones?[m.id] ?? [0, 0]
          progress(n, "tasks")
          if !w.items.contains(where: { $0.milestoneID == m.id }) {
            Button("Remove milestone", role: .destructive) {
              let id = m.id
              plan.milestones.removeAll { $0.id == id }
            }
          }
        }
      }
      Button("Add milestone", systemImage: "plus") { plan.milestones.append(Milestone()) }
    }
    @ViewBuilder var workflow: some View {
      Section {
        ForEach($plan.stages) { $s in
          DisclosureGroup {
            TextField("Name", text: $s.name)
            Picker("Category", selection: $s.category) {
              ForEach(Stage.standard) { cat in Text(cat.name).tag(cat.category) }
            }.disabled(Stage.standard.contains { $0.id == s.id })
            Picker("Color", selection: $s.color) {
              ForEach(["mint", "blue", "orange", "purple", "gray", "red"], id: \.self) {
                Text($0.capitalized).tag($0)
              }
            }
            Toggle("Hide on board", isOn: $s.hidden)
            HStack {
              if let index = plan.stages.firstIndex(where: { $0.id == s.id }) {
                Button("Earlier", systemImage: "arrow.up") { plan.stages.swapAt(index, index - 1) }
                  .disabled(index == 0)
                Button("Later", systemImage: "arrow.down") { plan.stages.swapAt(index, index + 1) }
                  .disabled(index + 1 == plan.stages.count)
              }
              if !Stage.standard.contains(where: { $0.id == s.id })
                && !w.items.contains(where: { $0.status == s.id })
                && plan.rules?.contains(where: { $0.stage == s.id }) != true
                && plan.automations?.contains(where: { rule in
                  rule.stage == s.id || rule.actions.contains { $0.destination == s.id }
                }) != true
              {
                Button("Remove", role: .destructive) {
                  let id = s.id
                  plan.stages.removeAll { $0.id == id }
                }
              }
            }.buttonStyle(.borderless)
          } label: {
            Label(s.name.isEmpty ? "New stage" : s.name, systemImage: s.symbol).foregroundStyle(
              s.tint)
          }
        }
        Button("Add stage", systemImage: "plus") {
          plan.stages.append(Stage(name: "", category: "started"))
        }
      } footer: {
        Text(
          "New tasks use the first Ready stage. Completed and canceled stages update the task and its progress."
        )
      }
      Section {
        Picker("Effort scale", selection: $plan.scale) {
          Text("1 to 5").tag(nil as String?)
          Text("1, 2, 3, 5, 8, 13").tag(Optional("Fibonacci"))
        }
      }
      ProjectRules(plan: $plan)
      if plan.rules?.isEmpty == false { StageRulesEditor(plan: $plan) }
      Section("Project defaults") {
        Toggle("Start focus when work begins", isOn: $plan.startFocus)
        Toggle("Move unblocked tasks to Ready", isOn: $plan.readyOnUnblock)
        Picker("Show deadlines in Today", selection: $plan.deadlineLead) {
          Text("On the due date").tag(nil as Int?)
          Text("1 day early").tag(Optional(1))
          ForEach([2, 3, 7], id: \.self) { Text("\($0) days early").tag(Optional($0)) }
        }
        Picker("Hide finished cards after", selection: $plan.archiveDays) {
          Text("Never").tag(0)
          ForEach([7, 14, 30, 90], id: \.self) { Text("\($0) days").tag($0) }
        }
      }
    }
  }
#endif

#if TASKS
  private struct StageRulesEditor: View {
    @Binding var plan: ProjectPlan
    private var stages: [Stage] {
      plan.stages.filter { !["done", "canceled"].contains($0.category) }
    }
    private var rules: Binding<[StageRule]> {
      Binding(get: { plan.rules ?? [] }, set: { plan.rules = $0 })
    }
    var body: some View {
      Section {
        ForEach(rules) { $rule in
          VStack(alignment: .leading) {
            Picker("When moved to", selection: $rule.stage) {
              ForEach(stages) { Text($0.name).tag($0.id) }
            }
            Picker("Then set", selection: $rule.action) {
              Text("Priority").tag("priority")
              Text("Estimate").tag("duration")
              Text("Waiting").tag("waiting")
              Text("Focus timer").tag("focus")
            }.onChange(of: rule.action) {
              rule.amount = rule.action == "duration" ? 30 : 1
            }
            switch rule.action {
            case "duration":
              Stepper("\(rule.amount) minutes", value: $rule.amount, in: 1...1440)
            case "priority":
              Picker("Priority", selection: $rule.amount) {
                Text("None").tag(0)
                Text("Low").tag(1)
                Text("Medium").tag(2)
                Text("High").tag(3)
              }
            default:
              Picker("Value", selection: $rule.amount) {
                Text(rule.action == "focus" ? "Start" : "On").tag(1)
                Text(rule.action == "focus" ? "Stop" : "Off").tag(0)
              }
            }
            Button("Remove rule", role: .destructive) {
              let id = rule.id
              plan.rules?.removeAll { $0.id == id }
            }.buttonStyle(.borderless)
          }
        }
      } header: {
        Text("Existing stage rules")
      } footer: {
        Text(
          "Rules run when you move a task into an open stage. Undo reverses the move and the changes together."
        )
      }
    }
  }
#endif
