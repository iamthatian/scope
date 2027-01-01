import SwiftUI

#if TASKS
  struct ProjectRules: View {
    @Binding var plan: ProjectPlan
    @ProjectOverviewState private var expanded: String?
    private let triggers = [
      ("entered", "Stage changes"), ("priority", "Priority changes"),
      ("deadline", "Due date is set"),
      ("unblocked", "Last blocker clears"), ("completed", "Task is completed"),
      ("githubMerged", "Pull request merges"), ("githubCompleted", "Issue is completed"),
      ("githubReopened", "GitHub item reopens"),
    ]
    private let effects = [
      ("move", "Move to stage"), ("priority", "Set priority"), ("complete", "Complete task"),
      ("pin", "Pin"), ("unpin", "Unpin"), ("focus", "Start focus"), ("stop", "Stop focus"),
      ("remindAfter", "Remind after"), ("duration", "Set estimate"), ("wait", "Mark waiting"), ("resume", "Clear waiting"),
      ("clearDeadline", "Clear due date"),
    ]
    private var rules: Binding<[ProjectRule]> {
      Binding(get: { plan.automations ?? [] }, set: { plan.automations = $0.isEmpty ? nil : $0 })
    }
    private func property(_ kind: String) -> String {
      switch kind {
      case "move", "complete": return "stage"
      case "focus", "stop": return "timer"
      case "wait", "resume": return "waiting"
      case "pin", "unpin": return "pinned"
      default: return kind
      }
    }
    private func available(_ rule: ProjectRule, except current: UUID? = nil) -> [(String, String)] {
      let used = Set(rule.actions.filter { $0.id != current }.map { property($0.kind) })
      return effects.filter { effect in
        !used.contains(property(effect.0))
          && (rule.trigger != "completed"
            || !["move", "complete", "wait", "focus"].contains(effect.0))
      }
    }
    private func actionTitle(_ action: TaskRuleAction) -> String {
      if action.kind == "move",
        let stage = plan.stages.first(where: { $0.id == action.destination })
      {
        return "Move to " + stage.name
      }
      if action.kind == "remindAfter" { return "Remind after \(action.minutes ?? 30) min" }
      if action.kind == "duration" { return "Estimate \(action.minutes ?? 30) min" }
      if action.kind == "priority" {
        return ["Clear priority", "Low priority", "Medium priority", "High priority"].enumerated()
          .first { $0.offset == action.priority }?.element ?? "Set priority"
      }
      return effects.first { $0.0 == action.kind }?.1 ?? action.kind
    }
    private func newAction(_ kind: String) -> TaskRuleAction {
      TaskRuleAction(
        kind: kind, destination: kind == "move" ? plan.stages.first?.id : nil,
        priority: kind == "priority" ? 2 : nil, minutes: ["duration", "remindAfter"].contains(kind) ? 30 : nil)
    }
    var body: some View {
      Section {
        ForEach(rules) { $rule in
          DisclosureGroup(
            isExpanded: Binding(
              get: { expanded == rule.id }, set: { expanded = $0 ? rule.id : nil }
            )
          ) {
            Toggle("Enabled", isOn: $rule.enabled)
            HaruPropertyRow(label: "When", labelWidth: 112) {
              let triggerOptions = triggers.map { pair in
                let ineligible = pair.0 == "completed"
                  && rule.actions.contains { ["move", "complete", "wait", "focus"].contains($0.kind) }
                return HaruSelectionOption(
                  id: pair.0,
                  title: pair.1,
                  isEnabled: !ineligible,
                  disabledReason: ineligible ? "Incompatible with stage/focus actions" : nil
                )
              }
              HaruSelect(
                label: "When",
                selection: rule.trigger,
                options: triggerOptions,
                variant: .subtle,
                scale: .compact,
                popoverID: "rule-trigger-\(rule.id)"
              ) { rule.trigger = $0 }
            }
            HaruPropertyRow(label: "If stage is", labelWidth: 112) {
              let stageOptions: [HaruSelectionOption<String>] =
                [HaruSelectionOption(id: "__any__", title: "Any")]
                + plan.stages.map { HaruSelectionOption(id: $0.id, title: $0.name) }
              HaruSelect(
                label: "If stage is",
                selection: rule.stage ?? "__any__",
                options: stageOptions,
                variant: .subtle,
                scale: .compact,
                popoverID: "rule-stage-\(rule.id)"
              ) { rule.stage = $0 == "__any__" ? nil : $0 }
            }
            HaruPropertyRow(label: "Min priority", labelWidth: 112) {
              let minPriorityOptions: [HaruSelectionOption<Int>] = [
                .init(id: 0, title: "Any"),
                .init(id: 1, title: "Low", taskPriorityGlyph: .low),
                .init(id: 2, title: "Medium", taskPriorityGlyph: .medium),
                .init(id: 3, title: "High", taskPriorityGlyph: .high),
              ]
              HaruSelect(
                label: "Minimum priority",
                selection: rule.minimumPriority ?? 0,
                options: minPriorityOptions,
                variant: .subtle,
                scale: .compact,
                popoverID: "rule-min-priority-\(rule.id)"
              ) { rule.minimumPriority = $0 == 0 ? nil : $0 }
            }
            ForEach($rule.actions) { $action in
              HStack(spacing: 6) {
                HaruPropertyRow(label: "Then", labelWidth: 112) {
                  let effectOptions = available(rule, except: action.id).map { pair in
                    HaruSelectionOption(id: pair.0, title: pair.1)
                  }
                  HaruSelect(
                    label: "Then",
                    selection: action.kind,
                    options: effectOptions,
                    variant: .subtle,
                    scale: .compact,
                    popoverID: "rule-action-\(action.id)"
                  ) { nextKind in
                    action.kind = nextKind
                    action.destination = nextKind == "move" ? plan.stages.first?.id : nil
                    action.priority = nextKind == "priority" ? 2 : nil
                    action.minutes = ["duration", "remindAfter"].contains(nextKind) ? 30 : nil
                  }
                }
                if rule.actions.count > 1 {
                  HaruIconButton(
                    systemImage: "minus.circle",
                    label: "Remove action",
                    scale: .compact
                  ) {
                    let key = action.id
                    rule.actions.removeAll { $0.id == key }
                  }
                }
              }
              if ["duration", "remindAfter"].contains(action.kind) {
                HaruPropertyRow(label: "Minutes", labelWidth: 112) {
                  HaruNumberField(
                    title: "Minutes",
                    value: Double(action.minutes ?? 30),
                    range: 1...1440,
                    step: 5,
                    unit: "min",
                    showSteppers: true,
                    variant: .subtle,
                    scale: .compact
                  ) { action.minutes = Int($0) }
                    .frame(maxWidth: 180)
                }
              }
              if action.kind == "move" {
                HaruPropertyRow(label: "Stage", labelWidth: 112) {
                  let destOptions = plan.stages.map { HaruSelectionOption(id: $0.id, title: $0.name) }
                  HaruSelect(
                    label: "Stage",
                    selection: action.destination,
                    options: destOptions,
                    variant: .subtle,
                    scale: .compact,
                    popoverID: "rule-dest-\(action.id)"
                  ) { action.destination = $0 }
                }
              }
              if action.kind == "priority" {
                HaruPropertyRow(label: "Priority", labelWidth: 112) {
                  let prioOptions: [HaruSelectionOption<Int>] = [
                    .init(id: 0, title: "None", taskPriorityGlyph: TaskPriorityGlyph.none),
                    .init(id: 1, title: "Low", taskPriorityGlyph: .low),
                    .init(id: 2, title: "Medium", taskPriorityGlyph: .medium),
                    .init(id: 3, title: "High", taskPriorityGlyph: .high),
                  ]
                  HaruSelect(
                    label: "Priority",
                    selection: action.priority ?? 0,
                    options: prioOptions,
                    variant: .subtle,
                    scale: .compact,
                    popoverID: "rule-prio-\(action.id)"
                  ) { action.priority = $0 }
                }
              }
            }
            HaruActionPopover {
              ForEach(available(rule), id: \.0) { effect in
                HaruButton(verbatim: effect.1) { rule.actions.append(newAction(effect.0)) }
              }
            } label: {
              Label("Add action", systemImage: "plus")
            }
            .haruTooltip(String(localized: "Add action")).disabled(rule.actions.count >= 8 || available(rule).isEmpty)
            if let index = rules.wrappedValue.firstIndex(where: { $0.id == rule.id }),
              rules.wrappedValue.count > 1
            {
              HStack(spacing: 6) {
                Button {
                  rules.wrappedValue.swapAt(index, index - 1)
                } label: {
                  Label("Earlier", systemImage: "arrow.up")
                }
                .buttonStyle(.haru(.ghost, scale: .compact))
                .haruTooltip(String(localized: "Earlier"))
                .disabled(index == 0)
                Button {
                  rules.wrappedValue.swapAt(index, index + 1)
                } label: {
                  Label("Later", systemImage: "arrow.down")
                }
                .buttonStyle(.haru(.ghost, scale: .compact))
                .haruTooltip(String(localized: "Later"))
                .disabled(index + 1 == rules.wrappedValue.count)
              }
            }
            HaruButton("Delete rule", role: .destructive) {
              let key = rule.id
              rules.wrappedValue.removeAll { $0.id == key }
            }
            .buttonStyle(.haru(.destructive, scale: .compact))
          } label: {
            VStack(alignment: .leading) {
              Text(triggers.first { $0.0 == rule.trigger }?.1 ?? "Rule")
              Text(rule.enabled ? rule.actions.map(actionTitle).joined(separator: ", ") : "Paused")
                .font(.caption).foregroundStyle(.secondary)
            }
          }
        }
        HaruActionPopover {
          ForEach(triggers, id: \.0) { pair in
            HaruButton(verbatim: pair.1) {
              let initial =
                ["githubMerged", "githubCompleted"].contains(pair.0) ? "complete" : "pin"
              let rule = ProjectRule(trigger: pair.0, actions: [newAction(initial)])
              rules.wrappedValue.append(rule)
              expanded = rule.id
            }
          }
        } label: {
          Label("Add rule", systemImage: "plus")
        }
        .haruTooltip(String(localized: "Add rule"))
        .disabled(rules.wrappedValue.count >= 64)
      } header: {
        Text("Project rules")
      } footer: {
        if !rules.wrappedValue.isEmpty {
          Text(
            "Rules run from top to bottom. Later rules can override earlier actions. GitHub events require a watched link."
          )
        }
      }
    }
  }
#endif
