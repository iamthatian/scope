#if TASKS
  import SwiftUI
  struct TaskCriteria: View {
    @Binding var criteria: SearchFilter
    let catalog: Catalog
    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        Divider()
        Text("Conditions").font(.headline)
        if criteria.rule != nil {
          RuleGroup(
            rule: Binding(
              get: { criteria.rule ?? TaskRule(children: []) }, set: { criteria.rule = $0 }),
            catalog: catalog, depth: 0)
          HaruButton("Clear all conditions", role: .destructive) { criteria.rule = nil }
        } else {
          NativePanel("Add custom condition") {
            criteria.rule = TaskRule(op: "all", children: [TaskRule()])
          }
        }
      }
    }
  }
  private struct RuleGroup: View {
    @Binding var rule: TaskRule
    let catalog: Catalog
    let depth: Int
    private var addItems: [NativeChoice.Item] {
      var items = [NativeChoice.Item(title: "Condition", symbol: "plus") { rule.children?.append(TaskRule()) }]
      if depth < 3 {
        items.append(.init(title: "Group", symbol: "rectangle.stack.badge.plus") {
          rule.children?.append(TaskRule(op: "any", children: [TaskRule()]))
        })
      }
      return items
    }
    var members: Binding<[TaskRule]> {
      Binding(get: { rule.children ?? [] }, set: { rule.children = $0 })
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text("Match")
            .font(HaruTypography.propertyLabel)
            .foregroundStyle(HaruColors.textSecondary)
          NativePanel([.segments("Match", ["All", "Any"], rule.op == "any" ? 1 : 0) {
            rule.op = $0 == 0 ? "all" : "any"
          }]).frame(maxWidth: 128)
          Spacer(minLength: 0)
          NativeChoice(label: "Add", title: "", symbol: "plus", items: addItems)
            .haruTooltip(String(localized: "Add")).frame(width: 32)
        }
        ForEach(members) { $child in
          HStack(alignment: .top, spacing: 6) {
            if child.exclude {
              Text("Not").font(.caption.bold()).foregroundStyle(HaruColors.statusWaiting).padding(.top, 4)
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
            NativeChoice(label: "Condition options", title: "", symbol: "ellipsis.circle", items: [
              .init(title: "Exclude", checked: child.exclude) { [id = child.id] in
                guard let index = rule.children?.firstIndex(where: { $0.id == id }) else { return }
                rule.children?[index].exclude.toggle()
              },
              .init(title: "Remove") { [id = child.id] in rule.children?.removeAll { $0.id == id } }
            ])
            .haruTooltip(String(localized: "Condition options")).accessibilityLabel("Condition options").frame(width: 24)
          }
        }
      }.padding(.vertical, 6)
    }
  }
  private struct RuleField: View {
    @Binding var rule: TaskRule
    let catalog: Catalog
    let fields = [
      "available", "blocked", "blocking", "waiting", "recurring", "parent", "subtask", "tag", "status",
      "collectionID", "milestoneID", "priority", "effort", "duration", "reserved", "date",
      "modified",
    ]
    let names = [
      "Available", "Blocked", "Blocking others", "Waiting", "Recurring", "Has subtasks", "Is a subtask", "Label",
      "Status", "List", "Milestone", "Priority", "Effort", "Estimate", "Reserved minutes", "Due date", "Last modified",
    ]
    var stages: [Stage] {
      var seen = Set<String>()
      return (Stage.standard + catalog.groups(.project).flatMap { $0.planning?.stages ?? [] })
        .filter { seen.insert($0.id).inserted }
    }
    var body: some View {
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 6) { fieldsView }.fixedSize(horizontal: true, vertical: false)
        VStack(alignment: .leading, spacing: 6) { fieldsView }
      }.labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
    }
    @ViewBuilder var fieldsView: some View {
      let fieldOptions = fields.indices.map { i in
        HaruSelectionOption(id: fields[i], title: names[i])
      }
      HaruSelect(
        label: "Field",
        selection: rule.field,
        options: fieldOptions,
        variant: .subtle,
        scale: .compact,
        popoverID: "rule-field-\(rule.id)"
      ) { nextField in
        rule.field = nextField
        rule.op = "is"
        switch nextField {
        case "priority", "effort": rule.value = "3"
        case "duration", "reserved": rule.value = "15"
        case "status": rule.value = "ready"
        case "planned", "date", "start", "modified": rule.value = "0"
        default: rule.value = ""
        }
      }
      switch rule.field {
      case "priority", "duration", "reserved", "effort":
        let compareOptions: [HaruSelectionOption<String>] = [
          .init(id: "is", title: "Is"),
          .init(id: "min", title: "At least"),
          .init(id: "max", title: "At most"),
          .init(id: "empty", title: "Unset"),
        ]
        HaruSelect(
          label: "Compare",
          selection: rule.op,
          options: compareOptions,
          variant: .subtle,
          scale: .compact,
          popoverID: "rule-cmp-\(rule.id)",
          popoverWidth: 160
        ) { rule.op = $0 }
        if rule.op != "empty" {
          if rule.field == "priority" {
            let prioOptions: [HaruSelectionOption<String>] = [
              .init(id: "3", title: "High", taskPriorityGlyph: .high, color: HaruColors.priorityHigh),
              .init(id: "2", title: "Medium", taskPriorityGlyph: .medium, color: HaruColors.priorityMedium),
              .init(id: "1", title: "Low", taskPriorityGlyph: .low, color: HaruColors.textPrimary),
            ]
            HaruSelect(
              label: "Priority",
              selection: rule.value,
              options: prioOptions,
              variant: .subtle,
              scale: .compact,
              popoverID: "rule-prio-\(rule.id)",
              popoverWidth: 150
            ) { rule.value = $0 }
          } else {
            HaruNumberField(
              title: ["duration", "reserved"].contains(rule.field) ? "Minutes" : "Points",
              value: Double(Int(rule.value) ?? 0),
              range: 0...9999,
              unit: ["duration", "reserved"].contains(rule.field) ? "m" : "pt",
              variant: .subtle,
              scale: .compact
            ) { rule.value = String(Int($0)) }
              .frame(width: 96)
          }
        }
      case "planned", "date", "start", "modified":
        let whenOptions: [HaruSelectionOption<String>] = [
          .init(id: "is", title: "On"),
          .init(id: "before", title: "Before"),
          .init(id: "through", title: "On or before"),
          .init(id: "after", title: "After"),
          .init(id: "empty", title: "Unset"),
        ]
        HaruSelect(
          label: "When",
          selection: rule.op,
          options: whenOptions,
          variant: .subtle,
          scale: .compact,
          popoverID: "rule-when-\(rule.id)",
          popoverWidth: 170
        ) { rule.op = $0 }
        if rule.op != "empty" {
          let n = Int(rule.value) ?? 0
          HaruNumberField(
            title: "Days offset",
            value: Double(n),
            range: -365...365,
            unit: "d",
            showSteppers: true,
            variant: .subtle,
            scale: .compact
          ) { rule.value = String(Int($0)) }
            .frame(width: 170)
        }
      case "tag", "collectionID":
        let refOptions = catalog.groups(rule.field == "tag" ? .tag : .project).map { p in
          HaruSelectionOption(id: p.id, title: catalog.label(p.id))
        }
        HaruReferencePicker(
          label: rule.field == "tag" ? "Label" : "Project",
          selection: rule.value.isEmpty ? nil : rule.value,
          options: refOptions,
          placeholder: "Choose…",
          variant: .subtle,
          scale: .compact,
          popoverID: "rule-ref-\(rule.id)"
        ) { rule.value = $0 }
      case "status":
        let stageOptions = stages.map { s in
          HaruSelectionOption(id: s.id, title: s.name, systemImage: s.symbol, color: s.tint)
        }
        HaruSelect(
          label: "Stage",
          selection: rule.value,
          options: stageOptions,
          variant: .subtle,
          scale: .compact,
          popoverID: "rule-stage-\(rule.id)"
        ) { rule.value = $0 }
      case "milestoneID":
        let milestoneOptions = catalog.groups(.project).flatMap { p in
          (p.planning?.milestones ?? []).map { m in
            HaruSelectionOption(id: m.id, title: p.name + " / " + m.name, systemImage: "diamond")
          }
        }
        HaruReferencePicker(
          label: "Milestone",
          selection: rule.value.isEmpty ? nil : rule.value,
          options: milestoneOptions,
          placeholder: "Choose…",
          variant: .subtle,
          scale: .compact,
          popoverID: "rule-milestone-\(rule.id)"
        ) { rule.value = $0 }
      default: EmptyView()
      }
    }
  }
#endif
