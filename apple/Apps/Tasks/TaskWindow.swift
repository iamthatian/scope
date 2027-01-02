#if os(macOS)
import AppKit
import Combine
import Observation


@MainActor protocol TaskFocusAnchor: InteractionIdentity {
  var focusTaskID: UUID? { get }
}

extension TaskFocusAnchor { var interactionID: AnyHashable? { focusTaskID } }

extension TaskList {
  var usesCollectionToolbar: Bool {
    graphFocus == nil && !isHabitScope && scope != .sessionHistory && scope != .trash
      && paneLayout != .overview && paneLayout != .projects
  }
}

/// The workspace owns chrome and coordinates native renderers.
final class TaskWindowContent: NSView {
  let workspace: TaskList
  private let chrome: NSView
  // Keep the semantic color stable across updates. Recreating the dynamic
  // NSColor makes an unchanged style compare unequal and repaints every card.
  private let paper = HaruColors.surfaceBase
  private let cardSurface = HaruColors.surfaceCard
  private var panes: [ObjectIdentifier: Pane] = [:]
  private var composerHosts: [ObjectIdentifier: TaskComposerHost] = [:]
  private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
  private var privacy: AnyCancellable?
  override var isFlipped: Bool { true }

  /// Renderer-facing projection of model state. Chrome-only fields are left
  /// out so opening a palette or focus control never refreshes task rows.
  private struct RendererModel: Equatable {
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

    init(_ state: ModelState) {
      library = state.library
      catalog = state.catalog
      rows = state.rows
      viewport = state.viewport
      visit = state.visit
      viewKey = state.viewKey
      paneLayout = state.paneLayout
      layout = state.layout
      isHistory = state.isHistory
      isHabitScope = state.isHabitScope
      scope = state.scope
      group = state.group
      namedView = state.namedView
      graphFocus = state.graphFocus
      selected = state.selected
      selecting = state.selecting
      selection = state.selection
      highlighted = state.highlighted
      editing = state.editing
      selectedHabitID = state.selectedHabitID
      ready = state.ready
      locked = state.locked
      canUseViews = state.canUseViews
      query = state.query
      searchLoading = state.searchLoading
      hasActiveFilter = state.hasActiveFilter
      error = state.error
      filter = state.filter
      attentionDrilldown = state.attentionDrilldown
      viewSearchActive = state.viewSearchActive
      viewSearchQuery = state.viewSearchQuery
      listProperties = state.listProperties
      boardProperties = state.boardProperties
      boardGrouping = state.boardGrouping
      boardLanes = state.boardLanes
      boardHidden = state.boardHidden
      hiddenBoardColumns = state.hiddenBoardColumns
      timelineGroup = state.timelineGroup
      timelineScale = state.timelineScale
      timelineWeekends = state.timelineWeekends
      timelineCompleted = state.timelineCompleted
      showCompletedInList = state.showCompletedInList
      habitsCollapsed = state.habitsCollapsed
    }
  }

  /// Inputs that can change a pane's native renderer output. Geometry origin is
  /// handled directly by placement; only a size change invalidates the renderer.
  private struct RendererState: Equatable {
    let mode: TaskLayout?
    let size: CGSize
    let style: BoardStyle
    let model: RendererModel
  }

  /// Published and observable model state used to compute a typed delta instead
  /// of reconciling the whole workspace on every objectWillChange notification.
  private struct ModelState: Equatable {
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
    let usesCollectionToolbar: Bool
    let query: String
    let searchLoading: Bool
    let hasActiveFilter: Bool
    let error: String?
    let filter: SearchFilter
    let attentionDrilldown: TaskList.AttentionDrilldown?
    let viewSearchActive: Bool
    let viewSearchQuery: String
    let viewSearchFocusNonce: Int
    let paletteMode: PaletteMode?
    let accessoryVisible: Bool
    let secondPanePresent: Bool
    let secondaryActive: Bool
    let hasActiveFocus: Bool
    let focusRequest: TaskList.FocusPresentationRequest?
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
  }

  @MainActor private final class Pane {
    weak var model: TaskList?
    var bounds = CGRect.zero
    var rect = CGRect.zero
    var owner: UUID?
    var board: BoardRoot?
    var list: TaskListTable?
    var matrix: PriorityMatrix?
    var toolbar: TaskToolbar?
    var mode: TaskLayout?
    var preparation: Task<Void, Never>?
    var revision: UInt64?
    var changes: AnyCancellable?
    var projection: AnyCancellable?
    var modelState: ModelState?
    var rendererState: RendererState?
    var pendingInvalidation: WorkspaceInvalidation = []
    var pendingModelCheck = false
    var applyScheduled = false
    var observingDisplay = false
    var observingSelection = false
    var observingDisclosure = false
    deinit { preparation?.cancel() }

    func prepareIfIdle(_ w: TaskList) {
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
    var current: NSView? { renderer(mode) }
    func renderer(_ layout: TaskLayout?) -> NSView? {
      switch layout {
      case .board: board
      case .list: list
      case .matrix: matrix
      default: nil
      }
    }
    func discardInactive() {
      if mode != .board { board?.removeFromSuperview(); board = nil }
      if mode != .list { list?.removeFromSuperview(); list = nil }
      if mode != .matrix { matrix?.removeFromSuperview(); matrix = nil }
    }
  }

  init(_ model: TaskList, chrome: NSView) {
    workspace = model
    self.chrome = chrome
    super.init(frame: .zero)
    wantsLayer = true
    clipsToBounds = true
    addSubview(chrome)
    chrome.autoresizingMask = [.width, .height]
    model.desktop = self
    pressure.setEventHandler { [weak self] in
      guard let self else { return }
      for pane in self.panes.values {
        pane.discardInactive()
        pane.model?.releaseLayoutCaches()
      }
    }
    pressure.resume()
    privacy = Privacy.shared.$locked.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self else { return }
      for pane in Array(self.panes.values) {
        if let w = pane.model { self.schedule(w, [.appearance], checkModel: true) }
      }
    }
  }
  required init?(coder: NSCoder) { fatalError("Programmatic Tasks window") }

  private static func isNative(_ w: TaskList, show: Bool) -> TaskLayout? {
    let layout: TaskLayout = w.isHistory || w.scope == .trash ? .list : w.layout
    let native = show && !w.isHabitScope && w.scope != .sessionHistory
      && (w.scope != .trash || !w.group.isEmpty) && [.list, .board, .matrix].contains(layout)
    return native ? layout : nil
  }

  private func shouldShow(_ w: TaskList, pane: Pane) -> Bool {
    w.ready && w.graphFocus == nil && (w.selected == nil || w.selecting)
      && w.selectedHabit == nil && !pane.bounds.isEmpty && !Privacy.shared.locked
  }

  private func geometry(for w: TaskList, bounds: CGRect) -> (header: CGRect, body: CGRect) {
    let header = bounds.divided(atDistance: TaskHeaderMetrics.navigation, from: .minYEdge)
    let body = header.remainder.divided(
      atDistance: w.canUseViews ? TaskHeaderMetrics.strip : 0, from: .minYEdge).remainder
    return (header.slice, body)
  }

  private func rendererArea(_ next: TaskLayout?, pane: Pane) -> CGRect {
    var area = pane.rect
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
      inspectorInset: 0, paper: paper, cardSurface: cardSurface)
  }

  private func captureModelState(_ w: TaskList) -> ModelState {
    ModelState(
      library: w.libraryRevision,
      catalog: w.catalogRevision,
      rows: w.rowsRevision,
      viewport: w.viewportRevision,
      visit: w.visitNumber,
      viewKey: w.viewKey,
      paneLayout: w.paneLayout,
      layout: w.layout,
      isHistory: w.isHistory,
      isHabitScope: w.isHabitScope,
      scope: w.scope,
      group: w.group,
      namedView: w.namedView,
      graphFocus: w.graphFocus,
      selected: w.selected,
      selecting: w.selecting,
      selection: w.selection,
      highlighted: w.highlighted,
      editing: w.editingRowID,
      selectedHabitID: w.selectedHabitID,
      ready: w.ready,
      locked: Privacy.shared.locked,
      canUseViews: w.canUseViews,
      usesCollectionToolbar: w.usesCollectionToolbar,
      query: w.query,
      searchLoading: w.searchLoading,
      hasActiveFilter: w.hasActiveFilter,
      error: w.error,
      filter: w.filter,
      attentionDrilldown: w.attentionDrilldown,
      viewSearchActive: w.viewSearchActive,
      viewSearchQuery: w.viewSearchQuery,
      viewSearchFocusNonce: w.viewSearchFocusNonce,
      paletteMode: w.paletteMode,
      accessoryVisible: w.accessoryVisible,
      secondPanePresent: w.secondPane != nil,
      secondaryActive: w.secondaryActive,
      hasActiveFocus: w.hasActiveFocus,
      focusRequest: w.focusRequest,
      listProperties: w.listProperties,
      boardProperties: w.boardProperties,
      boardGrouping: w.boardGrouping,
      boardLanes: w.boardLanes,
      boardHidden: w.boardHidden,
      hiddenBoardColumns: w.hiddenBoardColumnIDs,
      timelineGroup: w.timelineGroup,
      timelineScale: w.timelineScale,
      timelineWeekends: w.timelineWeekends,
      timelineCompleted: w.timelineCompleted,
      showCompletedInList: w.showCompletedInList,
      habitsCollapsed: w.habitsCollapsed
    )
  }

  private func invalidation(from old: ModelState, to new: ModelState) -> WorkspaceInvalidation {
    var mask: WorkspaceInvalidation = []
    if old.rows != new.rows || old.library != new.library || old.catalog != new.catalog
      || old.viewport != new.viewport || old.visit != new.visit || old.query != new.query
      || old.searchLoading != new.searchLoading || old.hasActiveFilter != new.hasActiveFilter
      || old.error != new.error || old.filter != new.filter || old.attentionDrilldown != new.attentionDrilldown
      || old.listProperties != new.listProperties || old.boardProperties != new.boardProperties
      || old.boardGrouping != new.boardGrouping || old.boardLanes != new.boardLanes
      || old.boardHidden != new.boardHidden || old.hiddenBoardColumns != new.hiddenBoardColumns
      || old.timelineGroup != new.timelineGroup || old.timelineScale != new.timelineScale
      || old.timelineWeekends != new.timelineWeekends || old.timelineCompleted != new.timelineCompleted
      || old.showCompletedInList != new.showCompletedInList || old.habitsCollapsed != new.habitsCollapsed
    {
      mask.insert(.taskRows)
    }
    if old.viewKey != new.viewKey || old.paneLayout != new.paneLayout || old.layout != new.layout
      || old.scope != new.scope || old.group != new.group || old.namedView != new.namedView
      || old.isHistory != new.isHistory || old.isHabitScope != new.isHabitScope
      || old.graphFocus != new.graphFocus || old.selectedHabitID != new.selectedHabitID
      || old.canUseViews != new.canUseViews || old.usesCollectionToolbar != new.usesCollectionToolbar
      || old.secondPanePresent != new.secondPanePresent || old.secondaryActive != new.secondaryActive
    {
      mask.insert(.navigation)
    }
    if old.selected != new.selected || old.selecting != new.selecting || old.selection != new.selection
      || old.highlighted != new.highlighted || old.editing != new.editing
      || old.selectedHabitID != new.selectedHabitID || old.graphFocus != new.graphFocus
    {
      mask.insert(.selection)
    }
    if old.viewSearchActive != new.viewSearchActive || old.viewSearchQuery != new.viewSearchQuery
      || old.viewSearchFocusNonce != new.viewSearchFocusNonce || old.paletteMode != new.paletteMode
      || old.accessoryVisible != new.accessoryVisible || old.secondPanePresent != new.secondPanePresent
      || old.secondaryActive != new.secondaryActive || old.hasActiveFocus != new.hasActiveFocus
      || old.focusRequest != new.focusRequest || old.ready != new.ready || old.locked != new.locked
    {
      mask.insert(.presentation)
    }
    if old.locked != new.locked || old.ready != new.ready { mask.insert(.appearance) }
    return mask
  }

  private func rendererState(_ w: TaskList, pane: Pane, next: TaskLayout?) -> RendererState {
    RendererState(
      mode: next, size: rendererArea(next, pane: pane).size, style: boardStyle(),
      model: RendererModel(captureModelState(w)))
  }

  private func installObservations(_ pane: Pane, _ w: TaskList) {
    if !pane.observingDisplay {
      pane.observingDisplay = true
      withObservationTracking {
        _ = w.layout
        _ = w.paneLayout
        _ = w.viewKey
      } onChange: { [weak self, weak pane, weak w] in
        MainActor.assumeIsolated {
          guard let self, let pane, let w, self.panes[ObjectIdentifier(w)] === pane else { return }
          pane.observingDisplay = false
          self.schedule(w, checkModel: true)
        }
      }
    }
    if !pane.observingSelection {
      pane.observingSelection = true
      withObservationTracking {
        _ = w.selection
        _ = w.selecting
        _ = w.secondPane?.selection
        _ = w.secondPane?.selecting
      } onChange: { [weak self, weak pane, weak w] in
        MainActor.assumeIsolated {
          guard let self, let pane, let w, self.panes[ObjectIdentifier(w)] === pane else { return }
          pane.observingSelection = false
          self.schedule(w, [.selection], checkModel: true)
        }
      }
    }
    if !pane.observingDisclosure {
      pane.observingDisclosure = true
      withObservationTracking {
        _ = w.foldedSections
      } onChange: { [weak self, weak pane, weak w] in
        MainActor.assumeIsolated {
          guard let self, let pane, let w, self.panes[ObjectIdentifier(w)] === pane else { return }
          pane.observingDisclosure = false
          self.schedule(w, [.taskRows], checkModel: true)
        }
      }
    }
  }

  private func schedule(_ w: TaskList, _ invalidation: WorkspaceInvalidation = [], checkModel: Bool = false) {
    guard let pane = panes[ObjectIdentifier(w)] else { return }
    if !invalidation.isEmpty { pane.pendingInvalidation.formUnion(invalidation) }
    if checkModel { pane.pendingModelCheck = true }
    guard !pane.applyScheduled else { return }
    pane.applyScheduled = true
    DispatchQueue.main.async { [weak self, weak w] in
      guard let self, let w, let pane = self.panes[ObjectIdentifier(w)] else { return }
      pane.applyScheduled = false
      var mask = pane.pendingInvalidation
      pane.pendingInvalidation = []
      let check = pane.pendingModelCheck
      pane.pendingModelCheck = false
      if check {
        let next = self.captureModelState(w)
        if let old = pane.modelState { mask.formUnion(self.invalidation(from: old, to: next)) }
        else { mask.formUnion(.all) }
        pane.modelState = next
      }
      if !mask.isEmpty { self.invalidate(w, mask) }
      self.installObservations(pane, w)
    }
  }

  func place(_ w: TaskList, in rect: CGRect, owner: UUID) {
    let key = ObjectIdentifier(w)
    let pane = panes[key] ?? Pane()
    let isNew = pane.model == nil
    if isNew {
      pane.model = w
      panes[key] = pane
      pane.modelState = captureModelState(w)
      if let window { installComposerHost(for: w, in: window) }
      pane.changes = w.objectWillChange.sink { [weak self, weak w] _ in
        guard let self, let w else { return }
        self.schedule(w, checkModel: true)
      }
      pane.projection = w.dropProjection.objectWillChange.sink { [weak self, weak w] _ in
        guard let self, let w else { return }
        self.schedule(w, [.dragProjection])
      }
      installObservations(pane, w)
    }
    let previous = pane.rect
    let surface = pane.current
    pane.owner = owner
    pane.bounds = rect
    let metrics = geometry(for: w, bounds: rect)
    pane.rect = metrics.body
    if let toolbar = pane.toolbar, toolbar.frame != metrics.header {
      toolbar.frame = metrics.header
      toolbar.update()
    }
    if let surface, let mode = pane.mode {
      let area = rendererArea(mode, pane: pane)
      if surface.frame != area { surface.frame = area }
    }
    if isNew {
      invalidate(w, .all)
    } else if previous != pane.rect {
      invalidate(w, [.geometry])
    }
    // The native task surface lives underneath the split view.
    // Match its slide without rerunning list layout for intermediate widths.
    if w === workspace, let surface, surface === pane.current,
      abs(previous.minX - pane.rect.minX) > 1, !inLiveResize,
      NSApp.currentEvent?.type != .leftMouseDragged,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      surface.layer?.slideFromPreviousOrigin(previous.minX - pane.rect.minX)
    }
  }

  func remove(_ w: TaskList, owner: UUID) {
    let key = ObjectIdentifier(w)
    guard let pane = panes[key], pane.owner == owner else { return }
    pane.toolbar?.dismissConfiguration(.paneClosed)
    pane.mode = nil
    pane.discardInactive()
    pane.toolbar?.removeFromSuperview()
    pane.model = nil
    panes[key] = nil
    if w !== workspace && w !== workspace.secondPane {
      composerHosts.removeValue(forKey: key)?.dismantle()
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window {
      installComposerHost(for: workspace, in: window)
      if let second = workspace.secondPane { installComposerHost(for: second, in: window) }
      for pane in panes.values {
        if let model = pane.model { installComposerHost(for: model, in: window) }
      }
    } else {
      for host in composerHosts.values { host.dismantle() }
      composerHosts.removeAll()
    }
  }

  private func installComposerHost(for w: TaskList, in window: NSWindow) {
    let key = ObjectIdentifier(w)
    let host = composerHosts[key] ?? {
      let created = TaskComposerHost(w: w)
      composerHosts[key] = created
      return created
    }()
    host.install(in: window)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
    invalidateAppearance()
  }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    invalidateAppearance()
  }
  private func invalidateAppearance() {
    for pane in Array(panes.values) {
      if let w = pane.model { schedule(w, [.appearance], checkModel: true) }
    }
  }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = paper.cgColor
    }
  }

  override func layout() {
    super.layout()
    if chrome.frame != bounds { chrome.frame = bounds }
    for pane in Array(panes.values) {
      if let w = pane.model { invalidate(w, [.geometry]) }
    }
  }

  /// Synchronously reconciles a pane's native chrome and renderer so
  /// transitions between `TaskToolbar` / native collections and
  /// `TaskPaneHeader` / detail or non-native surfaces commit in the same frame.
  func syncNow(_ w: TaskList, _ invalidation: WorkspaceInvalidation = []) {
    guard let pane = panes[ObjectIdentifier(w)] else { return }
    var mask = pane.pendingInvalidation.union(invalidation)
    pane.pendingInvalidation = []
    pane.pendingModelCheck = false
    let next = captureModelState(w)
    if let old = pane.modelState {
      mask.formUnion(self.invalidation(from: old, to: next))
    } else {
      mask.formUnion(.all)
    }
    pane.modelState = next
    if !mask.isEmpty { invalidate(w, mask) }
    installObservations(pane, w)
  }

  /// Direct model entry point (layout and presentation preferences). Scope the
  /// resulting work to the pane instead of reconciling the workspace.
  func refresh(_ w: TaskList) {
    guard let pane = panes[ObjectIdentifier(w)] else { return }
    let next = captureModelState(w)
    var mask: WorkspaceInvalidation = [.navigation, .taskRows, .presentation]
    if let old = pane.modelState {
      let delta = invalidation(from: old, to: next)
      if !delta.isEmpty { mask.formUnion(delta) }
    }
    pane.modelState = next
    invalidate(w, mask)
  }

  /// Scoped invalidation entry point shared with the workspace coordinator.
  func invalidate(_ w: TaskList, _ invalidation: WorkspaceInvalidation) {
    guard let pane = panes[ObjectIdentifier(w)] else { return }
    var mask = invalidation
    let metrics = geometry(for: w, bounds: pane.bounds)
    if pane.rect != metrics.body {
      pane.rect = metrics.body
      mask.insert(.geometry)
    }
    let show = shouldShow(w, pane: pane)
    let chromeChanged = mask.intersects([.navigation, .taskRows, .presentation, .appearance])
    if chromeChanged {
      refreshChrome(pane, w, header: metrics.header, visible: show && w.usesCollectionToolbar)
    } else if let toolbar = pane.toolbar, toolbar.frame != metrics.header {
      toolbar.frame = metrics.header
      toolbar.update()
    }
    if mask.intersects([.navigation, .taskRows, .selection, .dragProjection, .appearance, .geometry]) {
      refreshRendererIfNeeded(pane, w, mask: mask, show: show)
    }
  }

  private func refreshChrome(_ pane: Pane, _ w: TaskList, header: CGRect, visible: Bool) {
    if visible {
      let toolbar = pane.toolbar ?? TaskToolbar(w: w, owner: workspace)
      if pane.toolbar == nil {
        pane.toolbar = toolbar
        addSubview(toolbar, positioned: .below, relativeTo: chrome)
      }
      toolbar.isHidden = false
      if toolbar.frame != header { toolbar.frame = header }
      toolbar.update()
    } else if pane.toolbar != nil {
      if pane.toolbar?.isHidden == false {
        pane.toolbar?.dismissConfiguration(Privacy.shared.locked ? .privacyLocked : .destinationChanged)
        pane.toolbar?.isHidden = true
      }
    }
  }

  private func refreshRendererIfNeeded(
    _ pane: Pane, _ w: TaskList, mask: WorkspaceInvalidation, show: Bool
  ) {
    let next = Self.isNative(w, show: show)
    let state = rendererState(w, pane: pane, next: next)
    let force = mask.contains(.dragProjection)
    let modeChanged = next != pane.mode || (next != nil && pane.current == nil)
    if !force && !modeChanged, pane.rendererState == state { return }
    if next == nil && pane.mode == nil && !force {
      pane.rendererState = state
      return
    }
    if next != nil && next != pane.mode {
      DisplayTiming.measure(pane.renderer(next) != nil ? "Activate cached renderer" : "Activate cold renderer") {
        refreshRenderer(pane, w, next: next)
      }
    } else {
      refreshRenderer(pane, w, next: next)
    }
    pane.rendererState = state
  }

  private func refreshRenderer(_ pane: Pane, _ w: TaskList, next: TaskLayout?) {
    let open: (Todo) -> Void = { [weak w] row in
      w?.highlighted = nil
      w?.selected = row.id
    }
    if next != pane.mode {
      if let old = pane.current {
        (old as? BoardRoot)?.update(open: open, active: false, style: BoardStyle())
        (old as? TaskListTable)?.deactivate()
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: old) {
          window?.makeFirstResponder(nil)
        }
        old.isHidden = true
        old.setFrameOrigin(CGPoint(x: -old.frame.width, y: 0))
        old.setAccessibilityChildren([])
      }
      pane.mode = next
      pane.current?.isHidden = false
      pane.current?.setAccessibilityChildren(nil)
    }
    guard let next else { return }
    pane.prepareIfIdle(w)
    let style = boardStyle()
    let area = rendererArea(next, pane: pane)
    if pane.current == nil {
      switch next {
      case .board: pane.board = BoardRoot(w: w, open: open)
      case .list: pane.list = TaskListTable(w: w)
      case .matrix: pane.matrix = PriorityMatrix(w: w, open: open)
      default: return
      }
      guard let view = pane.current else { return }
      addSubview(view, positioned: .below, relativeTo: chrome)
    }
    if pane.current?.frame != area { pane.current?.frame = area }
    switch next {
    case .board: pane.board?.update(open: open, active: true, style: style)
    case .list: pane.list?.update(style)
    case .matrix: pane.matrix?.update(style)
    default: break
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    if let policy = window?.interaction, policy.blocked {
      if let root = policy.modalRoot, root.superview === self { return root.hitTest(local) ?? root }
      return self
    }
    guard !Privacy.shared.locked else { return super.hitTest(point) }
    for pane in panes.values {
      guard let w = pane.model else { continue }
      if let toolbar = pane.toolbar, !toolbar.isHidden, toolbar.frame.contains(local),
        let hit = toolbar.hitTest(local) { return hit }
      guard let surface = pane.current, surface.frame.contains(local) else { continue }
      if w.selecting && local.y >= pane.rect.maxY - 68 { return super.hitTest(point) }
      if let hit = surface.hitTest(local) { return hit }
    }
    return super.hitTest(point)
  }

  // Non-collection surfaces (including task documents) have no native table
  // in the pane dictionary. Track their actual hosting rectangles too.
  weak var primaryDetail: TaskDetailView?
  weak var secondaryDetail: TaskDetailView?
  weak var leftHost: NSView?
  weak var rightHost: NSView?
  func activatePane(at point: CGPoint) {
    guard let other = workspace.secondPane, window?.interaction.permits(.activate, self) == true else { return }
    for host in [leftHost, rightHost].compactMap({ $0 }) where host.window === window {
      if host.bounds.contains(host.convert(point, from: nil)) {
        let secondary = host === rightHost
        if workspace.secondaryActive != secondary { workspace.secondaryActive = secondary }
        return
      }
    }
    let local = convert(point, from: nil)
    for pane in panes.values {
      guard let toolbar = pane.toolbar, !toolbar.isHidden else { continue }
      var header = toolbar.frame
      if pane.model?.canUseViews == true { header.size.height += TaskHeaderMetrics.strip }
      guard header.contains(local) else { continue }
      workspace.secondaryActive = pane.model === other
      return
    }
    for pane in panes.values where pane.current?.frame.contains(local) == true {
      let secondary = pane.model === other
      if workspace.secondaryActive != secondary { workspace.secondaryActive = secondary }
      return
    }
  }

  // Resolve once when opening the command. Offscreen and Non-collection tasks use the pane fallback.
  func focusAnchor(for id: UUID, in w: TaskList) -> CGPoint? {
    guard let pane = panes[ObjectIdentifier(w)], let surface = pane.current else { return nil }
    func find(in view: NSView) -> CGPoint? {
      guard !view.isHidden, !view.visibleRect.isEmpty else { return nil }
      if let anchor = view as? TaskFocusAnchor, anchor.focusTaskID == id {
        let rect = convert(view.visibleRect, from: view)
        return CGPoint(x: rect.maxX - pane.rect.minX - 18, y: rect.midY - pane.rect.minY)
      }
      for child in view.subviews {
        if let point = find(in: child) { return point }
      }
      return nil
    }
    return find(in: surface)
  }

  func handleKey(_ event: NSEvent) -> Bool {
    guard let window, window.interaction.allowsCommand(event), !Privacy.shared.locked else { return false }
    let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
    let w = workspace.activePane
    if !event.isARepeat && modifiers == [.command, .control] {
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "c": w.openCalendar(); return true
      case "f": w.requestFocus(); return true
      case "i": w.accessoryVisible.toggle(); return true
      default: break
      }
    }
    if let detail = (w === workspace ? primaryDetail : secondaryDetail), detail.window === window { return detail.handle(event) }
    guard let pane = panes[ObjectIdentifier(w)], pane.toolbar?.isHidden == false || pane.mode != nil, w.ownsKeyboard,
      w.panel == nil, w.editingRowID == nil, !w.searchActive else { return false }
    if [36, 48, 49].contains(event.keyCode),
      window.firstResponder is AppKitTaskCell || window.firstResponder is NSButton { return false }
    if pane.toolbar?.isHidden == false, pane.toolbar?.handleKey(event) == true { return true }
    return pane.mode == .list && w.handleKey(event)
  }


}

class TaskWindow: HaruPointerWindow {
  override func handleWorkspaceEvent(_ event: NSEvent) -> Bool {
    guard !interaction.blocked, !interaction.nativeTracking else { return false }
    if event.type == .leftMouseDown || event.type == .rightMouseDown {
      (contentView as? TaskWindowContent)?.activatePane(at: event.locationInWindow)
    }
    return event.type == .keyDown && (contentView as? TaskWindowContent)?.handleKey(event) == true
  }
}

final class TaskWindowController: NSWindowController {
  init(content: TaskWindowContent, width: CGFloat) {
    let window = TaskWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 730),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    super.init(window: window)
    window.title = "Haru Tasks"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.titlebarSeparatorStyle = .none
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: 710, height: 530)
    window.contentView = content
    window.center()
    window.setFrameAutosaveName("Haru Tasks")
  }
  required init?(coder: NSCoder) { fatalError("Programmatic Tasks window") }
}
#endif
