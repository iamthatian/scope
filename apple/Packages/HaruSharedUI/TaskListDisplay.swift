#if TASKS && os(macOS)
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
      TaskOrderSelect(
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
      TaskOrderSelect(
        label: "Group by",
        selection: grouping,
        options: groupOptions,
        popoverID: "tasks-display-group"
      ) { grouping = $0 }
    }
  }

  struct TaskOrderSelect<ID: Hashable>: View {
    let label: LocalizedStringResource
    let selection: ID
    let options: [HaruSelectionOption<ID>]
    let popoverID: String
    let onSelect: (ID) -> Void

    var body: some View {
      HStack(spacing: 0) {
        Text(label)
          .font(HaruTypography.compactControl)
          .foregroundStyle(HaruColors.textPrimary)
          .accessibilityHidden(true)
        Spacer(minLength: 8)
        HaruSelect(
          label: String(localized: label), selection: selection, options: options,
          variant: .inline, scale: .compact, popoverID: popoverID,
          tooltipPolicy: .whenTruncated, chevron: .down, allowNesting: true,
          onSelect: onSelect
        )
      }
    }
  }

#endif
