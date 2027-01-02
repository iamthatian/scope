#if TASKS
  import Foundation

  enum TaskPropertyKey: String, CaseIterable {
    case priority, project, labels, date, milestone, estimate, effort
    case identifier, parent, subtasks, blocked, created
    case section, connections, recurrence, reminder, tracked, modified, completed

    static let displayKeys: [TaskPropertyKey] = [
      .priority, .identifier, .labels, .date, .project, .subtasks, .blocked,
      .estimate, .effort, .milestone, .created,
    ]

    static var listGroups: [(title: String, keys: [TaskPropertyKey])] { [
      (String(localized: "Identity and hierarchy"), [.priority, .identifier, .subtasks, .parent]),
      (String(localized: "Organization"), [.labels, .project, .milestone, .section, .connections]),
      (String(localized: "Execution"), [.blocked, .estimate, .effort, .recurrence, .reminder, .tracked]),
      (String(localized: "Dates"), [.date, .created, .modified, .completed]),
    ] }
    static let listKeys = listGroups.flatMap(\.keys)

    static func migrated(_ stored: Set<String>) -> Set<TaskPropertyKey> {
      Set(stored.compactMap { key in
        ["planned", "due"].contains(key) ? .date : TaskPropertyKey(rawValue: key)
      })
    }

    var title: String {
      switch self {
      case .priority: String(localized: "Priority")
      case .project: String(localized: "Source list")
      case .labels: String(localized: "Labels")
      case .date: String(localized: "Due date")
      case .milestone: String(localized: "Milestone")
      case .estimate: String(localized: "Duration")
      case .effort: String(localized: "Effort")
      case .identifier: String(localized: "Identifier")
      case .parent: String(localized: "Parent task")
      case .subtasks: String(localized: "Subtasks")
      case .blocked: String(localized: "Availability")
      case .created: String(localized: "Created date")
      case .section: String(localized: "Section")
      case .connections: String(localized: "Connections")
      case .recurrence: String(localized: "Repeat")
      case .reminder: String(localized: "Reminder")
      case .tracked: String(localized: "Tracked time")
      case .modified: String(localized: "Modified date")
      case .completed: String(localized: "Completed date")
      }
    }
  }

  extension Set where Element == TaskPropertyKey {
    /// Quiet, content-first defaults: keep actionable metadata visible and
    /// hide administrative or secondary fields unless explicitly enabled.
    static var defaultBoard: Self {
      [.priority, .identifier, .labels, .date, .project, .subtasks, .blocked]
    }
    static var defaultList: Self {
      var keys: Self = [.priority, .identifier, .labels, .date, .project, .subtasks, .blocked, .created, .parent, .recurrence, .reminder]
      if UserDefaults.standard.object(forKey: "TaskShowTags") as? Bool == false {
        keys.remove(.labels)
      }
      return keys
    }
    static var compactBoard: Self {
      [.identifier, .priority, .project, .labels, .blocked]
    }
  }

#endif
