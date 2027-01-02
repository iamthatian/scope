#if TASKS && os(macOS)
import AppKit

final class TaskOrderControls: TaskForm {
  init(_ session: SidebarSession) {
    super.init()
    let sorts = ["", "priority", "date", "effort", "duration", "modified"]
    let grouping = ["", "Tag", "Status", "Priority", "Project", "Section", "Milestone"]
    label("Sort by")
    choice("Sort by", ["Default", "Priority", "Due date", "Effort", "Duration", "Modified"],
      index: sorts.firstIndex(of: session.criteria.sort ?? "") ?? 0) { session.criteria.sort = $0 == 0 ? nil : sorts[$0] }
    label("Group by")
    choice("Group by", ["Default"] + grouping.dropFirst().map { Kind.tasks.groupingDisplayName($0) },
      index: grouping.firstIndex(of: session.criteria.grouping ?? "") ?? 0) { session.criteria.grouping = $0 == 0 ? nil : grouping[$0] }
  }
  required init?(coder: NSCoder) { nil }
}
#endif
