import SwiftUI

extension Todo {
  var breadcrumbSymbol: String {
    canceled != nil ? "xmark.circle" : completed != nil ? "checkmark.circle.fill" : "circle"
  }
}

@MainActor
enum TaskCrumb: Identifiable {
  case list(CollectionRecord)
  case task(Todo)
  case habits
  case inbox
  case scope(Scope)
  case history
  case projects

  nonisolated var id: String {
    switch self {
    case .habits: "scope.habits"
    case .list(let list): "list." + list.id
    case .task(let task): "task." + task.id.uuidString
    case .inbox: "scope.inbox"
    case .scope(let scope): "scope." + scope.rawValue
    case .history: "scope.history"
    case .projects: "scope.projects"
    }
  }

  var title: String {
    switch self {
    case .habits: Scope.habits.label
    case .list(let list): list.name
    case .task(let task): task.name
    case .inbox: Scope.inbox.label
    case .scope(let scope): scope.label
    case .history: String(localized: "History")
    case .projects: String(localized: "Projects")
    }
  }

  var icon: Image {
    switch self {
    case .habits: Image(systemName: Scope.habits.icon)
    case .list(let list): Image(systemName: list.listIconName)
    case .task(let task): Image(systemName: task.breadcrumbSymbol)
    case .inbox: Image(systemName: Scope.inbox.icon)
    case .scope(let scope): Image(systemName: scope.icon)
    case .history: Image(systemName: "book.closed")
    case .projects: Image(systemName: "square.stack")
    }
  }

  var tint: Color {
    switch self {
    case .habits: Scope.habits.color
    case .list(let list): list.listTintColor
    case .task(let task): task.completed == nil ? .secondary : Kind.tasks.tint
    case .inbox: Scope.inbox.color
    case .scope(let scope): scope.color
    case .history: .secondary
    case .projects: Kind.tasks.tint
    }
  }

  func open(in w: TaskList) {
    let owner = w.sourceLibrary as? TaskList ?? w
    if owner.secondPane != nil { owner.secondaryActive = owner !== w }
    func closeTask() {
      if w.graphFocus != nil { w.returnToGraphTask() }
      w.highlighted = nil
      w.selected = nil
    }
    switch self {
    case .list(let list):
      if w.group == list.id { closeTask() }
      else { w.browse(group: list.id); w.selected = nil }
    case .habits:
      if w.scope == .habits && w.group.isEmpty { closeTask() }
      else { w.browse(.habits) }
    case .inbox:
      if w.scope == .inbox && w.group.isEmpty { closeTask() }
      else { w.browse(.inbox); w.selected = nil }
    case .scope(let scope):
      if w.scope == scope && w.group.isEmpty { closeTask() }
      else { w.browse(scope); w.selected = nil }
    case .history, .projects:
      closeTask()
    case .task(let task):
      if w.graphFocus == task.id { w.returnToGraphTask() }
      else { w.selected = task.id }
    }
  }
}

extension TaskList {
  func breadcrumbAncestors(for row: Todo) -> [TaskCrumb] {
    if let project = currentProject {
      return catalog.listAncestors(of: project.id).map(TaskCrumb.list) + [.list(project)]
    }
    if !group.isEmpty, let list = catalog.activeGroup(group) {
      return catalog.listAncestors(of: list.id).map(TaskCrumb.list) + [.list(list)]
    }
    if paneLayout == .projects { return [.projects] }
    if isHistory { return [.history] }
    if scope == .inbox { return [.inbox] }
    if scope == .habits { return [.habits] }
    if group.isEmpty { return [.scope(scope)] }
    if let id = row.collectionID, let list = catalog.activeGroup(id) {
      return catalog.listAncestors(of: id).map(TaskCrumb.list) + [.list(list)]
    }
    return [.inbox]
  }

  func ownership(of row: Todo) -> [TaskCrumb] {
    breadcrumbAncestors(for: row) + [.task(row)]
  }
}

struct TaskBreadcrumb<Current: View>: View {
  let w: TaskList
  let ancestors: [TaskCrumb]
  @ViewBuilder let current: () -> Current

  var body: some View {
    HStack(spacing: 2) {
      if !ancestors.isEmpty {
        ViewThatFits(in: .horizontal) {
          trail(ancestors.count).fixedSize()
          if ancestors.count > 1 { trail(1).fixedSize() }
          trail(0)
        }
      }
      current().layoutPriority(1)
    }
    .buttonStyle(.plain)
  }

  private func trail(_ count: Int) -> some View {
    HStack(spacing: 2) {
      if count < ancestors.count {
        HaruActionPopover {
          ForEach(ancestors.dropLast(count)) { crumb in
            Button(crumb.title) { crumb.open(in: w) }
          }
        } label: {
          Image(systemName: "ellipsis")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 26, height: 26)
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .accessibilityLabel("Show ancestors")
        .haruTooltip("Show ancestors")
        separator
      }
      ForEach(ancestors.suffix(count)) { crumb in
        BreadcrumbCrumbButton(title: crumb.title) { crumb.open(in: w) }
        separator
      }
    }
  }

  private var separator: some View {
    Image(systemName: "chevron.right")
      .font(.system(size: 9.5, weight: .semibold))
      .foregroundStyle(.tertiary)
      .frame(width: 10)
      .accessibilityHidden(true)
  }
}

private struct BreadcrumbCrumbButton: View {
  let title: String
  let action: () -> Void
  @SwiftUI.State private var hovering = false

  var body: some View {
    Button(action: action) {
      Text(verbatim: title)
        .font(.system(size: 13, weight: .regular))
        .lineLimit(1)
        .frame(maxWidth: 116)
        .foregroundStyle(hovering ? .primary : .secondary)
        .padding(.horizontal, 6)
        .frame(height: 26)
        .background(HaruColors.primaryTone(opacity: hovering ? 0.06 : 0), in: .rect(cornerRadius: 6))
        .contentShape(RoundedRectangle(cornerRadius: 6))
    }
    .buttonStyle(.plain)
    .haruTooltip("Open \(title)")
    .onHover { hovering = $0 }
  }
}

struct TaskBreadcrumbTitleButton: View {
  let title: String
  let action: () -> Void
  @SwiftUI.State private var hovering = false

  var body: some View {
    Button(action: action) {
      Text(verbatim: title)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.primary)
        .lineLimit(1)
        .padding(.horizontal, 6)
        .frame(height: 26)
        .background(HaruColors.primaryTone(opacity: hovering ? 0.06 : 0), in: .rect(cornerRadius: 6))
        .contentShape(RoundedRectangle(cornerRadius: 6))
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
  }
}
