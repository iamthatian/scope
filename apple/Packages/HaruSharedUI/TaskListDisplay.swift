#if TASKS
  import SwiftUI

  struct TaskOrderControls: View {
    @Binding var sort: String?
    @Binding var grouping: String?
    var body: some View {
      let sortOptions: [HaruSelectionOption<String?>] = [
        HaruSelectionOption(id: nil, title: "Default"),
        HaruSelectionOption(id: "priority", title: "Priority"),
        HaruSelectionOption(id: "date", title: "Due date"),
        HaruSelectionOption(id: "effort", title: "Effort"),
        HaruSelectionOption(id: "duration", title: "Duration"),
        HaruSelectionOption(id: "modified", title: "Modified"),
      ]
      TaskDisplaySelect(
        label: "Sort by",
        selection: sort,
        options: sortOptions,
        popoverID: "tasks-display-sort"
      ) { sort = $0 }

      let groupOptions: [HaruSelectionOption<String?>] =
        [HaruSelectionOption(id: nil, title: "Default")]
        + ["Tag", "Status", "Priority", "Project", "Section", "Milestone"].map { mode in
          HaruSelectionOption(
            id: Optional(mode),
            title: Kind.tasks.groupingDisplayName(mode)
          )
        }
      TaskDisplaySelect(
        label: "Group by",
        selection: grouping,
        options: groupOptions,
        popoverID: "tasks-display-group"
      ) { grouping = $0 }
    }
  }

  struct TaskListDisplay: View {
    @ObservedObject var w: TaskList

    var body: some View {
      VStack(alignment: .leading, spacing: HaruMetrics.Display.sectionSpacing) {
        VStack(spacing: HaruMetrics.Display.rowSpacing) {
          TaskOrderControls(sort: Binding(get: { w.filter.sort }, set: w.setSort),
            grouping: Binding(get: { w.filter.grouping }, set: w.setGrouping))

          TaskDisplaySelect(
            label: "Status text",
            selection: w.statusLabelMode,
            options: TaskStatusLabelMode.allCases.map {
              HaruSelectionOption(id: $0, title: $0.title)
            },
            popoverID: "tasks-display-status-mode"
          ) { w.statusLabelMode = $0 }

          if w.currentListHasChildren {
            HaruSwitch(title: "Include sublists", isOn: $w.includeSublists, scale: .compact)
          }
          if w.scope == .all && w.group.isEmpty {
            HaruSwitch(title: "Nested subtasks", isOn: $w.nestSubtasksInList, scale: .compact)
          }
          let hasHabits = w.supportsHabitRows && !w.catalog.groups(.habit).isEmpty
          if hasHabits {
            HaruSwitch(title: "Show habits", isOn: $w.showHabits, scale: .compact)
          }
          if !w.group.isEmpty || w.scope == .today || (hasHabits && w.showHabits) {
            HaruSwitch(title: "Show completed", isOn: $w.showCompletedInList, scale: .compact)
          }
        }

        ForEach(TaskPropertyKey.listGroups.indices, id: \.self) { index in
          let group = TaskPropertyKey.listGroups[index]
          TaskPropertyVisibility(title: LocalizedStringKey(group.title), selection: $w.listProperties, keys: group.keys)
        }
      }
    }
  }
#endif
