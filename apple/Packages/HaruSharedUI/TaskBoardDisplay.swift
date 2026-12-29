#if TASKS
  import SwiftUI

  enum TaskPropertyKey: String, CaseIterable {
    case status, priority, project, labels, planned, due, milestone, estimate, effort
    case identifier, parent, subtasks, blocked, created

    var title: String {
      switch self {
      case .status: String(localized: "Status")
      case .priority: String(localized: "Priority")
      case .project: String(localized: "Project")
      case .labels: String(localized: "Labels")
      case .planned: String(localized: "Planned date")
      case .due: String(localized: "Due date")
      case .milestone: String(localized: "Milestone")
      case .estimate: String(localized: "Estimate")
      case .effort: String(localized: "Effort")
      case .identifier: String(localized: "Identifier")
      case .parent: String(localized: "Parent task")
      case .subtasks: String(localized: "Subtasks")
      case .blocked: String(localized: "Blocked")
      case .created: String(localized: "Created date")
      }
    }
  }

  extension Set where Element == TaskPropertyKey {
    static var defaultBoard: Self { Set(TaskPropertyKey.allCases) }
    static var defaultList: Self {
      var keys = Self.defaultBoard.subtracting([.parent, .created])
      if UserDefaults.standard.object(forKey: "TaskShowTags") as? Bool == false {
        keys.remove(.labels)
      }
      return keys
    }
    static var compactBoard: Self {
      [.identifier, .status, .priority, .project, .labels, .milestone, .blocked]
    }
  }

  struct TaskPropertyVisibility: View {
    let title: LocalizedStringKey
    @Binding var selection: Set<TaskPropertyKey>
    var keys: [TaskPropertyKey] = TaskPropertyKey.allCases

    private func binding(_ key: TaskPropertyKey) -> Binding<Bool> {
      Binding(get: { selection.contains(key) }) { visible in
        if visible { selection.insert(key) } else { selection.remove(key) }
      }
    }

    var body: some View {
      VStack(alignment: .leading, spacing: 8) {
        Text(title).font(HaruTypography.sectionCaption).foregroundStyle(.secondary)
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 5) {
          ForEach(keys, id: \.self) { key in
            Toggle(isOn: binding(key)) {
              Text(key.title).fixedSize(horizontal: false, vertical: true)
            }
            .toggleStyle(HaruCheckboxStyle())
          }
        }
      }
    }
  }

  #if os(iOS)
  struct TaskBoardDisplay: View {
    @ObservedObject var w: TaskList

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        HaruPropertyRow(label: "Columns", labelWidth: 78) {
          HaruSelect(
            label: "Columns",
            selection: w.boardGrouping,
            options: ["Status", "Section", "Priority", "Project", "Tag", "Milestone"].map { mode in
              HaruSelectionOption(
                id: mode,
                title: Kind.tasks.groupingDisplayName(mode)
              )
            },
            variant: .subtle,
            scale: .compact,
            popoverID: "tasks-board-columns",
            expand: true,
            allowNesting: true
          ) { w.boardGrouping = $0 }
        }

        HaruPropertyRow(label: "Group cards", labelWidth: 78) {
          HaruSelect(
            label: "Group cards",
            selection: w.boardLanes,
            options: ["None", "Priority", "Project"].map { lane in
              HaruSelectionOption(id: lane, title: lane)
            },
            variant: .subtle,
            scale: .compact,
            popoverID: "tasks-board-lanes",
            expand: true,
            allowNesting: true
          ) { w.boardLanes = $0 }
        }

        Divider().overlay(HaruColors.borderSubtle)

        Toggle("Show hidden and archived", isOn: $w.boardHidden)
          .font(HaruTypography.compactControl)
          .toggleStyle(.switch)
          .controlSize(.mini)
        Divider().overlay(HaruColors.borderSubtle)
        TaskPropertyVisibility(title: "Card properties", selection: $w.boardProperties)
      }
      .padding(12)
      .frame(width: 310)
    }
  }
#endif
#endif
