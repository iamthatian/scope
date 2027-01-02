#if TASKS
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

  enum SubtaskOrdering: String, CaseIterable, Codable {
    case manual
    case priority
    case dueDate
    case title
    case modified

    var title: String {
      switch self {
      case .manual: String(localized: "Manual")
      case .priority: String(localized: "Priority")
      case .dueDate: String(localized: "Due date")
      case .title: String(localized: "Title")
      case .modified: String(localized: "Modified")
      }
    }
  }

  enum SubtaskCompletedVisibility: String, CaseIterable, Codable {
    case showAll
    case hideCompleted
    case incompleteFirst

    var title: String {
      switch self {
      case .showAll: String(localized: "Show all")
      case .hideCompleted: String(localized: "Hide completed")
      case .incompleteFirst: String(localized: "Incomplete first")
      }
    }
  }

  struct SubtaskDisplayPreferences: Codable, Equatable {
    static let storageKey = "haru.tasks.subtaskDisplayPreferences"

    static let configurableKeys: [TaskPropertyKey] = [
      .priority, .identifier, .labels, .date, .estimate, .project, .blocked, .subtasks,
    ]

    var ordering: SubtaskOrdering = .manual
    var completed: SubtaskCompletedVisibility = .showAll
    var nested: Bool = true
    var visiblePropertyRawValues: [String] = [
      TaskPropertyKey.priority.rawValue,
      TaskPropertyKey.date.rawValue,
      TaskPropertyKey.subtasks.rawValue,
    ]

    var visibleProperties: Set<TaskPropertyKey> {
      get {
        TaskPropertyKey.migrated(Set(visiblePropertyRawValues))
      }
      set { visiblePropertyRawValues = newValue.map(\.rawValue).sorted() }
    }

    static func load() -> SubtaskDisplayPreferences {
      guard let data = UserDefaults.standard.data(forKey: storageKey),
        let decoded = try? JSONDecoder().decode(SubtaskDisplayPreferences.self, from: data)
      else {
        return SubtaskDisplayPreferences()
      }
      return decoded
    }

    func save() {
      if let data = try? JSONEncoder().encode(self) {
        UserDefaults.standard.set(data, forKey: Self.storageKey)
      }
    }
  }

  // MARK: - Subtask Display Preferences Popover

  private struct SubtaskDisplayNode: Identifiable {
    let task: Todo
    let depth: Int
    let directDone: Int
    let directTotal: Int
    let isExpanded: Bool
    var id: UUID { task.id }
    var hasChildren: Bool { directTotal > 0 }
  }

  // MARK: - Embedded Subtask List Section (Shared macOS + iOS)

final class TaskSubtasksSection: TaskForm {
  private let w: TaskList
  private let row: Todo
  private let open: (Todo) -> Void
  private var prefs = SubtaskDisplayPreferences.load()
  private var expandedSubtasks = Set<UUID>()
  private var changes: AnyCancellable?
  init(w: TaskList, row: Todo, open: @escaping (Todo) -> Void) {
    self.w = w
    self.row = row
    self.open = open
    super.init()
    refresh()
    changes = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
  }
  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { fatalError("Programmatic subtasks") }
  #endif
    private let maxNestedDepth = 2 // 3 displayed nested levels: 0, 1, 2

    private var childrenByParent: [String: [Todo]] {
      var grouped: [String: [Todo]] = [:]
      for item in w.items where !item.trashed {
        if let pid = w.displayedParentID(of: item) {
          grouped[pid, default: []].append(item)
        }
      }
      return grouped
    }

    private func sortSiblings(_ tasks: [Todo]) -> [Todo] {
      let baseSorted: [Todo] = switch prefs.ordering {
      case .manual:
        tasks.sorted { ($0.position ?? Int.max, $0.name) < ($1.position ?? Int.max, $1.name) }
      case .priority:
        tasks.sorted {
          let p0 = $0.priority ?? 0
          let p1 = $1.priority ?? 0
          if p0 != p1 { return p0 > p1 }
          return ($0.position ?? Int.max, $0.name) < ($1.position ?? Int.max, $1.name)
        }
      case .dueDate:
        tasks.sorted {
          switch ($0.date, $1.date) {
          case let (d0?, d1?):
            if d0 != d1 { return d0 < d1 }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
          case (_?, nil): return true
          case (nil, _?): return false
          case (nil, nil): return ($0.position ?? Int.max, $0.name) < ($1.position ?? Int.max, $1.name)
          }
        }
      case .title:
        tasks.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
      case .modified:
        tasks.sorted { $0.modified > $1.modified }
      }

      switch prefs.completed {
      case .showAll:
        return baseSorted
      case .hideCompleted:
        return baseSorted.filter { $0.completed == nil && $0.canceled == nil }
      case .incompleteFirst:
        let openTasks = baseSorted.filter { $0.completed == nil && $0.canceled == nil }
        let closedTasks = baseSorted.filter { $0.completed != nil || $0.canceled != nil }
        return openTasks + closedTasks
      }
    }

    private func buildDisplayNodes(from grouped: [String: [Todo]]) -> [SubtaskDisplayNode] {
      var result: [SubtaskDisplayNode] = []
      var visited = Set<UUID>([row.id])

      func appendChildren(of parentID: UUID, depth: Int) {
        let rawChildren = grouped[parentID.uuidString] ?? []
        let sorted = sortSiblings(rawChildren)
        for child in sorted {
          guard visited.insert(child.id).inserted else { continue }
          let grandChildren = grouped[child.id.uuidString] ?? []
          let doneCount = grandChildren.filter { $0.completed != nil }.count
          let expanded = prefs.nested && depth < maxNestedDepth && expandedSubtasks.contains(child.id)
          result.append(
            SubtaskDisplayNode(
              task: child,
              depth: depth,
              directDone: doneCount,
              directTotal: grandChildren.count,
              isExpanded: expanded
            )
          )
          if expanded {
            appendChildren(of: child.id, depth: depth + 1)
          }
        }
      }

      appendChildren(of: row.id, depth: 0)
      return result
    }

  func refresh() {
    clear()
    let nodes = buildDisplayNodes(from: childrenByParent)
    if !nodes.isEmpty {
      label("Subtasks", heading: true)
      let order = SubtaskOrdering.allCases
      choice("Sort", order.map(\.title), index: order.firstIndex(of: prefs.ordering) ?? 0) { [weak self] i in
        self?.prefs.ordering = order[i]; self?.prefs.save(); self?.refresh()
      }
      let visibility = SubtaskCompletedVisibility.allCases
      choice("Completed", visibility.map(\.title), index: visibility.firstIndex(of: prefs.completed) ?? 0) { [weak self] i in
        self?.prefs.completed = visibility[i]; self?.prefs.save(); self?.refresh()
      }
    }
    for node in nodes {
      let task = node.task
      let line = TaskForm()
      #if os(macOS)
      line.orientation = .horizontal
      line.alignment = .centerY
      #else
      line.axis = .horizontal
      line.alignment = .center
      #endif
      let completion = TaskCompletionButton(w: w, row: task)
      line.addArrangedSubview(completion)
      completion.widthAnchor.constraint(equalToConstant: HaruMetrics.minHitTarget).isActive = true
      let title = String(repeating: "   ", count: node.depth) + task.name
      #if os(macOS)
      line.addArrangedSubview(BoardButton(title) { [weak self] in self?.open(task) })
      #else
      line.addArrangedSubview(UIButton(type: .system, primaryAction: UIAction(title: title) { [weak self] _ in self?.open(task) }))
      #endif
      append(line, height: HaruMetrics.controlHeight)
      if node.hasChildren && node.depth < maxNestedDepth {
        button("\(node.directDone) / \(node.directTotal)", node.isExpanded ? "chevron.down" : "chevron.right") { [weak self] in
          self?.expandedSubtasks.formSymmetricDifference([task.id]); self?.refresh()
        }
      }
    }
    if w.canAddSubtask(to: row.id) {
      button("Add subtask", "plus") { [weak self] in
        if let self { self.w.openSubtaskComposer(for: self.row) }
      }
    }
  }
}
#endif
