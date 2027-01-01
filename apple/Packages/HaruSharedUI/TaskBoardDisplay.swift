#if TASKS
  import SwiftUI

  enum TaskPropertyKey: String, CaseIterable {
    case status, priority, project, labels, date, milestone, estimate, effort
    case identifier, parent, subtasks, blocked, created
    case section, connections, recurrence, reminder, tracked, modified, completed

    static let displayKeys: [TaskPropertyKey] = [
      .priority, .status, .identifier, .labels, .date, .project, .subtasks, .blocked,
      .estimate, .effort, .milestone, .created,
    ]

    static let listGroups: [(title: String, keys: [TaskPropertyKey])] = [
      (String(localized: "Identity and hierarchy"), [.priority, .identifier, .subtasks, .parent]),
      (String(localized: "Organization"), [.labels, .project, .milestone, .section, .connections]),
      (String(localized: "Execution"), [.blocked, .estimate, .effort, .recurrence, .reminder, .tracked]),
      (String(localized: "Dates"), [.date, .created, .modified, .completed]),
    ]
    static let listKeys = listGroups.flatMap(\.keys)

    static func migrated(_ stored: Set<String>) -> Set<TaskPropertyKey> {
      Set(stored.compactMap { key in
        ["planned", "due"].contains(key) ? .date : TaskPropertyKey(rawValue: key)
      })
    }

    var title: String {
      switch self {
      case .status: String(localized: "Status text")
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
      var keys: Self = [.priority, .identifier, .labels, .date, .project, .subtasks, .blocked, .created, .status, .parent, .recurrence, .reminder]
      if UserDefaults.standard.object(forKey: "TaskShowTags") as? Bool == false {
        keys.remove(.labels)
      }
      return keys
    }
    static var compactBoard: Self {
      [.identifier, .priority, .project, .labels, .blocked]
    }
  }

  struct TaskPropertyVisibility: View {
    let title: LocalizedStringKey
    @Binding var selection: Set<TaskPropertyKey>
    var keys: [TaskPropertyKey] = TaskPropertyKey.displayKeys

    private func chipTitle(_ key: TaskPropertyKey) -> String {
      switch key {
      case .identifier: "ID"
      case .status: String(localized: "Status")
      case .created: String(localized: "Created")
      default: key.title
      }
    }

    private func binding(_ key: TaskPropertyKey) -> Binding<Bool> {
      Binding(get: { selection.contains(key) }) { visible in
        if visible { selection.insert(key) } else { selection.remove(key) }
      }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(title).font(HaruTypography.sectionCaption).foregroundStyle(.secondary)
        TaskPropertyFlowLayout(spacing: 5, lineSpacing: 5) {
          ForEach(keys, id: \.self) { key in
            Toggle(isOn: binding(key)) {
              Text(chipTitle(key))
            }
            .toggleStyle(PropertyChipStyle())
          }
        }
      }
    }
  }

  private struct PropertyChipStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
      Button { configuration.isOn.toggle() } label: {
        configuration.label.font(HaruTypography.compactControl)
          .padding(.horizontal, 9).frame(height: 24)
          .foregroundStyle(configuration.isOn ? HaruColors.textPrimary : HaruColors.textSecondary)
          .background(configuration.isOn ? HaruColors.surfaceSelected : Color.clear, in: Capsule())
          .overlay { if !configuration.isOn { Capsule().strokeBorder(HaruColors.borderSubtle) } }
          .contentShape(Capsule())
      }
      .buttonStyle(.plain)
      .accessibilityRepresentation {
        Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
      }
    }
  }

  struct TaskBoardDisplay: View {
    @ObservedObject var w: TaskList

    var body: some View {
      VStack(alignment: .leading, spacing: HaruMetrics.Display.sectionSpacing) {
        VStack(spacing: HaruMetrics.Display.rowSpacing) {
          TaskDisplaySelect(
            label: "Columns",
            selection: w.boardGrouping,
            options: ["Status", "Section", "Priority", "Project", "Tag", "Milestone"].map { mode in
              HaruSelectionOption(id: mode, title: Kind.tasks.groupingDisplayName(mode))
            },
            popoverID: "tasks-board-columns"
          ) { w.boardGrouping = $0 }

          TaskDisplaySelect(
            label: "Rows",
            selection: w.boardLanes,
            options: ["None", "Priority", "Project"].map { lane in
              HaruSelectionOption(id: lane, title: lane)
            },
            popoverID: "tasks-board-lanes"
          ) { w.boardLanes = $0 }

          HaruSwitch(title: "Show hidden and archived", isOn: $w.boardHidden, scale: .compact)
        }

        TaskPropertyVisibility(title: "Properties", selection: $w.boardProperties)
      }
    }
  }
#endif
