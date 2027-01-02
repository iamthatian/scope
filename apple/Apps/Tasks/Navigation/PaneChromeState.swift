import CoreGraphics
import Foundation

/// A breadcrumb entry in the pane navigation bar. Identity is stable for a
/// given route so title edits update text in place instead of recreating the
/// control.
struct PaneBreadcrumb: Equatable {
  let id: String
  let title: String
}

enum PaneTitle: Equatable {
  case task(id: UUID, title: String, identifier: String?)
  case label(String, interactive: Bool, showsChevron: Bool)
}

struct PaneTodayProgress: Equatable {
  let completed: Int
  let total: Int
  let estimated: Int
  let summary: String
}

/// Route capabilities projected into the navigation bar. A missing capability
/// never removes the navigation surface.
struct PaneChromeCapabilities: Equatable {
  let showsCollectionControls: Bool
  let showsHistoryScopes: Bool
  let showsDisplayAndFilter: Bool
  let showsViewSearch: Bool
  let showsFocus: Bool
  let showsTodayProgress: Bool
  let showsPaneToggle: Bool
  let showsHabitBack: Bool
  let showsTaskNavigation: Bool
  let showsAttentionClear: Bool
  let showsViewStrip: Bool
}

/// Semantic projection consumed by `PaneNavigationBar`. It contains only values
/// that change chrome; row selections and unrelated model state are excluded.
struct PaneChromeState: Equatable {
  let route: TaskPageRoute
  let breadcrumbs: [PaneBreadcrumb]
  let title: PaneTitle
  let capabilities: PaneChromeCapabilities
  let accessoryVisible: Bool
  let hasSecondPane: Bool
  let filterCount: Int
  let viewSearchActive: Bool
  let viewSearchQuery: String
  let viewSearchMatchCount: Int
  let viewSearchFocusNonce: Int
  let hasActiveFocus: Bool
  let focusPaused: Bool
  let focusRequest: TaskList.FocusPresentationRequest?
  let todayProgress: PaneTodayProgress?
  let isHistory: Bool
  let isPrimaryPane: Bool
  let showsTaskDetail: Bool
}

extension TaskList {
  /// Canonical breadcrumb ancestry for every page route. Preserves the
  /// existing semantics: task detail uses its owning collection's ancestry
  /// while the title carries the task itself.
  func pageBreadcrumbs(for route: TaskPageRoute) -> [TaskCrumb] {
    switch route {
    case .taskDetail(let detail):
      guard let task = item(detail.taskID) else { return [] }
      return breadcrumbAncestors(for: task)
    case .habitDetail:
      return [.habits]
    case .focusedGraph(let id):
      guard let row = item(id) else { return [] }
      return ownership(of: row)
    case .projectOverview(let id):
      guard attentionDrilldown == nil, !isHistory, scope != .trash,
        let project = currentProject, project.id == id
      else { return [] }
      return catalog.listAncestors(of: id).map(TaskCrumb.list)
    case .collection(let collection):
      guard case .list(let id) = collection.destination,
        attentionDrilldown == nil, !isHistory, scope != .trash,
        let project = currentProject, project.id == id
      else { return [] }
      return catalog.listAncestors(of: id).map(TaskCrumb.list)
    case .habits, .habitHistory, .sessionHistory, .trashRoot, .projectPortfolio:
      return []
    }
  }

  private func paneTitleLabel(for route: TaskPageRoute, collectionControls: Bool) -> String {
    if let habit = selectedHabit { return habit.name }
    if case .focusedGraph = route { return String(localized: "Connections") }
    if isHistory { return String(localized: "History") }
    if case .projectPortfolio = route { return String(localized: "Projects") }
    if collectionControls, let attention = attentionDrilldown { return attention.rawValue }
    if namedView == "calendar" && paneLayout == .calendar { return String(localized: "Calendar") }
    if let project = currentProject { return project.name }
    return group.isEmpty ? scope.label : catalog.label(group)
  }

  /// Single projection of the model state that the persistent navigation bar
  /// renders. Both pages and the view strip derive their controls from it.
  func paneChromeState(for route: TaskPageRoute) -> PaneChromeState {
    let collectionControls = route.collectionRoute != nil && usesCollectionToolbar
    let history = isHistory
    let detail = route.taskID != nil
    let habitDetail: Bool = {
      if case .habitDetail = route { return true }
      return false
    }()
    let owner = sourceLibrary as? TaskList ?? self
    let hasSecond = owner.secondPane != nil
    let crumbs = pageBreadcrumbs(for: route).map { PaneBreadcrumb(id: $0.id, title: $0.title) }
    let title: PaneTitle
    if let taskID = route.taskID {
      if let task = item(taskID) {
        title = .task(id: task.id, title: task.name, identifier: catalog.identifier(for: task))
      } else {
        title = .label("", interactive: false, showsChevron: false)
      }
    } else {
      let label = paneTitleLabel(for: route, collectionControls: collectionControls)
      let project = (history || attentionDrilldown != nil) ? nil : currentProject
      let menu = collectionControls && project != nil && project?.revision != 0
      title = .label(label, interactive: menu, showsChevron: menu)
    }
    var progress: PaneTodayProgress?
    if collectionControls, scope == .today, group.isEmpty, attentionDrilldown == nil, !history,
      layout != .calendar
    {
      let p = todayProgress
      if p.total > 0 {
        let workload = TaskWorkload(
          matchingRows + todayCompletedTasks.filter { $0.completed != nil }, day: .now)
        let summary = [
          "Estimated work " + formatTaskDuration(workload.estimated),
          "Ongoing estimates " + formatTaskDuration(workload.ongoing),
          "Time reserved " + formatTaskDuration(workload.reserved),
          "Tracked " + formatTaskDuration(workload.tracked),
          "Without estimates \(workload.unestimated)",
        ].joined(separator: "\n")
        progress = PaneTodayProgress(
          completed: p.completed, total: p.total, estimated: workload.estimated, summary: summary)
      }
    }
    let showsViewStrip = canUseViews && graphFocus == nil && route.taskID == nil && selectedHabit == nil
    let capabilities = PaneChromeCapabilities(
      showsCollectionControls: collectionControls,
      showsHistoryScopes: history,
      showsDisplayAndFilter: collectionControls && !history,
      showsViewSearch: collectionControls && viewSearchActive,
      showsFocus: (collectionControls || detail) && sourceLibrary == nil && hasActiveFocus,
      showsTodayProgress: progress != nil,
      showsPaneToggle: !detail,
      showsHabitBack: habitDetail && selectedHabit != nil,
      showsTaskNavigation: detail,
      showsAttentionClear: collectionControls && attentionDrilldown != nil,
      showsViewStrip: showsViewStrip)
    return PaneChromeState(
      route: route,
      breadcrumbs: crumbs,
      title: title,
      capabilities: capabilities,
      accessoryVisible: accessoryVisible,
      hasSecondPane: hasSecond,
      filterCount: collectionControls && !history ? filterConditions.count : 0,
      viewSearchActive: viewSearchActive,
      viewSearchQuery: collectionControls && viewSearchActive ? viewSearchQuery : "",
      viewSearchMatchCount: collectionControls && viewSearchActive ? viewSearchMatchCount : 0,
      viewSearchFocusNonce: collectionControls && viewSearchActive ? viewSearchFocusNonce : 0,
      hasActiveFocus: hasActiveFocus,
      focusPaused: focusPausedAt != nil,
      focusRequest: owner.focusRequest,
      todayProgress: progress,
      isHistory: history,
      isPrimaryPane: sourceLibrary == nil,
      showsTaskDetail: detail)
  }
}

/// Pane-local geometry resolved once per layout pass. Navigation, view strip
/// and page content share this single calculation.
struct PaneLayoutGeometry: Equatable {
  let navigation: CGRect
  let viewStrip: CGRect?
  let content: CGRect

  static let empty = PaneLayoutGeometry(
    navigation: .zero, viewStrip: nil, content: .zero)
}

struct PaneLayoutEnvironment: Equatable {
  let windowWidth: CGFloat
  /// Window-space x of the pane's leading edge. Used only for the primary pane,
  /// which must leave room for native traffic lights and window controls.
  let paneOriginX: CGFloat
  let isPrimaryPane: Bool
}

enum PaneLayout {
  static let compactWindowWidth: CGFloat = 650

  static func isCompact(windowWidth: CGFloat) -> Bool {
    windowWidth < compactWindowWidth
  }

  /// Leading inset for header content. Page views never calculate offsets
  /// against traffic lights themselves.
  static func leadingInset(for environment: PaneLayoutEnvironment) -> CGFloat {
    guard environment.isPrimaryPane else { return 16 }
    let compact = environment.windowWidth < compactWindowWidth
    let controlsEnd = WindowChrome.trafficLightClearance + (compact ? 58 : 116)
    return max(16, controlsEnd + 8 - environment.paneOriginX)
  }

  static func resolve(
    bounds: CGRect,
    chrome: PaneChromeState,
    environment: PaneLayoutEnvironment
  ) -> PaneLayoutGeometry {
    guard bounds.width > 0, bounds.height > 0 else { return .empty }
    let navigationHeight = TaskHeaderMetrics.navigation
    let stripHeight = chrome.capabilities.showsViewStrip ? TaskHeaderMetrics.strip : 0
    let navigation = CGRect(
      x: bounds.minX, y: bounds.minY, width: bounds.width, height: min(navigationHeight, bounds.height))
    var y = navigation.maxY
    var strip: CGRect?
    if chrome.capabilities.showsViewStrip {
      let height = min(stripHeight, max(0, bounds.maxY - y))
      strip = CGRect(
        x: bounds.minX + 16, y: y, width: max(0, bounds.width - 32), height: height)
      y += height
    }
    let content = CGRect(
      x: bounds.minX, y: y, width: bounds.width, height: max(0, bounds.maxY - y))
    return PaneLayoutGeometry(navigation: navigation, viewStrip: strip, content: content)
  }
}
