import SwiftUI

#if TASKS
  struct ProjectRules: View {
    @Binding var plan: ProjectPlan
    @ProjectOverviewState private var expanded: String?
    private let triggers = [
      ("entered", "Stage changes"), ("priority", "Priority changes"),
      ("planned", "Planned date is set"), ("deadline", "Deadline is set"),
      ("unblocked", "Last blocker clears"), ("completed", "Task is completed"),
      ("githubMerged", "Pull request merges"), ("githubCompleted", "Issue is completed"),
      ("githubReopened", "GitHub item reopens"),
    ]
    private let effects = [
      ("move", "Move to stage"), ("priority", "Set priority"), ("complete", "Complete task"),
      ("pin", "Pin"), ("unpin", "Unpin"), ("focus", "Start focus"), ("stop", "Stop focus"),
      ("remindAfter", "Remind after"), ("duration", "Set estimate"), ("wait", "Mark waiting"), ("resume", "Clear waiting"),
      ("clearPlan", "Clear planned date"), ("clearDeadline", "Clear deadline"),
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
            Picker("When", selection: $rule.trigger) {
              ForEach(triggers, id: \.0) { pair in
                Text(pair.1).tag(pair.0).disabled(pair.0 == "completed" &&
                  rule.actions.contains { ["move", "complete", "wait", "focus"].contains($0.kind) })
              }
            }
            Picker("If stage is", selection: $rule.stage) {
              Text("Any").tag(nil as String?)
              ForEach(plan.stages) { s in Text(s.name).tag(Optional(s.id)) }
            }
            Picker("Minimum priority", selection: $rule.minimumPriority) {
              Text("Any").tag(nil as Int?)
              ForEach(1...3, id: \.self) { i in
                Text(["", "Low", "Medium", "High"][i]).tag(Optional(i))
              }
            }
            ForEach($rule.actions) { $action in
              HStack {
                Picker("Then", selection: $action.kind) {
                  ForEach(available(rule, except: action.id), id: \.0) { pair in
                    Text(pair.1).tag(pair.0)
                  }
                }.onChange(of: action.kind) {
                  action.destination = action.kind == "move" ? plan.stages.first?.id : nil
                  action.priority = action.kind == "priority" ? 2 : nil
                  action.minutes = ["duration", "remindAfter"].contains(action.kind) ? 30 : nil
                }
                if rule.actions.count > 1 {
                  Button(role: .destructive) {
                    let key = action.id
                    rule.actions.removeAll { $0.id == key }
                  } label: {
                    Image(systemName: "minus.circle")
                  }.accessibilityLabel("Remove action")
                }
              }
              if ["duration", "remindAfter"].contains(action.kind) {
                Stepper(
                  "\(action.minutes ?? 30) minutes",
                  value: Binding(
                    get: { action.minutes ?? 30 }, set: { action.minutes = $0 }), in: 1...1440)
              }
              if action.kind == "move" {
                Picker("Stage", selection: $action.destination) {
                  ForEach(plan.stages) { s in Text(s.name).tag(Optional(s.id)) }
                }
              }
              if action.kind == "priority" {
                Picker("Priority", selection: $action.priority) {
                  ForEach(0...3, id: \.self) { i in
                    Text(["None", "Low", "Medium", "High"][i]).tag(Optional(i))
                  }
                }
              }
            }
            Menu("Add action", systemImage: "plus") {
              ForEach(available(rule), id: \.0) { effect in
                Button(effect.1) { rule.actions.append(newAction(effect.0)) }
              }
            }.disabled(rule.actions.count >= 8 || available(rule).isEmpty)
            if let index = rules.wrappedValue.firstIndex(where: { $0.id == rule.id }),
              rules.wrappedValue.count > 1
            {
              HStack {
                Button("Earlier", systemImage: "arrow.up") {
                  rules.wrappedValue.swapAt(index, index - 1)
                }.disabled(index == 0)
                Button("Later", systemImage: "arrow.down") {
                  rules.wrappedValue.swapAt(index, index + 1)
                }.disabled(index + 1 == rules.wrappedValue.count)
              }.buttonStyle(.borderless)
            }
            Button("Delete rule", role: .destructive) {
              let key = rule.id
              rules.wrappedValue.removeAll { $0.id == key }
            }
          } label: {
            VStack(alignment: .leading) {
              Text(triggers.first { $0.0 == rule.trigger }?.1 ?? "Rule")
              Text(rule.enabled ? rule.actions.map(actionTitle).joined(separator: ", ") : "Paused")
                .font(.caption).foregroundStyle(.secondary)
            }
          }
        }
        Menu("Add rule", systemImage: "plus") {
          ForEach(triggers, id: \.0) { pair in
            Button(pair.1) {
              let initial =
                ["githubMerged", "githubCompleted"].contains(pair.0) ? "complete" : "pin"
              let rule = ProjectRule(trigger: pair.0, actions: [newAction(initial)])
              rules.wrappedValue.append(rule)
              expanded = rule.id
            }
          }
        }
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
