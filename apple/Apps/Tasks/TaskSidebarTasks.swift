import SwiftUI

struct TaskSidebarTasks: View {
  @ObservedObject var w: TaskList
  @ObservedObject var session: SidebarSession
  @StateObject private var query: TaskList
  @SwiftUI.State private var showingOptions = false
  @SwiftUI.State private var targeted = false
  @SwiftUI.State private var suppressed = Set<UUID>()
  @SwiftUI.State private var pending = Set<UUID>()

  init(w: TaskList, session: SidebarSession) {
    self.w = w
    self.session = session
    _query = StateObject(wrappedValue: TaskList(projectionOf: w))
  }

  private var dragScope: DropPresentationID {
    DropPresentationID(paneID: ObjectIdentifier(w), surface: "sidebar-tasks")
  }

  private struct Input: Equatable {
    let library, catalog: UUID
    let source, search: String
    let criteria: SearchFilter
  }

  private func reload(_ input: Input) {
    let saved = w.catalog.groups(.search).first { input.source == "saved." + $0.id }
    if input.source.hasPrefix("saved.") && (saved == nil || saved.flatMap(w.destinationTitle) == nil) {
      session.source = "scope.All"
      return
    }
    let key = saved.map(w.destinationKey) ?? input.source
    let group = key.hasPrefix("list.") ? String(key.dropFirst(5)) : ""
    if !group.isEmpty && w.catalog.activeGroup(group) == nil {
      session.source = "scope.All"
      return
    }
    let scope = Scope.allCases.first { key == "scope." + $0.rawValue } ?? .all
    var filter = saved?.filter ?? SearchFilter()
    let rules = [filter.rule, input.criteria.rule].compactMap { $0 }
    filter.rule = rules.count > 1 ? TaskRule(op: "all", children: rules) : rules.first
    filter.sort = input.criteria.sort ?? saved?.viewPresentation?.sort ?? filter.sort
    filter.grouping = input.criteria.grouping ?? saved?.viewPresentation?.grouping ?? filter.grouping
    query.configureProjection(scope: scope, group: group, criteria: filter, search: input.search)
    if !session.selection.isEmpty { session.selection.formIntersection(query.visible.map(\.id)) }
  }

  var body: some View {
    let input = Input(library: w.libraryRevision, catalog: w.catalogRevision,
      source: session.source, search: session.search, criteria: session.criteria)
    VStack(spacing: 8) {
      HStack {
        sourceMenu
        Spacer(minLength: 0)
        options
        Button { w.openComposer(query.currentCreationContext()) } label: {
          Label("Add task", systemImage: "plus")
        }.labelStyle(.iconOnly).haruTooltip("Add task")
      }.buttonStyle(.plain)
      HaruSearchField(text: $session.search, placeholder: "Search tasks")
      if !session.selection.isEmpty {
        HStack {
          Text("\(session.selection.count) selected")
          Spacer()
          Button("Clear") { session.selection.removeAll() }
        }.font(.caption)
      }
      collection
    }
    .font(.callout).padding(.horizontal, 12)
    .onChange(of: input, initial: true) { old, new in
      if old.source != new.source || old.criteria != new.criteria || old.search != new.search {
        w.cancelConfigurationDrag()
        session.selection.removeAll()
        session.position.scrollTo(edge: .top)
      }
      reload(new)
    }
    .onReceive(DragSessionCoordinator.shared.$stateRevision) { _ in
      suppressed = DragSessionCoordinator.shared.suppressedSourceTaskIDs(in: dragScope)
    }
  }

  private var sourceMenu: some View {
    let scopes: [Scope] = [.inbox, .today, .upcoming, .all]
    let choices = scopes.map { HaruSelectionOption(id: "scope." + $0.rawValue, title: $0.label) }
      + w.catalog.groups(.project).map { HaruSelectionOption(id: "list." + $0.id, title: $0.name) }
      + w.catalog.groups(.search).filter { $0.filter != nil && w.destinationTitle($0) != nil }
        .map { HaruSelectionOption(id: "saved." + $0.id, title: $0.name) }
    return HaruSelect(label: "Source", selection: session.source, options: choices,
      variant: .subtle, scale: .compact, searchable: true, popoverID: "sidebar-source") { source in
        session.source = source
        session.criteria = SearchFilter()
      }
  }

  private var options: some View {
    Button { showingOptions.toggle() } label: {
      Image(systemName: session.criteria.hasCriteria ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
    }
    .accessibilityLabel("Filter and sort tasks")
    .haruAnchoredPopover(id: "sidebar-task-options", isPresented: $showingOptions, allowNesting: true) {
      VStack(alignment: .leading, spacing: 10) {
        NativeChoice(label: "Open tasks", title: "Open tasks", expand: true) { session.criteria.rule = nil }
        NativeChoice(label: "Unscheduled", title: "Unscheduled", expand: true) { session.filterUnset("date") }
        NativeChoice(label: "Unprioritized", title: "Unprioritized", expand: true) { session.filterUnset("priority") }
        TaskCriteria(criteria: $session.criteria, catalog: w.catalog)
        Divider()
        TaskOrderControls(sort: $session.criteria.sort, grouping: $session.criteria.grouping)
      }.padding(14).frame(width: 340)
    }
  }

  private var collection: some View {
    let selected = session.selection.isEmpty ? [] : query.visible.filter { session.selection.contains($0.id) }
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 3) {
        if targeted || !pending.isEmpty {
          CalendarSlot().frame(height: DragSessionCoordinator.shared.draggedItemHeight ?? 30)
            .padding(.horizontal, 6)
        }
        ForEach(query.sections) { section in
          if let label = section.label ?? section.day?.formatted(date: .abbreviated, time: .omitted) { Text(label).font(.caption.bold()).foregroundStyle(.secondary) }
          ForEach(section.rows) { row in
            taskRow(row, selected: selected)
          }
        }
      }.scrollTargetLayout()
    }
    .scrollPosition($session.position)
    .overlay { if query.sections.allSatisfy({ $0.rows.isEmpty }) && !targeted { Text("No tasks").foregroundStyle(.secondary) } }
    .contentShape(Rectangle())
    .calendarStringDrop { values, _ in
      targeted = false
      guard let spec = dropSpec else { return false }
      let rows = w.droppedTasks(from: values).filter {
        !$0.trashed && $0.completed == nil && $0.canceled == nil &&
          (session.criteria.rule == nil || $0.scheduledStart != nil)
      }
      guard !rows.isEmpty else { return false }
      pending = Set(rows.map(\.id))
      let accepted = w.commitTaskDrop(rows, spec: spec) { _ in pending.removeAll() }
      if !accepted { pending.removeAll() }
      return accepted
    } isTargeted: { targeted = $0 && dropSpec != nil }
    .calendarDragSurface()
  }

  private var dropSpec: TaskMoveSpec? {
    guard !session.source.hasPrefix("saved."), session.search.isEmpty else { return nil }
    var spec = TaskMoveSpec()
    if session.criteria.rule != nil {
      guard session.unscheduled, query.scope == .all || query.scope == .inbox else { return nil }
      spec.schedule = .clear
    }
    if !query.group.isEmpty {
      guard w.catalog.activeGroup(query.group) != nil else { return nil }
      spec.project = .set(query.group)
    } else if query.scope == .inbox { spec.project = .clear }
    else if query.scope == .today { spec.schedule = .set(.now) }
    else if session.criteria.rule == nil { return nil }
    return spec
  }

  private func taskRow(_ row: Todo, selected: [Todo]) -> some View {
    let chosen = session.selection.contains(row.id)
    let rows = chosen ? selected : [row]
    return HStack(spacing: 7) {
      TaskCompletionButton(w: w, row: row)
      Button {
        if NSEvent.modifierFlags.contains(.command) { session.selection.formSymmetricDifference([row.id]) }
        else { w.endSelection(); w.selected = row.id }
      } label: {
        Text(row.name).lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
      }
      if let estimate = row.estimate { Text("\(estimate)m").font(.caption).foregroundStyle(.secondary) }
      Button { session.selection.formSymmetricDifference([row.id]) } label: {
        Image(systemName: chosen ? "checkmark.square.fill" : "square").foregroundStyle(.secondary)
      }.accessibilityLabel("Select task")
    }
    .buttonStyle(.plain).padding(5)
    .background(Kind.tasks.tint.opacity(chosen ? 0.12 : 0), in: .rect(cornerRadius: 6))
    .sourceDragSource(payload: { rows.map(\.referenceText).joined(separator: "\n") },
      onBegin: { size in
        DragSessionCoordinator.shared.beginTaskDrag(ids: rows.map(\.id), itemHeight: size.height,
          itemWidth: size.width, sourceKind: .other, sourceScope: dragScope)
      }, onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) },
      preview: { CalendarUnscheduledTaskPreview(name: row.name, showsBlockButton: false, measured: $0) })
    .calendarLanding(false, id: row.id, moving: suppressed.contains(row.id))
  }
}
