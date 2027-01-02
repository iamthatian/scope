import AppKit
import Combine

final class TaskSidebarTasks: DesktopSurface, NSSearchFieldDelegate {
  private let w: TaskList
  private let session: SidebarSession
  private let query: TaskList
  private var pending = Set<UUID>()
  private var targeted = false
  private var viewportRevision = 0
  private var previous: Input?
  private var coordinator: TaskTableSurface.Coordinator?
  private var scroll: NSScrollView?
  private var subscriptions = Set<AnyCancellable>()
  private let source = NSPopUpButton(frame: .zero, pullsDown: false)
  private let search = NSSearchField()
  private let empty = NSTextField(labelWithString: "No tasks")
  private var choices: [(String, String)] = []
  private lazy var options = DesktopButton("line.3.horizontal.decrease.circle", label: "Filter and sort tasks") { [weak self] in self?.filter() }
  private lazy var add = DesktopButton("plus", label: "Add task") { [weak self] in
    guard let self else { return }
    self.w.openComposer(self.query.currentCreationContext())
  }
  private var popup: NSPopover?
  init(w: TaskList, session: SidebarSession) {
    self.w = w
    self.session = session
    query = session.query(for: w)
    super.init()
    source.target = self
    source.action = #selector(selectSource)
    source.isBordered = false
    source.font = HaruTypography.controlMedium
    search.placeholderString = "Search tasks"
    search.stringValue = session.search
    search.delegate = self
    empty.textColor = HaruColors.textSecondary
    [source, search, empty, options, add].forEach { addSubview($0) }
    registerForDraggedTypes([.string, .URL])
    session.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }.store(in: &subscriptions)
    query.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.needsLayout = true }.store(in: &subscriptions)
    refresh()
  }
  required init?(coder: NSCoder) { nil }
  @objc private func selectSource() {
    guard choices.indices.contains(source.indexOfSelectedItem) else { return }
    session.source = choices[source.indexOfSelectedItem].0
    session.criteria = SearchFilter()
  }
  func controlTextDidChange(_ obj: Notification) { session.search = search.stringValue }

  private func filter() {
    let panel = TaskFormController()
    let session = self.session
    panel.form.button("Open tasks") { session.criteria.rule = nil }
    panel.form.button("Unscheduled") { session.filterUnset("date") }
    panel.form.button("Unprioritized") { session.filterUnset("priority") }
    panel.form.append(TaskCriteria(criteria: session.criteria, catalog: w.catalog) { session.criteria.rule = $0.rule })
    panel.form.append(TaskOrderControls(session))
    let popup = NSPopover()
    self.popup = popup
    popup.contentViewController = panel
    popup.behavior = .transient
    popup.contentSize = CGSize(width: 340, height: 460)
    popup.show(relativeTo: options.bounds, of: options, preferredEdge: .minX)
  }

  func refresh() {
    let input = Input(library: w.libraryRevision, catalog: w.catalogRevision, source: session.source,
      search: session.search, criteria: session.criteria)
    if previous != input {
      if let previous, previous.source != input.source || previous.criteria != input.criteria || previous.search != input.search {
        w.cancelConfigurationDrag()
        query.endSelection()
        session.tasksPosition.offset = .zero
        viewportRevision &+= 1
      }
      if previous?.catalog != input.catalog {
        choices = [Scope.inbox, .today, .upcoming, .all].map { ("scope." + $0.rawValue, $0.label) }
        choices += w.catalog.groups(.project).map { ("list." + $0.id, $0.name) }
        choices += w.catalog.groups(.search).filter { $0.filter != nil && w.destinationTitle($0) != nil }.map { ("saved." + $0.id, $0.name) }
        source.removeAllItems()
        for (index, choice) in choices.enumerated() { source.menu?.insertItem(withTitle: choice.1, action: nil, keyEquivalent: "", at: index) }
      }
      previous = input
      source.selectItem(at: choices.firstIndex { $0.0 == session.source } ?? 0)
      reload(input)
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let width = max(0, bounds.width - 32)
    source.frame = CGRect(x: 12, y: 10, width: max(0, width - 60), height: 26)
    options.frame = CGRect(x: bounds.width - 72, y: 10, width: 26, height: 26)
    add.frame = CGRect(x: bounds.width - 42, y: 10, width: 26, height: 26)
    search.frame = CGRect(x: 16, y: 44, width: width, height: 24)
    empty.frame = CGRect(x: 16, y: 85, width: width, height: 22)
    let isEmpty = query.sections.allSatisfy { $0.rows.isEmpty }
    empty.isHidden = !isEmpty
    let ordered = !isEmpty && query.filter.sort == nil && session.criteria.rule == nil
      && !session.source.hasPrefix("saved.") && session.search.isEmpty
    let surface = TaskTableSurface(w: query, sections: query.sections,
      folded: query.foldedSections, foldedTasks: query.effectiveFolded, habitsCollapsed: true,
      properties: [.estimate], compactSubtasks: true, flatView: query.isFlatSubtaskView,
      inlineSubtaskParentID: nil, listWidth: width, contentInset: 0,
      selecting: query.selecting, selection: query.selection, remainder: [],
      sidebar: .init(owner: w, position: session.tasksPosition, viewportRevision: viewportRevision, ordered: ordered))
    if coordinator == nil {
      let coordinator = TaskTableSurface.Coordinator(surface)
      self.coordinator = coordinator
      let scroll = surface.makeScroll(coordinator)
      self.scroll = scroll
      addSubview(scroll)
    }
    scroll?.isHidden = isEmpty
    scroll?.frame = CGRect(x: 16, y: 80, width: width, height: max(0, bounds.height - 80))
    coordinator?.update(surface, style: BoardStyle(displayScale: window?.backingScaleFactor ?? 2,
      dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua,
      rtl: userInterfaceLayoutDirection == .rightToLeft, accessibilityReduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion))
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    targeted = dropSpec != nil && !taskDropValues(sender).isEmpty
    needsDisplay = true
    return targeted ? .move : []
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { targeted = false; needsDisplay = true }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    defer { needsDisplay = true }
    return transfer(taskDropValues(sender), .zero)
  }
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if targeted || !pending.isEmpty {
      Kind.tasks.tint.withAlphaComponent(0.13).setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 6), xRadius: 8, yRadius: 8).fill()
    }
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
    if query.selecting { query.reconcileSelection(visibleIDs: Set(query.visible.map(\.id))) }
  }

  private func transfer(_ values: [String], _ location: CGPoint) -> Bool {
    targeted = false
    guard let spec = dropSpec else { return false }
    let local = DragSessionCoordinator.shared.localPayload != nil
    let rows = w.droppedTasks(from: values, expandSelection: local).filter {
      !$0.trashed && $0.completed == nil && $0.canceled == nil &&
        (session.criteria.rule == nil || $0.scheduledStart != nil)
    }
    guard !rows.isEmpty else { return false }
    pending = Set(rows.map(\.id))
    let accepted = w.commitTaskDrop(rows, spec: spec) { [weak self] _ in self?.pending.removeAll(); self?.needsDisplay = true }
    if !accepted { pending.removeAll() }
    return accepted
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
}
