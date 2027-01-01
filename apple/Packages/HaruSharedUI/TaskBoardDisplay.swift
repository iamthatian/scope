#if TASKS
  import SwiftUI

  enum TaskPropertyKey: String, CaseIterable {
    case status, priority, project, labels, date, milestone, estimate, effort
    case identifier, parent, subtasks, blocked, created

    static let displayKeys: [TaskPropertyKey] = [
      .priority, .status, .identifier, .labels, .date, .project, .subtasks, .blocked,
      .estimate, .effort, .milestone, .created,
    ]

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
    /// Quiet, content-first defaults: keep actionable metadata visible and
    /// hide administrative or secondary fields unless explicitly enabled.
    static var defaultBoard: Self {
      [.priority, .identifier, .labels, .date, .project, .subtasks, .blocked]
    }
    static var defaultList: Self {
      var keys: Self = [.priority, .identifier, .labels, .date, .project, .subtasks, .blocked]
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
              Text(key == .identifier ? "ID" : key == .status ? String(localized: "Status") : key.title)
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
          .background(HaruColors.primaryTone(opacity: configuration.isOn ? 0.11 : 0), in: Capsule())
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


        HaruSwitch(title: "Show hidden and archived", isOn: $w.boardHidden, scale: .compact)
        TaskPropertyVisibility(title: "Card properties", selection: $w.boardProperties)
      }
    }
  }
#endif
