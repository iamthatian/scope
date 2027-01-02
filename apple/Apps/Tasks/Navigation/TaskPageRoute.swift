import Foundation

/// Stable identity for a collection destination inside a pane. Contains stable
/// identifiers only — never copied rows, filters or view references.
enum TaskCollectionDestination: Equatable, Hashable {
  case scope(Scope)
  case list(String)
  case named(String)
}

/// Collection identity within a pane: destination, active saved/temporary view
/// and layout. Filters and scroll offsets remain view restoration state.
struct TaskCollectionRoute: Equatable, Hashable {
  let destination: TaskCollectionDestination
  let view: TaskList.ViewIdentity
  let layout: TaskLayout
}

struct TaskDetailRoute: Equatable, Hashable {
  let taskID: UUID
  let origin: TaskCollectionRoute?
}

/// The single resolved page for a pane. Navigation bar, view strip, page host
/// and invalidation masks consume this identity instead of independently
/// re-deriving visibility from selection, scope and layout fields.
enum TaskPageRoute: Equatable, Hashable {
  case collection(TaskCollectionRoute)
  case taskDetail(TaskDetailRoute)
  case habitDetail(String)
  case focusedGraph(UUID)
  case projectOverview(String)
  case projectPortfolio
  case habits
  case habitHistory
  case sessionHistory
  case trashRoot

  var taskID: UUID? {
    if case .taskDetail(let detail) = self { return detail.taskID }
    return nil
  }

  var collectionRoute: TaskCollectionRoute? {
    if case .collection(let route) = self { return route }
    return nil
  }

  var isDetail: Bool {
    if case .taskDetail = self { return true }
    if case .habitDetail = self { return true }
    return false
  }

  /// Routes that address the same page surface. Context changes such as a
  /// detail origin update chrome without replacing the mounted page.
  func isSamePage(as other: TaskPageRoute) -> Bool {
    switch (self, other) {
    case (.taskDetail(let lhs), .taskDetail(let rhs)):
      return lhs.taskID == rhs.taskID
    case (.habitDetail(let lhs), .habitDetail(let rhs)):
      return lhs == rhs
    case (.focusedGraph(let lhs), .focusedGraph(let rhs)):
      return lhs == rhs
    case (.projectOverview(let lhs), .projectOverview(let rhs)):
      return lhs == rhs
    case (.collection(let lhs), .collection(let rhs)):
      return lhs == rhs
    case (.projectPortfolio, .projectPortfolio), (.habits, .habits),
      (.habitHistory, .habitHistory), (.sessionHistory, .sessionHistory),
      (.trashRoot, .trashRoot):
      return true
    default:
      return false
    }
  }
}

extension TaskList {
  /// Collection configuration behind the active projection. While a task
  /// detail page is open this remains the origin to return to.
  var resolvedCollectionRoute: TaskCollectionRoute {
    let destination: TaskCollectionDestination
    if let named = namedView {
      destination = .named(named)
    } else if !group.isEmpty {
      destination = .list(group)
    } else {
      destination = .scope(scope)
    }
    return TaskCollectionRoute(destination: destination, view: activeView, layout: layout)
  }

  /// The resolved page for this pane. Every consumer (navigation bar, view
  /// strip, page host, invalidation) reads this one value.
  var resolvedPageRoute: TaskPageRoute {
    if let habit = selectedHabit { return .habitDetail(habit.id) }
    if showsTaskDetail, let id = selected {
      return .taskDetail(TaskDetailRoute(taskID: id, origin: resolvedCollectionRoute))
    }
    if let root = graphFocus { return .focusedGraph(root) }
    if showingOverview, let project = currentProject { return .projectOverview(project.id) }
    if scope == .habits { return .habits }
    if scope == .habitHistory { return .habitHistory }
    if scope == .sessionHistory { return .sessionHistory }
    if scope == .trash {
      if group.isEmpty { return .trashRoot }
      return .collection(TaskCollectionRoute(destination: .list(group), view: activeView, layout: .list))
    }
    if paneLayout == .projects { return .projectPortfolio }
    return .collection(resolvedCollectionRoute)
  }
}

/// Semantic navigation operations. Call sites express destination intent
/// instead of mutating `selected`, `highlighted` or `scope` directly, so the
/// navigation layer decides what restoration and highlighting each transition
/// requires.
enum TaskNavigationCommand {
  case openTask(UUID)
  case openHabit(String)
  case openCollection(TaskCollectionDestination)
  case openOverview(String)
  case openFocusedGraph(UUID)
  case activateView(TaskList.ViewIdentity)
  case changeLayout(TaskLayout)
  case back
  case forward
  case returnToCollection
}

extension TaskList {
  func navigate(_ command: TaskNavigationCommand) {
    switch command {
    case .openTask(let id):
      openTask(id)
    case .openHabit(let id):
      guard let record = catalog.records.first(where: {
        $0.id == id && $0.kind == .habit && $0.trashed != true
      }) else { return }
      openHabit(record)
    case .openCollection(let destination):
      switch destination {
      case .scope(let scope):
        browse(scope)
      case .list(let id):
        guard catalog.activeGroup(id) != nil else { return }
        browse(group: id)
      case .named(let key):
        if key == "portfolio" { openPortfolio() }
        else if key == "calendar" { openCalendar() }
        else { browse(.all, named: key) }
      }
    case .openOverview(let id):
      guard let project = catalog.activeGroup(id), ProjectPortfolio.isProject(project) else { return }
      if group != id || scope != .all || namedView != nil { browse(group: id) }
      openProjectOverview()
    case .openFocusedGraph(let id):
      guard item(id) != nil else { return }
      showGraph(id)
    case .activateView(let identity):
      activateView(identity)
    case .changeLayout(let layout):
      self.layout = layout
    case .back:
      travel(back: true, in: visible)
    case .forward:
      travel(back: false, in: visible)
    case .returnToCollection:
      returnToCollection()
    }
  }

  /// Opening a task is navigation. It ends any transient inline edit or batch
  /// selection but leaves list viewport and filter state untouched.
  func openTask(_ id: UUID) {
    guard item(id) != nil else { return }
    if selecting { endSelection() }
    editingRowID = nil
    highlighted = nil
    guard selected != id else { return }
    selected = id
  }

  /// Returning to the owning collection from task or habit detail.
  func returnToCollection() {
    highlighted = nil
    if selectedHabitID != nil { selectedHabitID = nil }
    guard selected != nil else { return }
    selected = nil
  }
}
