#if TASKS
import Foundation

final class TaskCriteria: TaskForm {
  private var criteria: SearchFilter
  private let catalog: Catalog
  private let changed: (SearchFilter) -> Void

  init(criteria: SearchFilter, catalog: Catalog, changed: @escaping (SearchFilter) -> Void) {
    self.criteria = criteria
    self.catalog = catalog
    self.changed = changed
    super.init()
    refresh()
  }
  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { fatalError("Programmatic criteria") }
  #endif

  private func refresh() {
    clear()
    label(String(localized: "Conditions"), heading: true)
    if let rule = criteria.rule {
      append(
        TaskCondition(rule: rule, catalog: catalog, depth: 0) { [weak self] in self?.set($0) })
      button(String(localized: "Clear all conditions"), "trash") { [weak self] in
        self?.set(nil)
        self?.refresh()
      }
    } else {
      button(String(localized: "Add custom condition"), "plus") { [weak self] in
        self?.set(TaskRule(op: "all", children: [TaskRule()]))
        self?.refresh()
      }
    }
  }
  private func set(_ rule: TaskRule?) {
    criteria.rule = rule
    changed(criteria)
  }
}

private final class TaskCondition: TaskForm {
  private var rule: TaskRule
  private let catalog: Catalog
  private let depth: Int
  private let changed: (TaskRule) -> Void
  init(rule: TaskRule, catalog: Catalog, depth: Int, changed: @escaping (TaskRule) -> Void) {
    self.rule = rule
    self.catalog = catalog
    self.depth = depth
    self.changed = changed
    super.init()
    refresh()
  }
  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { fatalError("Programmatic conditions") }
  #endif
  private func edit(redraw: Bool = true, _ body: (inout TaskRule) -> Void) {
    body(&rule)
    changed(rule)
    if redraw { refresh() }
  }

  private func refresh() {
    clear()
    if let children = rule.children {
      choice(
        String(localized: "Match"),
        [String(localized: "Match all"), String(localized: "Match any")],
        index: rule.op == "any" ? 1 : 0
      ) { [weak self] i in
        self?.edit(redraw: false) { $0.op = i == 1 ? "any" : "all" }
      }
      for (index, child) in children.enumerated() {
        append(
          TaskCondition(rule: child, catalog: catalog, depth: depth + 1) { [weak self] updated in
            self?.edit(redraw: false) { $0.children?[index] = updated }
          })
        button(child.exclude ? String(localized: "Include") : String(localized: "Exclude"), "minus.circle") {
          [weak self] in self?.edit { $0.children?[index].exclude.toggle() }
        }
        button(String(localized: "Remove condition"), "trash") { [weak self] in
          self?.edit { $0.children?.remove(at: index) }
        }
      }
      button(String(localized: "Add condition"), "plus") { [weak self] in
        self?.edit { $0.children?.append(TaskRule()) }
      }
      if depth < 3 {
        button(String(localized: "Add group"), "rectangle.stack.badge.plus") { [weak self] in
          self?.edit { $0.children?.append(TaskRule(op: "any", children: [TaskRule()])) }
        }
      }
      return
    }
    let fields = [
      "available", "blocked", "blocking", "waiting", "recurring", "parent", "subtask", "tag", "status",
      "collectionID", "milestoneID", "priority", "effort", "duration", "reserved", "date", "modified",
    ]
    let names = [
      String(localized: "Available"), String(localized: "Blocked"),
      String(localized: "Blocking others"), String(localized: "Waiting"),
      String(localized: "Recurring"), String(localized: "Has subtasks"),
      String(localized: "Is a subtask"), String(localized: "Label"), String(localized: "Status"),
      String(localized: "List"), String(localized: "Milestone"), String(localized: "Priority"),
      String(localized: "Effort"), String(localized: "Estimate"),
      String(localized: "Reserved minutes"), String(localized: "Due date"),
      String(localized: "Last modified"),
    ]
    choice(
      String(localized: "Field"), names, index: fields.firstIndex(of: rule.field) ?? 0
    ) { [weak self] i in
      self?.edit { rule in
        rule.field = fields[i]
        rule.op = "is"
        rule.value = switch rule.field {
        case "priority", "effort": "3"
        case "duration", "reserved": "15"
        case "status": "ready"
        case "date", "modified", "start", "planned": "0"
        default: ""
        }
      }
    }
    var values: [(String, String)] = []
    switch rule.field {
    case "priority", "duration", "reserved", "effort", "date", "modified", "start", "planned":
      let date = ["date", "modified", "start", "planned"].contains(rule.field)
      let operators = date ? ["is", "before", "through", "after", "empty"] : ["is", "min", "max", "empty"]
      let options = date
        ? [
          String(localized: "On"), String(localized: "Before"), String(localized: "On or before"),
          String(localized: "After"), String(localized: "Unset"),
        ]
        : [
          String(localized: "Is"), String(localized: "At least"), String(localized: "At most"),
          String(localized: "Unset"),
        ]
      choice(
        String(localized: "Operator"), options, index: operators.firstIndex(of: rule.op) ?? 0
      ) { [weak self] i in self?.edit { $0.op = operators[i] } }
      if rule.op == "empty" { return }
      if rule.field == "priority" {
        values = [
          ("3", String(localized: "High")), ("2", String(localized: "Medium")),
          ("1", String(localized: "Low")),
        ]
      } else {
        let label = date ? String(localized: "Days from today") : String(localized: "Amount")
        text(label, value: rule.value) { [weak self] value in
          if let n = Int(value) { self?.edit(redraw: false) { $0.value = String(n) } }
        }
      }
    case "tag", "collectionID":
      values = catalog.groups(rule.field == "tag" ? .tag : .project).map { ($0.id, $0.name) }
    case "status":
      var seen = Set<String>()
      values = (Stage.standard + catalog.groups(.project).flatMap { $0.planning?.stages ?? [] })
        .filter { seen.insert($0.id).inserted }.map { ($0.id, $0.name) }
    case "milestoneID":
      values = catalog.groups(.project).flatMap { p in
        (p.planning?.milestones ?? []).map { ($0.id, p.name + " / " + $0.name) }
      }
    default: break
    }
    if !values.isEmpty {
      let choices = [("", String(localized: "Choose…"))] + values
      choice(
        String(localized: "Value"), choices.map { $0.1 },
        index: choices.firstIndex { $0.0 == rule.value } ?? 0
      ) { [weak self] i in
        self?.edit(redraw: false) { $0.value = choices[i].0 }
      }
    }
  }
}
#endif
