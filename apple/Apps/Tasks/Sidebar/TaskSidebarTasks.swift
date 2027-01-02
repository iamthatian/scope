import AppKit
import Combine

final class TaskSidebarTasks: DesktopSurface, NSSearchFieldDelegate, RetainedSurface {
  private let w: TaskList
  private let session: SidebarSession
  private let query: TaskList
  private var pending = Set<UUID>()
  private var targeted = false
  private var viewportRevision = 0
  private var previous: Input?
  private var coordinator: TaskTableSurface.Coordinator?
  private var lastSurfaceKey: SurfaceKey?
  private var scroll: NSScrollView?
  private var subscriptions = Set<AnyCancellable>()
  private var active = true
  private let source = NSPopUpButton(frame: .zero, pullsDown: false)
  private let header = NSView()
  private let search = NSSearchField()
  private let empty = NSTextField(labelWithString: String(localized: "No tasks"))
  private var choices: [(String, String)] = []
  private lazy var options = DesktopButton("line.3.horizontal.decrease.circle",
    label: String(localized: "Filter and sort tasks")) { [weak self] in self?.filter() }
  private lazy var add = DesktopButton("plus", label: String(localized: "Add task")) { [weak self] in
    guard let self else { return }
    self.w.openComposer(self.query.currentCreationContext())
  }
  private var filterPanel: HaruMenuPanel?
  private var filterController: SidebarFilterController?
  init(w: TaskList, session: SidebarSession) {
    self.w = w
    self.session = session
    query = session.query(for: w)
    super.init()
    source.target = self
    source.action = #selector(selectSource)
    source.isBordered = false
    source.font = HaruTypography.controlMedium
    search.placeholderString = String(localized: "Search tasks")
    search.stringValue = session.search
    search.delegate = self
    empty.textColor = HaruColors.textSecondary
    [source, options, add].forEach { header.addSubview($0) }
    [header, search, empty].forEach { addSubview($0) }
    registerForDraggedTypes([.string, .URL])
    installSubscriptions()
    refresh()
  }
  required init?(coder: NSCoder) { nil }

  func activate() {
    guard !active else { return }
    active = true
    installSubscriptions()
    refresh()
  }

  func deactivate() {
    guard active else { return }
    active = false
    subscriptions.removeAll()
    filterPanel?.close()
    filterPanel = nil
    filterController = nil
  }

  private func installSubscriptions() {
    subscriptions.removeAll()
    session.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self, self.active else { return }
      self.refresh()
    }.store(in: &subscriptions)
    query.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self, self.active else { return }
      self.needsLayout = true
    }.store(in: &subscriptions)
  }
  @objc private func selectSource() {
    guard choices.indices.contains(source.indexOfSelectedItem) else { return }
    session.source = choices[source.indexOfSelectedItem].0
    session.criteria = SearchFilter()
  }
  func controlTextDidChange(_ obj: Notification) { session.search = search.stringValue }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if window != nil, newWindow == nil {
      filterPanel?.close()
    }
    super.viewWillMove(toWindow: newWindow)
  }

  private func filter() {
    if let filterPanel {
      filterPanel.close()
      return
    }
    guard options.window != nil else { return }
    let controller = SidebarFilterController(session: session, catalog: w.catalog, width: HaruMetrics.Menu.width)
    controller.onResize = { [weak self, weak controller] size in
      guard let self, let controller, let panel = self.filterPanel,
        panel.contentViewController === controller, panel.parent != nil else { return }
      panel.position(size: size, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }
    let panel = HaruMenuPanel(controller: controller)
    filterController = controller
    filterPanel = panel
    panel.didClose = { [weak self, weak panel] in
      guard let self, self.filterPanel === panel else { return }
      self.filterPanel = nil
      self.filterController = nil
    }
    panel.show(from: options, size: controller.measuredSize)
  }

  func refresh() {
    guard active else { return }
    let input = Input(library: w.libraryRevision, catalog: w.catalogRevision, source: session.source,
      search: session.search, criteria: session.criteria)
    guard previous != input else { return }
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
    needsLayout = true
  }

  private struct SurfaceKey {
    let library, catalog: UUID
    let rows: UInt64
    let visit: Int
    let source, search: String
    let criteria: SearchFilter
    let width: CGFloat
    let ordered: Bool
    let viewportRevision: Int
    let foldedSections: Set<String>
    let foldedTasks: Set<UUID>
    let selecting: Bool
    let selection: Set<UUID>
    let position: CGPoint
    let scale: CGFloat
    let dark, rtl, reduceMotion: Bool
    let sections: [TaskSection]
  }

  private static func sameSurface(_ lhs: SurfaceKey, _ rhs: SurfaceKey) -> Bool {
    lhs.library == rhs.library && lhs.catalog == rhs.catalog && lhs.rows == rhs.rows
      && lhs.visit == rhs.visit && lhs.source == rhs.source && lhs.search == rhs.search
      && lhs.criteria == rhs.criteria && lhs.width == rhs.width && lhs.ordered == rhs.ordered
      && lhs.viewportRevision == rhs.viewportRevision && lhs.foldedSections == rhs.foldedSections
      && lhs.foldedTasks == rhs.foldedTasks && lhs.selecting == rhs.selecting
      && lhs.selection == rhs.selection && lhs.position == rhs.position && lhs.scale == rhs.scale
      && lhs.dark == rhs.dark && lhs.rtl == rhs.rtl && lhs.reduceMotion == rhs.reduceMotion
      && Self.sameSections(lhs.sections, rhs.sections)
  }

  private static func sameSections(_ lhs: [TaskSection], _ rhs: [TaskSection]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    for (a, b) in zip(lhs, rhs) {
      if a.sharesTaskSnapshot(with: b) { continue }
      guard a.day == b.day, a.label == b.label, a.stage == b.stage, a.listID == b.listID,
        a.milestoneID == b.milestoneID, a.habits.count == b.habits.count,
        zip(a.habits, b.habits).allSatisfy({ $0.id == $1.id && $0.amount == $1.amount && $0.total == $1.total }),
        a.rows.count == b.rows.count,
        zip(a.rows, b.rows).allSatisfy({ $0.id == $1.id && $0.revision == $1.revision })
      else { return false }
    }
    return true
  }

  override func layout() {
    super.layout()
    guard active else { return }
    let width = max(0, bounds.width - 32)
    header.frame = CGRect(x: 16, y: 12, width: width, height: HaruMetrics.AccessorySidebar.headerHeight)
    source.frame = CGRect(x: 0, y: 1, width: max(0, width - 60), height: 26)
    options.frame = CGRect(x: width - 52, y: 1, width: 26, height: 26)
    add.frame = CGRect(x: width - 26, y: 1, width: 26, height: 26)
    search.frame = CGRect(x: 16, y: 44, width: width, height: 24)
    empty.frame = CGRect(x: 16, y: 85, width: width, height: 22)
    #if TASKS && os(macOS) && HARU_BENCH
      AccessorySidebarProbe.record("tasks", header)
    #endif
    let sections = query.sections
    let isEmpty = sections.allSatisfy { $0.rows.isEmpty }
    empty.isHidden = !isEmpty
    let ordered = !isEmpty && query.filter.sort == nil && session.criteria.rule == nil
      && !session.source.hasPrefix("saved.") && session.search.isEmpty
    let scale = window?.backingScaleFactor ?? 2
    let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let listWidth = max(0, bounds.width)
    let scrollFrame = CGRect(x: 0, y: 80, width: listWidth, height: max(0, bounds.height - 80))
    if let scroll {
      if scroll.frame != scrollFrame { scroll.frame = scrollFrame }
      if scroll.isHidden != isEmpty { scroll.isHidden = isEmpty }
    }
    guard !isEmpty else {
      lastSurfaceKey = nil
      return
    }
    let key = SurfaceKey(
      library: w.libraryRevision, catalog: w.catalogRevision, rows: query.rowsRevision,
      visit: query.visitNumber, source: session.source, search: session.search,
      criteria: session.criteria, width: listWidth, ordered: ordered,
      viewportRevision: viewportRevision, foldedSections: query.foldedSections,
      foldedTasks: query.effectiveFolded, selecting: query.selecting, selection: query.selection,
      position: session.tasksPosition.offset, scale: scale, dark: dark, rtl: rtl,
      reduceMotion: reduceMotion, sections: sections)
    let unchanged = coordinator != nil && lastSurfaceKey.map { Self.sameSurface($0, key) } == true
    if !unchanged {
      lastSurfaceKey = key
      let surface = TaskTableSurface(w: query, sections: sections,
        folded: query.foldedSections, foldedTasks: query.effectiveFolded, habitsCollapsed: true,
        properties: [.estimate], compactSubtasks: true, flatView: query.isFlatSubtaskView,
        inlineSubtaskParentID: nil, listWidth: listWidth, contentInset: 0,
        selecting: query.selecting, selection: query.selection, remainder: [],
        sidebar: .init(owner: w, position: session.tasksPosition, viewportRevision: viewportRevision, ordered: ordered))
      if coordinator == nil {
        let coordinator = TaskTableSurface.Coordinator(surface)
        self.coordinator = coordinator
        let scroll = surface.makeScroll(coordinator)
        self.scroll = scroll
        addSubview(scroll)
        scroll.frame = scrollFrame
        scroll.isHidden = isEmpty
      }
      coordinator?.update(surface, style: BoardStyle(displayScale: scale, dark: dark,
        rtl: rtl, accessibilityReduceMotion: reduceMotion))
    }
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

/// Content for the contextual filter/sort menu. The panel measures this
/// controller's view and resizes in place as the nested rule builder changes
/// shape, so selecting a nested property never dismisses the owning menu.
@MainActor private final class SidebarFilterController: NSViewController {
  private let session: SidebarSession
  private let catalog: Catalog
  private let width: CGFloat
  private let conditionsLabel = NSTextField(labelWithString: String(localized: "Conditions"))
  private let topDivider = BoardSeparator()
  private let bottomDivider = BoardSeparator()
  private var quickRows: [BoardMenuItem] = []
  private var ruleControls: TaskRuleControls?
  private var orderControls: TaskOrderControls?
  private var contentSize = CGSize.zero
  var onResize: ((CGSize) -> Void)?

  init(session: SidebarSession, catalog: Catalog, width: CGFloat) {
    self.session = session
    self.catalog = catalog
    self.width = width
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic sidebar filter") }

  var measuredSize: CGSize { contentSize }
  private var contentWidth: CGFloat {
    max(0, width - 2 * HaruMetrics.Menu.padding)
  }

  override func loadView() {
    let root = BoardPanelSurface()
    root.wantsLayer = true
    view = root
    quickRows = [
      quickAction(String(localized: "Open tasks"), symbol: "line.3.horizontal.decrease") { [weak self] in
        guard let self else { return }
        self.session.criteria.rule = nil
        self.ruleControls?.setRule(nil)
      },
      quickAction(String(localized: "Unscheduled"), symbol: "calendar") { [weak self] in
        guard let self else { return }
        self.session.filterUnset("date")
        self.ruleControls?.setRule(self.session.criteria.rule)
      },
      quickAction(String(localized: "Unprioritized"), symbol: "flag") { [weak self] in
        guard let self else { return }
        self.session.filterUnset("priority")
        self.ruleControls?.setRule(self.session.criteria.rule)
      },
    ]
    for row in quickRows { root.addSubview(row) }
    conditionsLabel.font = HaruTypography.menuSection
    conditionsLabel.textColor = HaruColors.menuSecondaryText
    root.addSubview(conditionsLabel)
    let controls = TaskRuleControls(catalog: catalog, width: contentWidth)
    controls.onChange = { [weak session] rule in session?.criteria.rule = rule }
    controls.onHeightChange = { [weak self] in self?.layoutContent(notify: true) }
    root.addSubview(controls)
    ruleControls = controls
    let order = TaskOrderControls(session, width: contentWidth)
    root.addSubview(order)
    orderControls = order
    root.addSubview(topDivider)
    root.addSubview(bottomDivider)
    controls.setRule(session.criteria.rule)
    layoutContent(notify: false)
  }

  private func quickAction(_ title: String, symbol: String, run: @escaping () -> Void) -> BoardMenuItem {
    let item = BoardMenuItem(title, symbol: symbol, click: run)
    item.onHover = { [weak item] in item?.keyboardHighlighted = true }
    item.onHoverEnd = { [weak item] in item?.keyboardHighlighted = false }
    return item
  }

  private func layoutContent(notify: Bool) {
    let padding = HaruMetrics.Menu.padding
    let cw = contentWidth
    let rowHeight = HaruMetrics.Menu.rowHeight
    let headerFont = HaruTypography.menuSection
    let headerHeight = ceil(headerFont.ascender - headerFont.descender + headerFont.leading)
    let rowGap = HaruMetrics.Menu.padding / 2
    let separatorHeight = HaruMetrics.borderWidth
    var y = padding
    for row in quickRows {
      row.frame = CGRect(x: padding, y: y, width: cw, height: rowHeight)
      y += rowHeight
    }
    let sectionGap = HaruMetrics.Menu.sectionSpacing
    y += sectionGap
    topDivider.frame = CGRect(x: padding, y: y, width: cw, height: separatorHeight)
    y += separatorHeight + sectionGap
    conditionsLabel.frame = CGRect(x: padding, y: y, width: cw, height: headerHeight)
    y += headerHeight + rowGap
    if let ruleControls {
      let height = ruleControls.preferredHeight
      ruleControls.frame = CGRect(x: padding, y: y, width: cw, height: height)
      y += height
    }
    y += sectionGap
    bottomDivider.frame = CGRect(x: padding, y: y, width: cw, height: separatorHeight)
    y += separatorHeight + sectionGap
    if let orderControls {
      let height = orderControls.preferredHeight
      orderControls.frame = CGRect(x: padding, y: y, width: cw, height: height)
      y += height
    }
    y += padding
    contentSize = CGSize(width: width, height: ceil(y))
    if view.window == nil { view.setFrameSize(contentSize) }
    view.layoutSubtreeIfNeeded()
    if notify { onResize?(contentSize) }
  }
}
