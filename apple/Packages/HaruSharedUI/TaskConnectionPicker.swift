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
      var result = [
        HaruSelectionOption(
          id: "__inbox__", title: String(localized: "Inbox"), systemImage: "tray",
          color: HaruColors.textSecondary, keywords: ["받은함"])
      ]
      var seen = Set<String>()
      func append(_ project: CollectionRecord, section: String?) {
        guard seen.insert(project.id).inserted else { return }
        result.append(
          HaruSelectionOption(
            id: project.id, title: project.name,
            systemImage: project.listIconName, color: project.listTintColor, section: section,
            parentID: project.parentID, keywords: [catalog.label(project.id)]))
      }
      let recentSection = String(localized: "Recent projects")
      let allSection = String(localized: "Projects")
      for project in recent.compactMap({ byID[$0] }) { append(project, section: recentSection) }
      var visited = Set<String>()
      func visit(_ project: CollectionRecord) {
        guard visited.insert(project.id).inserted else { return }
        append(project, section: recent.isEmpty ? nil : allSection)
        for child in children[project.id] ?? [] { visit(child) }
      }
      for root in children[nil] ?? [] { visit(root) }
      for project in projects where !visited.contains(project.id) { visit(project) }
      return result
    }
  }

  // MARK: - Shared searchable option list

  /// Native searchable option list shared by task connection and destination pickers.
  final class TaskOptionSearchForm<ID: Hashable>: TaskForm {
    private let options: [HaruSelectionOption<ID>]
    private let placeholder: String
    private let emptyOptions: String
    private let emptyMatches: String
    private let limit: Int
    private let onSelect: (ID) -> Void
    private let results = TaskForm()

    init(
      options: [HaruSelectionOption<ID>],
      placeholder: String,
      emptyOptions: String,
      emptyMatches: String,
      limit: Int = 100,
      onSelect: @escaping (ID) -> Void
    ) {
      self.options = options
      self.placeholder = placeholder
      self.emptyOptions = emptyOptions
      self.emptyMatches = emptyMatches
      self.limit = limit
      self.onSelect = onSelect
      super.init()
      text(placeholder, changed: { [weak self] value in self?.filter(value) })
      append(results)
      filter("")
    }
    #if os(macOS)
    required init?(coder: NSCoder) { nil }
    #else
    required init(coder: NSCoder) { fatalError("Programmatic option search") }
    #endif

    private func filter(_ value: String) {
      results.clear()
      let matches = HaruSelectionState<ID>(query: value).filteredOptions(from: options)
      for item in matches.prefix(limit) {
        let control = RecordActionControl(
          title: item.title,
          subtitle: item.subtitle,
          lines: item.subtitle == nil ? 1 : 2,
          symbol: item.systemImage
        ) { [weak self] in
          self?.select(item.id)
        }
        results.append(control)
      }
      if matches.isEmpty {
        results.label(options.isEmpty ? emptyOptions : emptyMatches)
      }
    }

    private func select(_ id: ID) {
      onSelect(id)
    }
  }

  // MARK: - Shared connection eligibility and actions

  /// One eligibility model for every task-connection entry point. TaskChooser and
  /// TaskConnectionPicker both consume these candidates so they never offer
  /// different destination sets for the same operation.
  @MainActor struct TaskConnectionEligibility {
    let w: TaskList
    let rows: [Todo]
    let tool: TaskTool
    private let sourceIDs: Set<UUID>
    private let linked: Set<EntityRef>
    private let dependencies: Set<String>
    private let references: Set<EntityRef>
    private let currentParents: Set<UUID>
    private let currentDuplicates: Set<UUID>
    private let blockers: Set<String>

    init(w: TaskList, rows: [Todo], tool: TaskTool) {
      self.w = w
      self.rows = rows
      self.tool = tool
      sourceIDs = Set(rows.map(\.id))
      linked = Set(rows.flatMap { $0.links.filter { $0.relation == .related }.map(\.target) })
      dependencies = Set(rows.flatMap { $0.dependencies ?? [] })
      references = Set(rows.map(\.ref))
      currentParents = Set(rows.compactMap { $0.parentID.flatMap(UUID.init(uuidString:)) })
      currentDuplicates = Set(rows.compactMap { $0.duplicateOf.flatMap(UUID.init(uuidString:)) })
      blockers = Set(rows.flatMap { $0.dependencies ?? [] })
    }

    var options: [HaruSelectionOption<UUID>] {
      w.items.filter { accepts($0) }.sorted { $0.modified > $1.modified }.map { task in
        HaruSelectionOption(
          id: task.id, title: task.name,
          subtitle: task.collectionID.map(w.catalog.label) ?? String(localized: "Inbox"),
          keywords: Array(w.catalog.taskIdentifiers(for: task)))
      }
    }

    static func searchPlaceholder(for tool: TaskTool) -> String {
      switch tool {
      case .require: String(localized: "Find a blocking task…")
      case .blocks: String(localized: "Find a task to block…")
      case .parent: String(localized: "Find a parent task…")
      case .parentOf: String(localized: "Find a task to parent…")
      case .merge: String(localized: "Find original task…")
      case .release: String(localized: "Find a blocker to remove…")
      default: String(localized: "Find a task…")
      }
    }

    private func accepts(_ candidate: Todo) -> Bool {
      guard !candidate.trashed, !sourceIDs.contains(candidate.id) else { return false }
      switch tool {
      case .related:
        return !linked.contains(candidate.ref)
          && !candidate.links.contains { $0.relation == .related && references.contains($0.target) }
      case .blocks:
        guard rows.count == 1, let prerequisite = rows.first else { return false }
        if candidate.dependencies?.contains(prerequisite.id.uuidString) == true { return false }
        return !hasDependencyPath(from: prerequisite.id, toAny: [candidate.id])
      case .require:
        guard !dependencies.contains(candidate.id.uuidString),
          !rows.contains(where: { ($0.dependencies ?? []).contains(candidate.id.uuidString) })
        else { return false }
        return !hasDependencyPath(from: candidate.id, toAny: sourceIDs)
      case .release:
        return blockers.contains(candidate.id.uuidString)
      case .parent:
        if rows.count == 1 && currentParents.contains(candidate.id) { return false }
        return !w.isDescendant(candidate.id, ofAny: sourceIDs)
      case .parentOf:
        guard rows.count == 1, let parent = rows.first else { return false }
        if candidate.parentID == parent.id.uuidString { return false }
        return !w.isDescendant(parent.id, ofAny: [candidate.id])
      case .merge:
        guard rows.count == 1, let source = rows.first else { return false }
        guard source.completed == nil, source.duplicateOf == nil else { return false }
        guard candidate.duplicateOf == nil, candidate.canceled == nil else { return false }
        if currentDuplicates.contains(candidate.id) { return false }
        if w.isDescendant(candidate.id, ofAny: [source.id]) { return false }
        if (candidate.dependencies ?? []).contains(source.id.uuidString) { return false }
        return true
      default:
        return false
      }
    }

    private func hasDependencyPath(from start: UUID, toAny targets: Set<UUID>) -> Bool {
      var pending = [start]
      var visited = Set<UUID>()
      while let id = pending.popLast() {
        if targets.contains(id) { return true }
        guard visited.insert(id).inserted, let row = w.item(id) else { continue }
        pending.append(contentsOf: (row.dependencies ?? []).compactMap(UUID.init(uuidString:)))
      }
      return false
    }
  }

  final class TaskConnectionSearchForm: TaskForm {
    init(
      w: TaskList, rows: [Todo], tool: TaskTool,
      onSelect: @escaping (Todo) -> Void
    ) {
      super.init()
      let eligibility = TaskConnectionEligibility(w: w, rows: rows, tool: tool)
      let search = TaskOptionSearchForm<UUID>(
        options: eligibility.options,
        placeholder: TaskConnectionEligibility.searchPlaceholder(for: tool),
        emptyOptions: String(localized: "No available tasks"),
        emptyMatches: String(localized: "No matching tasks")
      ) { [weak w] id in
        guard let w, let target = w.item(id) else { return }
        onSelect(target)
      }
      append(search)
    }
    #if os(macOS)
    required init?(coder: NSCoder) { nil }
    #else
    required init(coder: NSCoder) { fatalError("Programmatic connection search") }
    #endif
  }

  @MainActor
  enum TaskConnectionActions {
    static func perform(
      w: TaskList,
      rows: [Todo],
      target: Todo,
      tool: TaskTool,
      host: AnyObject?,
      close: @escaping () -> Void
    ) {
      if tool == .merge, let source = rows.first {
        let preview = TaskRestructurePreview.merge(w: w, source: source, target: target)
        TaskConfirmation.confirm(
          title: preview.title,
          message: preview.message,
          confirm: preview.confirm,
          destructive: true,
          host: host
        ) {
          if w.connectTasks(rows, to: target, tool: .merge) { close() }
        }
        return
      }
      if w.connectTasks(rows, to: target, tool: tool) { close() }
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
    form.label(tool.title, heading: true)
    form.append(
      TaskConnectionSearchForm(w: w, rows: rows, tool: tool) { [weak self] target in
        self?.connect(target)
      })
    form.button(String(localized: "Cancel")) { [weak self] in self?.close() }
  }

  private func connect(_ target: Todo) {
    TaskConnectionActions.perform(
      w: w, rows: rows, target: target, tool: tool, host: self
    ) { [weak self] in
      self?.close()
    }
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
          error = String(localized: "These tasks are already related.")
          return false
        }
        return organize(rows, "link", data: String(decoding: data, as: UTF8.self))
      case .parent:
        let sourceIDs = Set(rows.map(\.id))
        if isDescendant(target.id, ofAny: sourceIDs) {
          error = String(localized: "This parent relationship would create a cycle.")
          return false
        }
        return change(rows, "parent", .project(target.id.uuidString))
      case .parentOf:
        guard rows.count == 1 else { return false }
        if isDescendant(first.id, ofAny: [target.id]) {
          error = String(localized: "This parent relationship would create a cycle.")
          return false
        }
        return change([target], "parent", .project(first.id.uuidString))
      case .merge:
        guard rows.count == 1 else { return false }
        return restructure(first, "merge", target: target)
      case .release:
        return change(rows, "release", .project(target.id.uuidString))
      case .blocks, .require:
        let dependents = tool == .blocks ? [target] : rows
        let prerequisite = tool == .blocks ? first : target
        guard !dependents.contains(where: { $0.dependencies?.contains(prerequisite.id.uuidString) == true }) else {
          error = String(localized: "This dependency already exists.")
          return false
        }
        let targets = Set(dependents.map(\.id))
        var pending = [prerequisite.id], visited = Set<UUID>()
        while let id = pending.popLast() {
          if targets.contains(id) {
            error = String(localized: "This dependency would create a cycle.")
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
