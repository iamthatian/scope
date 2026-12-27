#if TASKS
  import SwiftUI
  struct TaskCriteria: View {
    @Binding var criteria: SearchFilter
    let catalog: Catalog
    func preset(_ name: String, _ rules: [TaskRule]) -> some View {
      Button(name) { criteria.rule = TaskRule(op: "all", children: rules) }
    }
    var body: some View {
      Section {
        Menu("Start with a filter", systemImage: "line.3.horizontal.decrease.circle") {
          preset("Quick wins", [TaskRule(), TaskRule(field: "duration", op: "max", value: "15")])
          preset(
            "Deep work",
            [
              TaskRule(), TaskRule(field: "duration", op: "min", value: "60"),
              TaskRule(field: "priority", value: "3"),
            ])
          preset("Due within three days", [TaskRule(field: "date", op: "through", value: "3")])
          preset("Unblock others", [TaskRule(field: "blocking")])
          preset("Stale tasks", [TaskRule(field: "modified", op: "through", value: "-14")])
          preset(
            "Unplanned",
            [TaskRule(field: "planned", op: "empty"), TaskRule(field: "someday", exclude: true)])
        }
        if criteria.rule != nil {
          RuleGroup(
            rule: Binding(
              get: { criteria.rule ?? TaskRule(children: []) }, set: { criteria.rule = $0 }),
            catalog: catalog, depth: 0)
          Button("Clear conditions") { criteria.rule = nil }
        } else {
          Button("Add condition", systemImage: "plus") {
            criteria.rule = TaskRule(op: "all", children: [TaskRule()])
          }
        }
      }
      Section("Display") {
        Picker("Order", selection: $criteria.sort) {
          Text("Default").tag(nil as String?)
          ForEach(["priority", "date", "planned", "effort", "duration", "modified"], id: \.self) {
            key in Text(key == "date" ? "Deadline" : key.capitalized).tag(Optional(key))
          }
        }
        Picker("Group by", selection: $criteria.grouping) {
          Text("Default").tag(nil as String?)
          ForEach(["Status", "Priority", "Project", "Milestone"], id: \.self) {
            Text($0).tag(Optional($0))
          }
        }
        Picker("Open as", selection: $criteria.layout) {
          Text("List").tag(nil as String?)
          Text("Board").tag(Optional("Board"))
        }
        Toggle(
          "Favorite view",
          isOn: Binding(get: { criteria.favorite == true }, set: { criteria.favorite = $0 }))
      }
    }
  }
  private struct RuleGroup: View {
    @Binding var rule: TaskRule
    let catalog: Catalog
    let depth: Int
    var members: Binding<[TaskRule]> {
      Binding(get: { rule.children ?? [] }, set: { rule.children = $0 })
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Match").foregroundStyle(.secondary)
          Picker("Match", selection: $rule.op) {
            Text("All").tag("all")
            Text("Any").tag("any")
          }.pickerStyle(.segmented).labelsHidden().frame(width: 106)
          Spacer()
          Menu {
            Button("Condition", systemImage: "plus") { rule.children?.append(TaskRule()) }
            if depth < 3 {
              Button("Group", systemImage: "rectangle.stack.badge.plus") {
                rule.children?.append(TaskRule(op: "any", children: [TaskRule()]))
              }
            }
          } label: {
            Label("Add", systemImage: "plus")
          }.frame(width: 83)
        }
        ForEach(members) { $child in
          HStack(alignment: .top, spacing: 6) {
            if child.exclude {
              Text("Not").font(.caption.bold()).foregroundStyle(.orange).padding(.top, 4)
            }
            if child.children != nil {
              AnyView(RuleGroup(rule: $child, catalog: catalog, depth: depth + 1))
                .padding(.leading, 10).overlay(alignment: .leading) {
                  Rectangle().fill(Kind.tasks.tint.opacity(0.35)).frame(width: 2)
                }
            } else {
              RuleField(rule: $child, catalog: catalog)
            }
            Spacer(minLength: 0)
            Menu {
              Toggle("Exclude", isOn: $child.exclude)
              Button("Remove", role: .destructive) {
                let id = child.id
                rule.children?.removeAll { $0.id == id }
              }
            } label: {
              Image(systemName: "ellipsis.circle")
            }.accessibilityLabel("Condition options").frame(width: 24)
              #if os(macOS)
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
              #endif
          }
        }
      }.padding(.vertical, 6)
    }
  }
  private struct RuleField: View {
    @Binding var rule: TaskRule
    let catalog: Catalog
    let fields = [
      "available", "blocked", "blocking", "parent", "subtask", "someday", "tag", "status",
      "collectionID", "milestoneID", "priority", "effort", "duration", "planned", "date", "start",
      "modified",
    ]
    let names = [
      "Available", "Blocked", "Blocking others", "Has subtasks", "Is a subtask", "Someday", "Tag",
      "Status", "Project", "Milestone", "Priority", "Effort", "Minutes", "Planned", "Deadline",
      "Start", "Last modified",
    ]
    var stages: [Stage] {
      var seen = Set<String>()
      return (Stage.standard + catalog.groups(.project).flatMap { $0.planning?.stages ?? [] })
        .filter { seen.insert($0.id).inserted }
    }
    var body: some View {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 6) { fieldsView }.fixedSize(horizontal: true, vertical: false).pickerStyle(
          .menu)
        VStack(alignment: .leading, spacing: 6) { fieldsView }
      }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder var fieldsView: some View {
      Picker("Field", selection: $rule.field) {
        ForEach(fields.indices, id: \.self) { i in Text(names[i]).tag(fields[i]) }
      }.onChange(of: rule.field) {
        rule.op = "is"
        switch rule.field {
        case "priority", "effort": rule.value = "3"
        case "duration": rule.value = "15"
        case "status": rule.value = "ready"
        case "planned", "date", "start", "modified": rule.value = "0"
        default: rule.value = ""
        }
      }
      switch rule.field {
      case "priority", "duration", "effort":
        Picker("Compare", selection: $rule.op) {
          Text("Is").tag("is")
          Text("At least").tag("min")
          Text("At most").tag("max")
          Text("Unset").tag("empty")
        }
        if rule.op != "empty" {
          if rule.field == "priority" {
            Picker("Priority", selection: $rule.value) {
              Text("High").tag("3")
              Text("Medium").tag("2")
              Text("Low").tag("1")
            }
          } else {
            TextField(rule.field == "duration" ? "Minutes" : "Points", text: $rule.value)
              .textFieldStyle(.roundedBorder).frame(width: 72)
          }
        }
      case "planned", "date", "start", "modified":
        Picker("When", selection: $rule.op) {
          Text("On").tag("is")
          Text("Before").tag("before")
          Text("On or before").tag("through")
          Text("After").tag("after")
          Text("Unset").tag("empty")
        }
        if rule.op != "empty" {
          let n = Int(rule.value) ?? 0
          Stepper(
            n == 0 ? "Today" : n < 0 ? "\(-n) days ago" : "In \(n) days",
            value: Binding(get: { n }, set: { rule.value = String($0) }), in: -365...365)
        }
      case "tag", "collectionID":
        Picker("Choose", selection: $rule.value) {
          Text("Choose…").tag("")
          ForEach(catalog.groups(rule.field == "tag" ? .tag : .project)) { p in
            Text(catalog.label(p.id)).tag(p.id)
          }
        }
      case "status":
        Picker("Stage", selection: $rule.value) { ForEach(stages) { s in Text(s.name).tag(s.id) } }
      case "milestoneID":
        Picker("Milestone", selection: $rule.value) {
          Text("Choose…").tag("")
          ForEach(catalog.groups(.project)) { p in
            ForEach(p.planning?.milestones ?? []) { m in Text(p.name + " / " + m.name).tag(m.id) }
          }
        }
      default: EmptyView()
      }
    }
  }
#endif
