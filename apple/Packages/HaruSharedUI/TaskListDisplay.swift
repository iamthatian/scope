#if TASKS && os(iOS)
  import SwiftUI

  struct TaskListDisplay: View {
    @ObservedObject var w: TaskList

    var body: some View {
      VStack(alignment: .leading, spacing: 10) {
        if w.currentListHasChildren {
          HaruPropertyRow(label: "Scope", labelWidth: 72) {
            HaruSelect(
              label: "Scope",
              selection: w.includeSublists,
              options: [
                HaruSelectionOption(id: true, title: "Include sublists"),
                HaruSelectionOption(id: false, title: "This list only"),
              ],
              variant: .subtle,
              scale: .compact,
              popoverID: "tasks-display-scope",
              expand: true,
              allowNesting: true
            ) { w.includeSublists = $0 }
          }
        }

        if w.scope == .all && w.group.isEmpty {
          HaruPropertyRow(label: "Subtasks", labelWidth: 72) {
            HaruSelect(
              label: "Subtasks",
              selection: w.nestSubtasksInList,
              options: [
                HaruSelectionOption(id: true, title: "Nested"),
                HaruSelectionOption(id: false, title: "Flat"),
              ],
              variant: .subtle,
              scale: .compact,
              popoverID: "tasks-display-subtasks",
              expand: true,
              allowNesting: true
            ) { w.nestSubtasksInList = $0 }
          }
        }

        HaruPropertyRow(label: "Sort by", labelWidth: 72) {
          let sortOptions: [HaruSelectionOption<String?>] = [
            HaruSelectionOption(id: nil, title: "Default"),
            HaruSelectionOption(id: "priority", title: "Priority"),
            HaruSelectionOption(id: "date", title: "Deadline"),
            HaruSelectionOption(id: "planned", title: "Planned"),
            HaruSelectionOption(id: "effort", title: "Effort"),
            HaruSelectionOption(id: "duration", title: "Duration"),
            HaruSelectionOption(id: "modified", title: "Modified"),
          ]
          HaruSelect(
            label: "Sort by",
            selection: w.filter.sort,
            options: sortOptions,
            variant: .subtle,
            scale: .compact,
            popoverID: "tasks-display-sort",
            expand: true,
            allowNesting: true
          ) { w.setSort($0) }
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
            selection: w.filter.grouping,
            options: groupOptions,
            variant: .subtle,
            scale: .compact,
            popoverID: "tasks-display-group",
            expand: true,
            allowNesting: true
          ) { w.setGrouping($0) }
        }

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

        Divider().overlay(HaruColors.borderSubtle)

        if w.supportsHabitRows && !w.catalog.groups(.habit).isEmpty {
          Toggle("Show habits", isOn: $w.showHabits)
            .font(HaruTypography.compactControl).toggleStyle(.switch).controlSize(.mini)
        }
        if !w.group.isEmpty || (w.supportsHabitRows && w.showHabits && !w.catalog.groups(.habit).isEmpty) {
          Toggle("Show completed", isOn: $w.showCompletedInList)
            .font(HaruTypography.compactControl)
            .toggleStyle(.switch)
            .controlSize(.mini)
        }
        TaskPropertyVisibility(title: "List properties", selection: $w.listProperties)
      }
      .padding(12)
      .frame(width: 310)
    }
  }
#endif
