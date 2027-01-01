#if TASKS
  import SwiftUI

  struct TaskOrderControls: View {
    @Binding var sort: String?
    @Binding var grouping: String?
    var body: some View {
      HaruPropertyRow(label: "Sort by", labelWidth: 72) {
        let sortOptions: [HaruSelectionOption<String?>] = [
          HaruSelectionOption(id: nil, title: "Default"),
          HaruSelectionOption(id: "priority", title: "Priority"),
          HaruSelectionOption(id: "date", title: "Due date"),
          HaruSelectionOption(id: "effort", title: "Effort"),
          HaruSelectionOption(id: "duration", title: "Estimate"),
          HaruSelectionOption(id: "modified", title: "Modified"),
        ]
        HaruSelect(
          label: "Sort by",
          selection: sort,
          options: sortOptions,
          variant: .subtle,
          scale: .compact,
          popoverID: "tasks-display-sort",
          expand: true,
          allowNesting: true
        ) { sort = $0 }
      }

      HaruPropertyRow(label: "Group by", labelWidth: 72) {
        let groupOptions: [HaruSelectionOption<String?>] =
          [HaruSelectionOption(id: nil, title: "Default")]
          + ["Tag", "Status", "Priority", "Project", "Section", "Milestone"].map { mode in
            HaruSelectionOption(
              id: Optional(mode),
              title: Kind.tasks.groupingDisplayName(mode)
            )
          }
        HaruSelect(
          label: "Group by",
          selection: grouping,
          options: groupOptions,
          variant: .subtle,
          scale: .compact,
          popoverID: "tasks-display-group",
          expand: true,
          allowNesting: true
        ) { grouping = $0 }
      }
    }
  }

  struct TaskListDisplay: View {
    @ObservedObject var w: TaskList

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        TaskOrderControls(sort: Binding(get: { w.filter.sort }, set: w.setSort),
          grouping: Binding(get: { w.filter.grouping }, set: w.setGrouping))

        HaruPropertyRow(label: "Status text", labelWidth: 72) {
          HaruSelect(
            label: "Status text",
            selection: w.statusLabelMode,
            options: TaskStatusLabelMode.allCases.map {
              HaruSelectionOption(id: $0, title: $0.title)
            },
            variant: .subtle,
            scale: .compact,
            popoverID: "tasks-display-status-mode",
            expand: true,
            allowNesting: true
          ) { w.statusLabelMode = $0 }
        }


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
        TaskPropertyVisibility(title: "List properties", selection: $w.listProperties)
      }
    }
  }
#endif
