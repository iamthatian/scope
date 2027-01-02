#if TASKS
import Foundation

struct TaskDisplayConfiguration: Equatable {
  enum Choice: String {
    case sort, grouping, columns, lanes, scheduleGroup, scale
  }
  enum Toggle: String {
    case sublists, nested, habits, completed, hidden, colors, scheduleCompleted, weekends
  }
  enum Action: Hashable {
    case layout(TaskLayout)
    case sort(String?), grouping(String?), columns(String), lanes(String), scheduleGroup(String), scale(Double?)
    case toggle(Toggle, Bool)
    case property(TaskLayout, TaskPropertyKey, Bool)
  }
  struct Option: Equatable {
    let title: String
    let action: Action
  }
  enum ID: Hashable {
    case choice(Choice), toggle(Toggle)
  }
  enum Row: Equatable, Identifiable {
    case choice(Choice, String, Action, [Option])
    case toggle(Toggle, String, Bool)

    var id: ID {
      switch self {
      case .choice(let key, _, _, _): .choice(key)
      case .toggle(let key, _, _): .toggle(key)
      }
    }
  }
  struct Group: Equatable {
    let title: String
    let keys: [TaskPropertyKey]
  }
  let layouts: [TaskLayout]
  let layout: TaskLayout
  var rows: [Row] = []
  var groups: [Group] = []
  var properties: Set<TaskPropertyKey> = []

  @MainActor init(_ w: TaskList) {
    layouts = w.displayLayouts
    layout = w.layout
    let standard = String(localized: "Default")
    let groupBy = String(localized: "Group by")
    let completed = String(localized: "Show completed")
    func modes(_ names: [String], _ action: (String) -> Action) -> [Option] {
      names.map { Option(title: Kind.tasks.groupingDisplayName($0), action: action($0)) }
    }
    switch layout {
    case .list:
      rows = [
        .choice(.sort, String(localized: "Sort by"), .sort(w.filter.sort), [
          Option(title: standard, action: .sort(nil)),
          Option(title: String(localized: "Priority"), action: .sort("priority")),
          Option(title: String(localized: "Due date"), action: .sort("date")),
          Option(title: String(localized: "Effort"), action: .sort("effort")),
          Option(title: String(localized: "Duration"), action: .sort("duration")),
          Option(title: String(localized: "Modified"), action: .sort("modified")),
        ]),
        .choice(.grouping, groupBy, .grouping(w.filter.grouping),
          [Option(title: standard, action: .grouping(nil))]
            + modes(["Tag", "Status", "Priority", "Project", "Section", "Milestone"]) { .grouping($0) }),
      ]
      if w.currentListHasChildren { rows.append(.toggle(.sublists, String(localized: "Include sublists"), w.includeSublists)) }
      if w.scope == .all && w.group.isEmpty {
        rows.append(.toggle(.nested, String(localized: "Nested subtasks"), w.nestSubtasksInList))
      }
      let habits = w.supportsHabitRows && !w.catalog.groups(.habit).isEmpty
      if habits { rows.append(.toggle(.habits, String(localized: "Show habits"), w.showHabits)) }
      if !w.group.isEmpty || w.scope == .today || (habits && w.showHabits) {
        rows.append(.toggle(.completed, completed, w.showCompletedInList))
      }
      groups = TaskPropertyKey.listGroups.map { Group(title: $0.title, keys: $0.keys) }
      properties = w.listProperties
    case .board:
      rows = [
        .choice(.columns, String(localized: "Columns"), .columns(w.boardGrouping),
          modes(["Status", "Section", "Priority", "Project", "Tag", "Milestone"], Action.columns)),
        .choice(.lanes, String(localized: "Rows"), .lanes(w.boardLanes),
          ["None", "Priority", "Project"].map { Option(title: NSLocalizedString($0, comment: ""), action: .lanes($0)) }),
        .toggle(.hidden, String(localized: "Show hidden and archived"), w.boardHidden),
      ]
      groups = [Group(title: String(localized: "Properties"), keys: TaskPropertyKey.displayKeys)]
      properties = w.boardProperties
    case .timeline:
      rows = [
        .choice(.scheduleGroup, groupBy, .scheduleGroup(w.scheduleGrouping),
          ["None", "List", "Section", "Status", "Priority"].map {
            Option(title: NSLocalizedString($0, comment: ""), action: .scheduleGroup($0))
          }),
        .choice(.scale, String(localized: "Scale"), .scale(w.timelineScale),
          [Option(title: standard, action: .scale(nil))]
            + ScheduleZoom.allCases.map { Option(title: $0.title, action: .scale(Double($0.rawValue))) }),
        .toggle(.colors, String(localized: "Color by list"), w.timelineColors),
        .toggle(.scheduleCompleted, completed, w.timelineCompleted),
        .toggle(.weekends, String(localized: "Shade weekends"), w.timelineWeekends),
      ]
    default: break
    }
  }
}

extension TaskList {
  func applyDisplay(_ action: TaskDisplayConfiguration.Action) {
    switch action {
    case .layout(let value): layout = value
    case .sort(let value): setSort(value)
    case .grouping(let value): setGrouping(value)
    case .columns(let value): boardGrouping = value
    case .lanes(let value): boardLanes = value
    case .scheduleGroup(let value): scheduleGrouping = value
    case .scale(let value): timelineScale = value
    case .toggle(let key, let value):
      switch key {
      case .sublists: includeSublists = value
      case .nested: nestSubtasksInList = value
      case .habits: showHabits = value
      case .completed: showCompletedInList = value
      case .hidden: boardHidden = value
      case .colors: timelineColors = value
      case .scheduleCompleted: timelineCompleted = value
      case .weekends: timelineWeekends = value
      }
    case .property(let target, let key, let visible):
      guard target == .list || target == .board else { return }
      var keys = target == .list ? listProperties : boardProperties
      if visible { keys.insert(key) } else { keys.remove(key) }
      if target == .list { listProperties = keys } else { boardProperties = keys }
    }
  }
}
#endif
