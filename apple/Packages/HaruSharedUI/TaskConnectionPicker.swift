#if TASKS
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

  extension TaskList {
    func destinationOptions(recent: [String] = []) -> [HaruSelectionOption<String>] {
      let projects = catalog.groups(.project)
      let byID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
      let children = Dictionary(grouping: projects, by: \.parentID)
      var result = [HaruSelectionOption(id: "__inbox__", title: "Inbox", systemImage: "tray",
        color: HaruColors.textSecondary, keywords: ["받은함"])]
      var seen = Set<String>()
      func append(_ project: CollectionRecord, section: String?) {
        guard seen.insert(project.id).inserted else { return }
        result.append(HaruSelectionOption(id: project.id, title: project.name,
          systemImage: project.listIconName, color: project.listTintColor, section: section,
          parentID: project.parentID, keywords: [catalog.label(project.id)]))
      }
      for project in recent.compactMap({ byID[$0] }) { append(project, section: "Recent projects") }
      var visited = Set<String>()
      func visit(_ project: CollectionRecord) {
        guard visited.insert(project.id).inserted else { return }
        append(project, section: recent.isEmpty ? nil : "Projects")
        for child in children[project.id] ?? [] { visit(child) }
      }
      for root in children[nil] ?? [] { visit(root) }
      for project in projects where !visited.contains(project.id) { visit(project) }
      return result
    }
  }

final class TaskConnectionPicker: TaskFormController {
  let w: TaskList
  let rows: [Todo]
  let tool: TaskTool
  init(w: TaskList, rows: [Todo], tool: TaskTool, close: @escaping () -> Void) {
    self.w = w
    self.rows = rows
    self.tool = tool
    super.init(nibName: nil, bundle: nil)
    closeAction = close
  }
  required init?(coder: NSCoder) { nil }
  override func loadView() {
    super.loadView()
    form.label(tool.rawValue, heading: true)
    let results = TaskForm()
    let candidates = options
    func filter(_ value: String) {
      results.clear()
      let matches = HaruSelectionState<UUID>(query: value).filteredOptions(from: candidates)
      for item in matches.prefix(100) {
        results.button(item.title + "  " + (item.subtitle ?? "")) { [weak self] in self?.connect(item.id) }
      }
      if matches.isEmpty { results.label("No matching tasks") }
    }
    form.text(searchPlaceholder, changed: filter)
    form.button("Cancel") { [weak self] in self?.close() }
    form.append(results)
    filter("")
  }
    private var options: [HaruSelectionOption<UUID>] {
      let sources = Set(rows.map(\.id))
      let linked = Set(rows.flatMap { $0.links.filter { $0.relation == .related }.map(\.target) })
      let dependencies = Set(rows.flatMap { $0.dependencies ?? [] })
      let references = Set(rows.map(\.ref))
      let currentParents = Set(rows.compactMap { $0.parentID.flatMap(UUID.init(uuidString:)) })
      let currentDuplicates = Set(rows.compactMap { $0.duplicateOf.flatMap(UUID.init(uuidString:)) })
      return w.items.filter { candidate in
        guard !candidate.trashed, !sources.contains(candidate.id) else { return false }
        switch tool {
        case .related:
          return !linked.contains(candidate.ref)
            && !candidate.links.contains { $0.relation == .related && references.contains($0.target) }
        case .blocks:
          return !rows.contains { candidate.dependencies?.contains($0.id.uuidString) == true }
        case .parent:
          if rows.count == 1 && currentParents.contains(candidate.id) { return false }
          return !w.isDescendant(candidate.id, ofAny: sources)
        case .merge:
          return !currentDuplicates.contains(candidate.id)
        default:
          return !dependencies.contains(candidate.id.uuidString)
        }
      }.sorted { $0.modified > $1.modified }.map { task in
        HaruSelectionOption(
          id: task.id, title: task.name, subtitle: task.collectionID.map(w.catalog.label) ?? "Inbox",
          keywords: Array(w.catalog.taskIdentifiers(for: task)))
      }
    }

    private var searchPlaceholder: String {
      switch tool {
      case .require: "Find a blocking task…"
      case .blocks: "Find a task to block…"
      case .parent: "Find a parent task…"
      case .merge: "Find original task…"
      default: "Find a task…"
      }
    }

    private func connect(_ id: UUID) {
      if let target = w.item(id), w.connectTasks(rows, to: target, tool: tool) { close() }
    }
  }

  extension TaskList {
    func isDescendant(_ candidateID: UUID, ofAny ancestors: Set<UUID>) -> Bool {
      var current: UUID? = candidateID
      var visited = Set<UUID>()
      while let id = current, visited.insert(id).inserted {
        if ancestors.contains(id) { return true }
        current = item(id)?.parentID.flatMap(UUID.init(uuidString:))
      }
      return false
    }

    func connectTasks(_ rows: [Todo], to target: Todo, tool: TaskTool) -> Bool {
      guard let first = rows.first, !target.trashed, rows.allSatisfy({ !$0.trashed && $0.id != target.id })
      else { return false }
      switch tool {
      case .related:
        guard !rows.contains(where: { row in
          row.links.contains { $0.relation == .related && $0.target == target.ref }
            || target.links.contains { $0.relation == .related && $0.target == row.ref }
        }), let data = try? JSONEncoder().encode(target.ref) else {
          error = "These tasks are already related."
          return false
        }
        return organize(rows, "link", data: String(decoding: data, as: UTF8.self))
      case .parent:
        let sourceIDs = Set(rows.map(\.id))
        if isDescendant(target.id, ofAny: sourceIDs) {
          error = "This parent relationship would create a cycle."
          return false
        }
        return change(rows, "parent", .project(target.id.uuidString))
      case .merge:
        guard rows.count == 1 else { return false }
        return restructure(first, "merge", target: target)
      case .blocks, .require:
        let dependents = tool == .blocks ? [target] : rows
        let prerequisite = tool == .blocks ? first : target
        guard !dependents.contains(where: { $0.dependencies?.contains(prerequisite.id.uuidString) == true }) else {
          error = "This dependency already exists."
          return false
        }
        let targets = Set(dependents.map(\.id))
        var pending = [prerequisite.id], visited = Set<UUID>()
        while let id = pending.popLast() {
          if targets.contains(id) {
            error = "This dependency would create a cycle."
            return false
          }
          guard visited.insert(id).inserted, let row = item(id) else { continue }
          pending.append(contentsOf: (row.dependencies ?? []).compactMap(UUID.init(uuidString:)))
        }
        return change(dependents, "require", .project(prerequisite.id.uuidString))
      default: return false
      }
    }
  }

#endif
