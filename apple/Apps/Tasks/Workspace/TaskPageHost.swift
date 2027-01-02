import AppKit
import Combine

/// Retains native List, Board and Matrix renderers inside their collection
/// page. Inactive views stay mounted for warm reuse but stop drawing, hit
/// testing and accessibility until the page activates them again.
final class PaneSurfaceHost: NSView {
  private(set) weak var activeRenderer: NSView?

  override var isFlipped: Bool { true }
  override init(frame frameRect: NSRect = .zero) {
    super.init(frame: frameRect)
    wantsLayer = true
    clipsToBounds = true
  }
  required init?(coder: NSCoder) { nil }

  func prepare(_ view: NSView, frame: CGRect) {
    if view.superview !== self {
      view.removeFromSuperview()
      view.isHidden = true
      addSubview(view, positioned: .below, relativeTo: nil)
    }
    if view.frame != frame { view.frame = frame }
  }

  func activate(_ view: NSView) {
    if let active = activeRenderer, active !== view {
      active.isHidden = true
      active.setAccessibilityChildren([])
    }
    activeRenderer = view
    view.isHidden = false
    view.setAccessibilityChildren(nil)
  }

  func deactivate(_ view: NSView) {
    if activeRenderer === view { activeRenderer = nil }
    view.isHidden = true
    view.setAccessibilityChildren([])
  }

  func discardInactive(keeping active: NSView? = nil) {
    for view in subviews where view !== active { view.removeFromSuperview() }
    if active == nil { activeRenderer = nil }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard activeRenderer != nil else { return nil }
    return super.hitTest(point)
  }
}

/// Renderer-facing projection of model state. Chrome-only fields are left out
/// so opening a palette or focus control never refreshes task rows.
struct RendererModel: Equatable {
  let library: UUID
  let catalog: UUID
  let rows: UInt64
  let viewport: Int
  let visit: Int
  let viewKey: String
  let paneLayout: TaskLayout
  let layout: TaskLayout
  let isHistory: Bool
  let isHabitScope: Bool
  let scope: Scope
  let group: String
  let namedView: String?
  let graphFocus: UUID?
  let selected: UUID?
  let selecting: Bool
  let selection: Set<UUID>
  let highlighted: UUID?
  let editing: UUID?
  let selectedHabitID: String?
  let ready: Bool
  let locked: Bool
  let canUseViews: Bool
  let query: String
  let searchLoading: Bool
  let hasActiveFilter: Bool
  let error: String?
  let filter: SearchFilter
  let attentionDrilldown: TaskList.AttentionDrilldown?
  let viewSearchActive: Bool
  let viewSearchQuery: String
  let listProperties: Set<TaskPropertyKey>
  let boardProperties: Set<TaskPropertyKey>
  let boardGrouping: String
  let boardLanes: String
  let boardHidden: Bool
  let hiddenBoardColumns: Set<String>
  let timelineGroup: String?
  let timelineScale: Double?
  let timelineWeekends: Bool
  let timelineCompleted: Bool
  let showCompletedInList: Bool
  let habitsCollapsed: Bool
  let foldedSections: Set<String>

  @MainActor init(_ w: TaskList) {
    library = w.libraryRevision
    catalog = w.catalogRevision
    rows = w.rowsRevision
    viewport = w.viewportRevision
    visit = w.visitNumber
    viewKey = w.viewKey
    paneLayout = w.paneLayout
    layout = w.layout
    isHistory = w.isHistory
    isHabitScope = w.isHabitScope
    scope = w.scope
    group = w.group
    namedView = w.namedView
    graphFocus = w.graphFocus
    selected = w.selected
    selecting = w.selecting
    selection = w.selection
    highlighted = w.highlighted
    editing = w.editingRowID
    selectedHabitID = w.selectedHabitID
    ready = w.ready
    locked = Privacy.shared.locked
    canUseViews = w.canUseViews
    query = w.query
    searchLoading = w.searchLoading
    hasActiveFilter = w.hasActiveFilter
    error = w.error
    filter = w.filter
    attentionDrilldown = w.attentionDrilldown
    viewSearchActive = w.viewSearchActive
    viewSearchQuery = w.viewSearchQuery
    listProperties = w.listProperties
    boardProperties = w.boardProperties
    boardGrouping = w.boardGrouping
    boardLanes = w.boardLanes
    boardHidden = w.boardHidden
    hiddenBoardColumns = w.hiddenBoardColumnIDs
    timelineGroup = w.timelineGroup
    timelineScale = w.timelineScale
    timelineWeekends = w.timelineWeekends
    timelineCompleted = w.timelineCompleted
    showCompletedInList = w.showCompletedInList
    habitsCollapsed = w.habitsCollapsed
    foldedSections = w.foldedSections
  }
}

/// Inputs that can change a collection renderer's output. Geometry origin is
/// handled directly by placement; only a size change invalidates the renderer.
struct RendererState: Equatable {
  let mode: TaskLayout?
  let size: CGSize
  let style: BoardStyle
  let model: RendererModel
}

/// Owns the cached List, Board and Matrix renderers for a collection page.
/// Renderer identity survives destination, detail and layout transitions; only
/// memory pressure discards inactive renderers.
final class TaskCollectionPage: DesktopSurface {
  let w: TaskList
  let rendererHost = PaneSurfaceHost()
  private var board: BoardRoot?
  private var list: TaskListTable?
  private var matrix: PriorityMatrix?
  private(set) var mode: TaskLayout?
  private var revision: UInt64?
  private var preparation: Task<Void, Never>?
  private var rendererState: RendererState?
  private var projection: AnyCancellable?
  private var currentRoute: TaskPageRoute?
  deinit { preparation?.cancel() }

  init(w: TaskList) {
    self.w = w
    super.init()
    clipsToBounds = true
    addSubview(rendererHost)
    projection = w.dropProjection.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self, let route = self.currentRoute else { return }
      self.refresh(route: route, invalidated: [.dragProjection])
    }
  }
  required init?(coder: NSCoder) { nil }

  var currentRenderer: NSView? { renderer(mode) }

  func renderer(_ layout: TaskLayout?) -> NSView? {
    switch layout {
    case .board: board
    case .list: list
    case .matrix: matrix
    default: nil
    }
  }

  /// Native renderer eligible for a resolved route. When a task detail or a
  /// non-collection page is active this is nil, which deactivates the cached
  /// renderer without discarding it.
  func nativeLayout(for route: TaskPageRoute) -> TaskLayout? {
    guard w.ready, !Privacy.shared.locked else { return nil }
    guard case .collection = route else { return nil }
    let layout: TaskLayout = w.isHistory || w.scope == .trash ? .list : w.layout
    guard [.list, .board, .matrix].contains(layout) else { return nil }
    guard !w.isHabitScope, w.scope != .sessionHistory else { return nil }
    if w.scope == .trash && w.group.isEmpty { return nil }
    return layout
  }

  func prepare(route: TaskPageRoute) {
    currentRoute = route
  }

  private func rendererArea(_ next: TaskLayout?, bounds: CGRect) -> CGRect {
    var area = bounds
    if next != .list {
      area = area.insetBy(dx: 20, dy: 0)
      area.size.height = max(0, area.height - 16)
    }
    return area
  }

  private func boardStyle() -> BoardStyle {
    BoardStyle(
      displayScale: window?.backingScaleFactor ?? 2,
      dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
      rtl: userInterfaceLayoutDirection == .rightToLeft,
      accessibilityReduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      inspectorInset: 0, paper: HaruColors.surfaceBase, cardSurface: HaruColors.surfaceCard)
  }

  private func state(for next: TaskLayout?) -> RendererState {
    RendererState(
      mode: next, size: rendererArea(next, bounds: bounds).size, style: boardStyle(),
      model: RendererModel(w))
  }

  func refresh(route: TaskPageRoute, invalidated mask: WorkspaceInvalidation) {
    currentRoute = route
    let next = nativeLayout(for: route)
    let state = state(for: next)
    let force = mask.contains(.dragProjection)
    let modeChanged = next != mode || (next != nil && currentRenderer == nil)
    if !force && !modeChanged, rendererState == state { return }
    if next == nil && mode == nil && !force {
      rendererState = state
      return
    }
    if next != nil && next != mode {
      DisplayTiming.measure(currentRenderer != nil ? "Activate cached renderer" : "Activate cold renderer") {
        refreshRenderer(next: next)
      }
    } else {
      refreshRenderer(next: next)
    }
    rendererState = state
  }

  private func deactivateRenderer(_ view: NSView) {
    (view as? BoardRoot)?.update(open: { _ in }, active: false, style: BoardStyle())
    (view as? TaskListTable)?.deactivate()
    (view as? PriorityMatrix)?.setActive(false)
    if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: view) {
      window?.makeFirstResponder(nil)
    }
    view.isHidden = true
    view.setAccessibilityChildren([])
  }

  private func refreshRenderer(next: TaskLayout?) {
    let open: (Todo) -> Void = { [weak w] row in
      w?.navigate(.openTask(row.id))
    }
    let previous = currentRenderer
    let area = rendererArea(next, bounds: bounds)
    var incoming: NSView?
    if let next {
      if renderer(next) == nil {
        #if HARU_BENCH
          WorkspaceTransitionMetrics.rendererPreparations += 1
        #endif
        switch next {
        case .board: board = BoardRoot(w: w, open: open)
        case .list: list = TaskListTable(w: w)
        case .matrix: matrix = PriorityMatrix(w: w, open: open)
        default: break
        }
      }
      incoming = renderer(next)
      if let view = incoming {
        rendererHost.prepare(view, frame: area)
        (view as? PriorityMatrix)?.setActive(true)
      }
    }
    if previous !== incoming, let previous {
      if rendererHost.activeRenderer === previous { rendererHost.deactivate(previous) }
      deactivateRenderer(previous)
    }
    mode = next
    guard let incoming, let next else { return }
    #if HARU_BENCH
      WorkspaceTransitionMetrics.rendererActivations += 1
    #endif
    rendererHost.activate(incoming)
    prepareIfIdle()
    let style = boardStyle()
    switch next {
    case .board: board?.update(open: open, active: true, style: style)
    case .list: list?.update(style)
    case .matrix: matrix?.update(style)
    default: break
    }
  }

  func prepareIfIdle() {
    #if HARU_BENCH
      if ProcessInfo.processInfo.environment["HARU_DENSE_SWITCH"] != nil { return }
    #endif
    guard revision != w.rowsRevision else { return }
    revision = w.rowsRevision
    preparation?.cancel()
    preparation = Task { @MainActor [weak w] in
      do {
        try await Task.sleep(for: .milliseconds(400))
        while let last = w?.lastListScroll, last.duration(to: .now) < .milliseconds(400) {
          try await Task.sleep(until: last.advanced(by: .milliseconds(400)), clock: .continuous)
        }
        await w?.prepareBoard()
      } catch { return }
    }
  }

  func layoutRenderers() {
    if rendererHost.frame != bounds { rendererHost.frame = bounds }
    guard let view = currentRenderer, let mode else { return }
    let area = rendererArea(mode, bounds: bounds)
    if view.frame != area { view.frame = area }
  }

  func discardInactive() {
    if mode != .board { board?.removeFromSuperview(); board = nil }
    if mode != .list { list?.removeFromSuperview(); list = nil }
    if mode != .matrix { matrix?.removeFromSuperview(); matrix = nil }
  }

  func releaseAll() {
    deactivateRendererIfNeeded()
    board?.removeFromSuperview(); board = nil
    list?.removeFromSuperview(); list = nil
    matrix?.removeFromSuperview(); matrix = nil
    mode = nil
    rendererHost.discardInactive()
    preparation?.cancel()
    preparation = nil
  }

  private func deactivateRendererIfNeeded() {
    if let active = rendererHost.activeRenderer {
      rendererHost.deactivate(active)
      deactivateRenderer(active)
    }
  }

  func focusAnchor(for id: UUID, in target: NSView) -> CGPoint? {
    guard let surface = currentRenderer else { return nil }
    func find(in view: NSView) -> CGPoint? {
      guard !view.isHidden, !view.visibleRect.isEmpty else { return nil }
      if let anchor = view as? TaskFocusAnchor, anchor.focusTaskID == id {
        let rect = target.convert(view.visibleRect, from: view)
        return CGPoint(x: rect.maxX - 18, y: rect.midY)
      }
      for child in view.subviews {
        if let point = find(in: child) { return point }
      }
      return nil
    }
    return find(in: surface)
  }
}

/// Page wrapper around `TaskDetailView`. Only one detail editor is retained
/// per pane; scroll position is carried in lightweight restoration state.
final class TaskDetailPage: DesktopSurface {
  let route: TaskDetailRoute
  let document: TaskDetailView

  init(w: TaskList, row: Todo, route: TaskDetailRoute, restoration: CGFloat?) {
    self.route = route
    document = TaskDetailView(w: w, row: row)
    super.init()
    clipsToBounds = true
    addSubview(document)
    if let restoration, restoration > 0 {
      document.pendingRestorationOffset = restoration
    }
  }
  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    if document.frame != bounds { document.frame = bounds }
  }

  func activate() { document.activate() }
  func deactivate() { document.deactivate() }
  func refresh() { document.refresh() }
  func captureRestoration() -> CGFloat { document.readingOffset }
}

/// Hosts the active page inside a pane. It owns the persistent collection
/// page, the single active task detail page, and a small cache of other native
/// surfaces. Transitions are synchronous and driven solely by `TaskPageRoute`.
final class TaskPageHost: DesktopSurface {
  let w: TaskList
  let collectionPage: TaskCollectionPage
  private(set) var activeRoute: TaskPageRoute?
  private(set) var detail: TaskDetailPage?
  private var visibleSurfaceKey: String?
  private(set) var visibleSurfaceView: NSView?

  private struct SurfaceEntry {
    let view: NSView
    let controller: NSViewController?
  }
  private var cache: [String: SurfaceEntry] = [:]
  private var order: [String] = []
  private var detailScroll: [UUID: CGFloat] = [:]
  private var kind: Kind = .none
  private static let cacheLimit = 8

  private enum Kind: Equatable {
    case none
    case collection
    case detail(UUID)
    case surface(String)
  }

  init(w: TaskList) {
    self.w = w
    collectionPage = TaskCollectionPage(w: w)
    super.init()
    clipsToBounds = true
    addSubview(collectionPage)
    collectionPage.isHidden = true
  }
  required init?(coder: NSCoder) { nil }

  var currentSurface: NSView? {
    if let visibleSurfaceView { return visibleSurfaceView }
    return detail?.document
  }

  var activeDetailView: TaskDetailView? { detail?.document }
  var activeCollectionRenderer: NSView? { collectionPage.currentRenderer }
  var activeCollectionLayout: TaskLayout? { collectionPage.mode }
  var hasActiveCollectionRenderer: Bool { kind == .collection && collectionPage.mode != nil }

  // MARK: - Route resolution

  private func destinationKey(_ destination: TaskCollectionDestination) -> String {
    switch destination {
    case .scope(let scope): "scope." + scope.rawValue
    case .list(let id): "list." + id
    case .named(let key): "named." + key
    }
  }

  private func viewKey(_ view: TaskList.ViewIdentity) -> String {
    switch view {
    case .defaultView: "default"
    case .saved(let id): "saved." + id
    case .temporary(let id): "temp." + id.uuidString
    }
  }

  private func surfaceKey(for route: TaskPageRoute) -> String? {
    switch route {
    case .taskDetail:
      return nil
    case .collection(let collection):
      if collectionPage.nativeLayout(for: route) != nil { return nil }
      switch collection.layout {
      case .list, .board, .matrix:
        return nil
      case .calendar, .timeline, .graph, .overview, .projects:
        return "collection." + destinationKey(collection.destination) + "." + viewKey(collection.view)
          + "." + collection.layout.rawValue
      }
    case .habits: return "habits"
    case .habitHistory: return "habitHistory"
    case .sessionHistory: return "sessionHistory"
    case .trashRoot: return "trash"
    case .projectPortfolio: return "portfolio"
    case .projectOverview(let id): return "overview." + id
    case .habitDetail(let id): return "habit." + id
    case .focusedGraph(let id): return "graph." + id.uuidString
    }
  }

  // MARK: - Transition

  /// Pre-layout: resolve the active page kind, mount incoming pages and detach
  /// outgoing ones so layout measures the incoming content once.
  func prepare(route: TaskPageRoute, invalidated mask: WorkspaceInvalidation) {
    activeRoute = route
    collectionPage.prepare(route: route)
    let nextKind: Kind
    if case .taskDetail(let detailRoute) = route, w.item(detailRoute.taskID) != nil {
      nextKind = .detail(detailRoute.taskID)
    } else if collectionPage.nativeLayout(for: route) != nil {
      nextKind = .collection
    } else if let key = surfaceKey(for: route) {
      nextKind = .surface(key)
    } else {
      nextKind = .none
    }
    if nextKind != kind {
      leaveCurrentKind()
      enter(nextKind, route: route)
      kind = nextKind
    }
    collectionPage.isHidden = kind != .collection
    if case .detail = kind, case .taskDetail = route {
      detail?.refresh()
    }
  }

  private func leaveCurrentKind() {
    switch kind {
    case .detail:
      if let detail {
        detail.deactivate()
        detailScroll[detail.route.taskID] = detail.captureRestoration()
        detail.removeFromSuperview()
        self.detail = nil
      }
    case .surface:
      if let key = visibleSurfaceKey, let entry = cache[key] {
        (entry.view as? RetainedSurface)?.deactivate()
        if entry.view is RetainedSurface {
          // Retained surfaces keep their window attachment (calendar/event
          // authorization, viewport binders) while hidden so switching pages
          // never tears down and rebuilds native infrastructure.
          entry.view.isHidden = true
          entry.view.setAccessibilityHidden(true)
        } else {
          entry.view.removeFromSuperview()
        }
      }
      visibleSurfaceKey = nil
      visibleSurfaceView = nil
    case .collection, .none:
      break
    }
  }

  private func enter(_ nextKind: Kind, route: TaskPageRoute) {
    switch nextKind {
    case .detail(let taskID):
      guard case .taskDetail(let detailRoute) = route, let row = w.item(taskID) else { return }
      let page = TaskDetailPage(
        w: w, row: row, route: detailRoute, restoration: detailScroll[taskID])
      detail = page
      addSubview(page)
      page.activate()
      page.needsLayout = true
    case .surface(let key):
      let entry = surface(for: key, route: route)
      visibleSurfaceKey = key
      visibleSurfaceView = entry.view
      (entry.view as? RetainedSurface)?.activate()
      entry.view.isHidden = false
      entry.view.setAccessibilityHidden(false)
      if entry.view.frame != bounds { entry.view.frame = bounds }
      if entry.view.superview !== self {
        addSubview(entry.view)
      } else {
        addSubview(entry.view, positioned: .above, relativeTo: nil)
      }
    case .collection, .none:
      break
    }
  }

  /// Post-layout: swap native renderers at the settled pane size and refresh
  /// page content for the applied invalidation.
  func commit(route: TaskPageRoute, invalidated mask: WorkspaceInvalidation) {
    collectionPage.refresh(route: route, invalidated: mask)
    if case .detail = kind, case .taskDetail = route {
      detail?.refresh()
    }
    layoutPages()
  }

  /// Light, route-preserving invalidation (before layout). Renderer and detail
  /// updates happen in `commit` once geometry has settled.
  func apply(_ mask: WorkspaceInvalidation) {
    if mask.contains(.dragProjection), let route = activeRoute {
      collectionPage.refresh(route: route, invalidated: mask)
    }
  }

  func layoutPages() {
    if collectionPage.frame != bounds { collectionPage.frame = bounds }
    collectionPage.layoutRenderers()
    if let detail, detail.frame != bounds { detail.frame = bounds }
    if let surface = visibleSurfaceView, surface.frame != bounds { surface.frame = bounds }
  }

  // MARK: - Surface cache

  private func surface(for key: String, route: TaskPageRoute) -> SurfaceEntry {
    if let cached = cache[key] {
      order.removeAll { $0 == key }
      order.append(key)
      return cached
    }
    let entry = makeSurface(route: route)
    cache[key] = entry
    order.append(key)
    while order.count > Self.cacheLimit {
      let evicted = order.removeFirst()
      if evicted == visibleSurfaceKey { return entry }
      if let old = cache.removeValue(forKey: evicted) {
        (old.view as? RetainedSurface)?.deactivate()
        old.view.removeFromSuperview()
      }
    }
    return entry
  }

  private func makeSurface(route: TaskPageRoute) -> SurfaceEntry {
    let empty = SurfaceEntry(view: NSView(), controller: nil)
    switch route {
    case .habitDetail(let id):
      guard let record = w.catalog.records.first(where: {
        $0.id == id && $0.kind == .habit && $0.trashed != true
      }) else { return empty }
      return SurfaceEntry(view: HabitDetail(w: w, record: record), controller: nil)
    case .focusedGraph(let id):
      return SurfaceEntry(view: GraphSheet(w: w, focus: id, projection: .all), controller: nil)
    case .trashRoot:
      return SurfaceEntry(view: HaruTrashView(w: w), controller: nil)
    case .habits:
      let width = bounds.width
      return SurfaceEntry(
        view: HabitTracker(w: w, count: width < 440 ? 1 : width < 680 ? 3 : 7), controller: nil)
    case .habitHistory:
      return SurfaceEntry(view: HabitHistory(w: w), controller: nil)
    case .sessionHistory:
      return SurfaceEntry(view: SessionHistory(w: w), controller: nil)
    case .projectPortfolio:
      return SurfaceEntry(view: ProjectPortfolio(w: w), controller: nil)
    case .projectOverview:
      guard let project = w.currentProject else { return empty }
      return SurfaceEntry(view: ProjectOverviewCanvas(w: w, project: project), controller: nil)
    case .collection(let collection):
      switch collection.layout {
      case .calendar:
        return SurfaceEntry(view: CalendarPanel(w: w, calendar: w.workspaceCalendar), controller: nil)
      case .timeline, .graph:
        guard let mode = collection.layout.reviewMode else { return empty }
        let review = TaskReview(w: w, mode: mode) { [weak w] in w?.navigate(.openTask($0.id)) }
        return SurfaceEntry(view: review.view, controller: review)
      default:
        return empty
      }
    case .taskDetail:
      return empty
    }
  }

  /// Releases inactive cached surfaces (memory pressure).
  func discardInactive() {
    for key in order where key != visibleSurfaceKey {
      if let entry = cache.removeValue(forKey: key) {
        (entry.view as? RetainedSurface)?.deactivate()
        entry.view.removeFromSuperview()
      }
    }
    order.removeAll { $0 != visibleSurfaceKey }
    collectionPage.discardInactive()
  }

  /// Tears down every cached page (pane removed from the window).
  func releaseAll() {
    if let detail {
      detail.deactivate()
      detail.removeFromSuperview()
      self.detail = nil
    }
    for entry in cache.values {
      (entry.view as? RetainedSurface)?.deactivate()
      entry.view.removeFromSuperview()
    }
    cache.removeAll()
    order.removeAll()
    visibleSurfaceKey = nil
    visibleSurfaceView = nil
    detailScroll.removeAll()
    kind = .none
    activeRoute = nil
    collectionPage.releaseAll()
  }
}
