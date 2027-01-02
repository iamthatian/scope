import Observation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
import Combine
#endif

struct TaskNavigationAppearance {
  let symbol: String
  let color: NSColor

  static let calendar = TaskNavigationAppearance(symbol: "calendar", color: HaruColors.navCalendar)
  static let projects = TaskNavigationAppearance(symbol: "folder.fill", color: HaruColors.navProjects)
  static let history = TaskNavigationAppearance(symbol: "book.closed.fill", color: HaruColors.navHistory)
  static let trash = TaskNavigationAppearance(symbol: "trash.fill", color: HaruColors.navTrash)
}

extension Scope {
  var navigationAppearance: TaskNavigationAppearance {
    switch self {
    case .inbox: .init(symbol: "tray.fill", color: HaruColors.navInbox)
    case .today: .init(symbol: "sun.max.fill", color: HaruColors.navToday)
    case .upcoming: .init(symbol: "clock.fill", color: HaruColors.navUpcoming)
    case .all: .init(symbol: "square.stack.fill", color: HaruColors.navAllTasks)
    case .habits, .habitHistory: .init(symbol: "repeat.circle.fill", color: HaruColors.navHabits)
    case .sessionHistory: .init(symbol: "timer", color: HaruColors.navHistory)
    case .done: .init(symbol: "checkmark.circle.fill", color: HaruColors.statusDone)
    case .canceled: .init(symbol: "xmark.circle.fill", color: HaruColors.statusNeutral)
    case .trash: .trash
    }
  }

  var icon: String { navigationAppearance.symbol }
  var color: NSColor { navigationAppearance.color }
}
final class Product: DesktopSurface {
  static let kind = Kind.tasks
  static let width: CGFloat = 1020
  let w: TaskList
  private var owner: TaskList { w }
  private let sidebar = DesktopSurface(HaruColors.surfaceSidebar)
  private let splitSidebar = DesktopSurface(HaruColors.surfaceSidebar)
  private lazy var sidebarHost = TaskSidebarHost(sidebar)
  private let outline = SidebarOutline(items: [], spacing: 2, inset: 12)
  private let rule = DesktopSurface(HaruColors.divider)
  private let workspace = TaskWorkspace()
  private let defaults = UserDefaults.standard
  private var subscriptions = Set<AnyCancellable>()
  private var otherChanges = Set<AnyCancellable>()
  private var navigationWidth: CGFloat { min(290, max(210, defaults.object(forKey: "TaskSidebarWidth") as? Double ?? HaruMetrics.navigationWidth)) }
  private var visible: Bool {
    get { defaults.object(forKey: "TaskSidebarVisible") as? Bool ?? true }
    set { defaults.set(newValue, forKey: "TaskSidebarVisible"); needsLayout = true }
  }
  private var crowded: Bool {
    (w.accessoryVisible && bounds.width < navigationWidth + 660) || (w.secondPane != nil && bounds.width < navigationWidth + 720)
  }
  private lazy var split = DesktopSplitController(sidebar: splitSidebar, content: workspace,
    width: navigationWidth, limits: 210...290, visible: visible) { [weak self] n in
      self?.defaults.set(n, forKey: "TaskSidebarWidth")
      self?.needsLayout = true
    }
  private lazy var history = SidebarFooter("History", icon: TaskNavigationAppearance.history.symbol, style: .task,
    tint: Kind.tasks.tint, iconTint: TaskNavigationAppearance.history.color,
    tooltip: "Drop tasks here to mark them complete", selected: false,
    drop: { [weak self] in self?.completeDroppedTasks($0) ?? false }) { [weak w] in
      if let pane = w?.activePane, !pane.isHistory { pane.browse(.done) }
    }
  private lazy var trash = SidebarFooter("Trash", icon: TaskNavigationAppearance.trash.symbol, style: .task,
    tint: Kind.tasks.tint, iconTint: TaskNavigationAppearance.trash.color,
    tooltip: "Drop tasks here to move them to Trash", selected: false,
    drop: { [weak self] in self?.trashDroppedTasks($0) ?? false }) { [weak w] in w?.activePane.browse(.trash) }
  private lazy var controls = [
    DesktopButton("sidebar.left", label: "Toggle sidebar") { [weak self] in
      guard let self else { return }
      if self.crowded { self.w.accessoryVisible = false; self.visible = true }
      else { self.visible.toggle() }
    },
    DesktopButton("chevron.left", label: "Back") { [weak w] in
      guard let pane = w?.activePane else { return }
      if pane.canGoBack { pane.travel(back: true, in: pane.visible) }
      else { pane.highlighted = nil; pane.selected = nil }
    },
    DesktopButton("chevron.right", label: "Forward") { [weak w] in
      if let pane = w?.activePane { pane.travel(back: false, in: pane.visible) }
    },
    DesktopButton("magnifyingglass", label: "Search tasks") { [weak w] in w?.activePane.openPalette(.search) }
  ]
  private var renaming: String?
  private var lastContext: String?
  private var observing = false
  private var lastState: Data?
  private var lastSplitState: TaskList.SplitState?
  private var modelState: ModelState?
  private lazy var coordinator = WorkspaceCoordinator { [weak self] invalidations, checkModel, revision in
    self?.commit(requested: invalidations, checkModel: checkModel, revision: revision)
  }
  private var observedSecond: TaskList?
  private var githubPoll: Task<Void, Never>?
  private weak var presentedPane: TaskList?

  private struct PaneState: Equatable {
    let id: ObjectIdentifier
    let scope: Scope
    let group: String
    let namedView: String?
    let foldedSections: Set<String>
    let viewKey: String
    let viewPlaceKey: String
    let paneLayout: TaskLayout
    let layout: TaskLayout
    let catalog: UUID
    let library: UUID
    let rows: UInt64
    let expandedLists: Set<String>
    let selected: UUID?
    let selecting: Bool
    let selection: Set<UUID>
    let selectedHabitID: String?
    let highlighted: UUID?
    let editing: UUID?
    let graphFocus: UUID?
    let graphSelection: Set<UUID>
    let contextual: TaskList.ContextualSelection
    let paletteMode: PaletteMode?
    let composerPresented: Bool
    let composerPrompt: Bool
    let panelID: UUID?
    let connectionID: UUID?
    let repeatTaskID: UUID?
    let repeatProjectID: String?
    let listSettingsID: String?
    let managingLabels: Bool
    let review: ReviewView?
    let focusRequest: TaskList.FocusPresentationRequest?
    let filter: SearchFilter
    let attention: TaskList.AttentionDrilldown?
    let isHistory: Bool
    let ready: Bool
    let locked: Bool
    let canOpenBeside: Bool
    let accessoryVisible: Bool
    let route: TaskPageRoute
    let viewSearchActive: Bool
    let viewSearchQuery: String
    let viewSearchFocusNonce: Int
    let hasActiveFocus: Bool
    let canUseViews: Bool

    @MainActor init(_ pane: TaskList) {
      id = ObjectIdentifier(pane)
      scope = pane.scope
      group = pane.group
      namedView = pane.namedView
      foldedSections = pane.foldedSections
      viewKey = pane.viewKey
      viewPlaceKey = pane.viewPlaceKey
      paneLayout = pane.paneLayout
      layout = pane.layout
      catalog = pane.catalogRevision
      library = pane.libraryRevision
      rows = pane.rowsRevision
      expandedLists = pane.expandedLists
      selected = pane.selected
      selecting = pane.selecting
      selection = pane.selection
      selectedHabitID = pane.selectedHabitID
      highlighted = pane.highlighted
      editing = pane.editingRowID
      graphFocus = pane.graphFocus
      graphSelection = pane.graphSelection
      contextual = pane.contextualSelection
      paletteMode = pane.paletteMode
      composerPresented = pane.composer.isPresented
      composerPrompt = pane.composer.pendingDiscardPrompt != nil
      panelID = pane.panel?.id
      connectionID = pane.connection?.id
      repeatTaskID = pane.repeatTask?.id
      repeatProjectID = pane.repeatProject?.id
      listSettingsID = pane.listSettingsTarget?.id
      managingLabels = pane.managingLabels
      review = pane.review
      focusRequest = pane.focusRequest
      filter = pane.filter
      attention = pane.attentionDrilldown
      isHistory = pane.isHistory
      ready = pane.ready
      locked = Privacy.shared.locked
      canOpenBeside = pane.canOpenBeside
      accessoryVisible = pane.accessoryVisible
      let route = pane.resolvedPageRoute
      self.route = route
      viewSearchActive = pane.viewSearchActive
      viewSearchQuery = pane.viewSearchQuery
      viewSearchFocusNonce = pane.viewSearchFocusNonce
      hasActiveFocus = pane.hasActiveFocus
      canUseViews = pane.canUseViews
    }
  }

  private struct ModelState: Equatable {
    let active: PaneState
    let main: PaneState
    let second: PaneState?
    let secondaryActive: Bool
    let splitRatio: Double
    let sidebarContext: String
  }

  init(w: TaskList) {
    self.w = w
    super.init()
    TaskSearchWarmup.start()
    if let data = defaults.data(forKey: "TaskSplit.v3"), let state = try? JSONDecoder().decode(TaskList.SplitState.self, from: data) {
      w.restoreSplit(state)
      lastState = data
      lastSplitState = state
    } else if let data = defaults.data(forKey: "TaskSplit.v2") { w.restoreLegacySplit(data) }
    defaults.removeObject(forKey: "TaskSplit.v2")
    sidebar.draggable = true
    [outline, rule, history, trash].forEach { sidebar.addSubview($0) }
    addSubview(split.view)
    addSubview(sidebarHost)
    controls.forEach { addSubview($0) }
    NotificationCenter.default.publisher(for: .windowChromeGeometryDidChange).sink { [weak self] note in
      guard let self, let window = note.object as? NSWindow, window === self.window else { return }
      self.needsLayout = true
    }.store(in: &subscriptions)
    NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification).sink { [weak self] _ in
      guard let self else { return }
      self.needsLayout = true
      self.updateGitHubPoll()
    }.store(in: &subscriptions)
    for event in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
      NotificationCenter.default.publisher(for: event).sink { [weak self] _ in
        self?.updateGitHubPoll()
      }.store(in: &subscriptions)
    }
    Privacy.shared.$locked.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.updateGitHubPoll()
    }.store(in: &subscriptions)
    NotificationCenter.default.publisher(for: ProjectRequest.notification).sink { [weak self] note in
      guard let self, let request = note.userInfo?["request"] as? ProjectRequest,
        let pane = note.object as? TaskList, let list = pane.currentProject else { return }
      self.projectAction(request, list)
    }.store(in: &subscriptions)
    w.objectWillChange.sink { [weak self] _ in self?.scheduleModelChange() }.store(in: &subscriptions)
    w.composer.objectWillChange.sink { [weak self] _ in self?.scheduleModelChange() }.store(in: &subscriptions)
    w.accessory.objectWillChange.sink { [weak self] _ in
      self?.schedule([.inspector], checkModel: true)
    }.store(in: &subscriptions)
    refresh()
  }
  required init?(coder: NSCoder) { nil }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil {
      githubPoll?.cancel()
      githubPoll = nil
    }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { schedule([.presentation], checkModel: true) }
    updateGitHubPoll()
  }

  deinit { githubPoll?.cancel() }

  /// Restores the removed SwiftUI `GitHubRefresh` lifecycle: poll watched
  /// GitHub links only while the window is active and the preference is on.
  private func updateGitHubPoll() {
    let active = window != nil && NSApp.isActive && !Privacy.shared.locked
    let enabled = active && UserDefaults.standard.bool(forKey: "haru.tasks.github.poll")
    guard enabled else {
      githubPoll?.cancel()
      githubPoll = nil
      return
    }
    guard githubPoll == nil else { return }
    githubPoll = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        await self.w.githubWatcher.refresh(self.w)
        do { try await Task.sleep(for: .seconds(60)) } catch { return }
      }
    }
  }

  override func layout() {
    super.layout()
    let shown = visible && !crowded
    // The split item reserves or releases space at the endpoint immediately;
    // the navigation itself slides on a fixed-size layer, so the editor and
    // inspector are not remeasured on every animation tick.
    split.update(visible: shown, reduceMotion: true)
    split.view.frame = bounds
    let navWidth = navigationWidth
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    sidebarHost.frame = CGRect(x: rtl ? bounds.width - navWidth : 0, y: 0,
      width: navWidth, height: bounds.height)
    sidebarHost.setVisible(shown, offset: rtl ? navWidth : -navWidth,
      reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    sidebar.frame = sidebarHost.bounds
    let width = sidebar.bounds.width, height = sidebar.bounds.height
    outline.frame = CGRect(x: 0, y: 44, width: width, height: max(0, height - 122))
    rule.frame = CGRect(x: 18, y: height - 76, width: max(0, width - 36), height: 1)
    history.frame = CGRect(x: 12, y: height - 68, width: max(0, width - 24), height: 27)
    trash.frame = CGRect(x: 12, y: height - 39, width: max(0, width - 24), height: 27)
    let compact = PaneLayout.isCompact(
      windowWidth: window?.contentView?.bounds.width ?? window?.frame.width ?? bounds.width)
    controls[1].isHidden = compact
    controls[2].isHidden = compact
    let geometry = w.taskWindow?.chromeGeometry ?? WindowChromeGeometry.fallback
    func place(_ index: Int, _ x: CGFloat) {
      controls[index].frame = geometry.frame(x: x, width: 28, height: 28, in: self)
    }
    if compact {
      place(0, WindowChrome.trafficLightClearance)
      place(3, WindowChrome.trafficLightClearance + 30)
    } else {
      place(0, WindowChrome.trafficLightClearance)
      place(1, WindowChrome.trafficLightClearance + 30)
      place(2, WindowChrome.trafficLightClearance + 58)
      place(3, WindowChrome.trafficLightClearance + 88)
    }
    workspace.needsLayout = true
  }

  private func captureModelState() -> ModelState {
    let main = PaneState(w)
    let second = w.secondPane.map { PaneState($0) }
    let active = PaneState(w.activePane)
    return ModelState(
      active: active, main: main, second: second,
      secondaryActive: w.secondaryActive, splitRatio: w.splitRatio,
      sidebarContext: w.sidebarContext)
  }

  private func invalidation(from old: ModelState, to new: ModelState) -> WorkspaceInvalidation {
    guard old != new else { return [] }
    var mask: WorkspaceInvalidation = []

    let navigationStructure = old.active.catalog != new.active.catalog
      || old.active.expandedLists != new.active.expandedLists
      || old.active.composerPresented != new.active.composerPresented
      || old.active.canOpenBeside != new.active.canOpenBeside
      || (old.active.scope == .habits) != (new.active.scope == .habits)
      || old.second?.id != new.second?.id || old.secondaryActive != new.secondaryActive
    if navigationStructure { mask.insert(.navigation) }

    let navigationSelection = old.active.id != new.active.id
      || old.active.scope != new.active.scope || old.active.group != new.active.group
      || old.active.namedView != new.active.namedView || old.active.viewKey != new.active.viewKey
      || old.active.paneLayout != new.active.paneLayout || old.active.layout != new.active.layout
    if navigationSelection { mask.insert(.navigationSelection) }

    func rowsChanged(_ a: PaneState?, _ b: PaneState?) -> Bool {
      guard let a, let b else { return a != nil || b != nil }
      return a.rows != b.rows || a.library != b.library || a.catalog != b.catalog
        || a.filter != b.filter || a.attention != b.attention
        || a.viewKey != b.viewKey || a.viewPlaceKey != b.viewPlaceKey
        || a.scope != b.scope || a.group != b.group || a.layout != b.layout
        || a.paneLayout != b.paneLayout
    }
    let rows = rowsChanged(old.main, new.main) || rowsChanged(old.second, new.second)
    if rows { mask.insert(.taskRows) }

    let disclosure = old.main.foldedSections != new.main.foldedSections
      || old.second?.foldedSections != new.second?.foldedSections
    if disclosure { mask.insert(.disclosure) }

    let routeChanged = old.main.route != new.main.route
      || old.second?.route != new.second?.route
      || old.active.route != new.active.route
    if routeChanged {
      mask.insert(.route)
      mask.insert(.chrome)
    }

    func chromeChanged(_ a: PaneState?, _ b: PaneState?) -> Bool {
      guard let a, let b else { return a != nil || b != nil }
      return a.route != b.route || a.rows != b.rows || a.library != b.library || a.catalog != b.catalog
        || a.filter != b.filter || a.attention != b.attention || a.viewKey != b.viewKey
        || a.scope != b.scope || a.group != b.group || a.layout != b.layout || a.paneLayout != b.paneLayout
        || a.namedView != b.namedView || a.isHistory != b.isHistory
        || a.canUseViews != b.canUseViews || a.selectedHabitID != b.selectedHabitID
        || a.viewSearchActive != b.viewSearchActive || a.viewSearchQuery != b.viewSearchQuery
        || a.viewSearchFocusNonce != b.viewSearchFocusNonce || a.hasActiveFocus != b.hasActiveFocus
        || a.focusRequest != b.focusRequest || a.accessoryVisible != b.accessoryVisible
        || a.ready != b.ready || a.locked != b.locked || a.canOpenBeside != b.canOpenBeside
    }
    if chromeChanged(old.main, new.main) || chromeChanged(old.second, new.second)
      || old.second?.id != new.second?.id
    {
      mask.insert(.chrome)
    }

    func selectionChanged(_ a: PaneState?, _ b: PaneState?) -> Bool {
      guard let a, let b else { return a != nil || b != nil }
      return a.selected != b.selected || a.selecting != b.selecting || a.selection != b.selection
        || a.highlighted != b.highlighted || a.editing != b.editing
        || a.selectedHabitID != b.selectedHabitID || a.graphFocus != b.graphFocus
        || a.graphSelection != b.graphSelection
    }
    let selection = selectionChanged(old.main, new.main) || selectionChanged(old.second, new.second)
    if selection { mask.insert(.selection) }

    let inspector = rows || selection
      || old.sidebarContext != new.sidebarContext
      || old.active.contextual != new.active.contextual
      || old.main.contextual != new.main.contextual
      || old.second?.contextual != new.second?.contextual
      || old.active.viewKey != new.active.viewKey
      || old.active.scope != new.active.scope || old.active.group != new.active.group
    if inspector { mask.insert(.inspector) }

    func presentationChanged(_ a: PaneState?, _ b: PaneState?) -> Bool {
      guard let a, let b else { return a != nil || b != nil }
      return a.paletteMode != b.paletteMode || a.composerPresented != b.composerPresented
        || a.composerPrompt != b.composerPrompt || a.panelID != b.panelID
        || a.connectionID != b.connectionID || a.repeatTaskID != b.repeatTaskID
        || a.repeatProjectID != b.repeatProjectID || a.listSettingsID != b.listSettingsID
        || a.managingLabels != b.managingLabels || a.review != b.review
        || a.focusRequest != b.focusRequest || a.ready != b.ready || a.locked != b.locked
        || a.canOpenBeside != b.canOpenBeside || a.accessoryVisible != b.accessoryVisible
    }
    let presentation = presentationChanged(old.main, new.main) || presentationChanged(old.second, new.second)
      || old.second?.id != new.second?.id || old.secondaryActive != new.secondaryActive
      || old.splitRatio != new.splitRatio
    if presentation { mask.insert(.presentation) }

    if old.main.locked != new.main.locked || old.main.ready != new.main.ready
      || old.second?.locked != new.second?.locked || old.second?.ready != new.second?.ready
    {
      mask.insert(.appearance)
    }
    return mask
  }

  private func configureSecondary() {
    let other = w.secondPane
    guard other !== observedSecond else { return }
    observedSecond = other
    otherChanges.removeAll()
    guard let other else { return }
    other.objectWillChange.sink { [weak self] _ in self?.scheduleModelChange() }.store(in: &otherChanges)
    other.composer.objectWillChange.sink { [weak self] _ in self?.scheduleModelChange() }.store(in: &otherChanges)
    other.accessory.objectWillChange.sink { [weak self] _ in
      self?.schedule([.inspector], checkModel: true)
    }.store(in: &otherChanges)
  }

  /// Reads every Observation-tracked display field so @Observable preference
  /// changes (which do not publish through Combine) still schedule one commit.
  private func observeDisplay(_ pane: TaskList?) {
    guard let pane else { return }
    _ = pane.layout
    _ = pane.paneLayout
    _ = pane.viewKey
    _ = pane.showingOverview
    _ = pane.canUseViews
    _ = pane.usesCollectionToolbar
    _ = pane.listProperties
    _ = pane.boardProperties
    _ = pane.boardGrouping
    _ = pane.boardLanes
    _ = pane.boardHidden
    _ = pane.hiddenBoardColumnIDs
    _ = pane.timelineGroup
    _ = pane.timelineScale
    _ = pane.timelineColors
    _ = pane.timelineWeekends
    _ = pane.timelineCompleted
    _ = pane.showCompletedInList
    _ = pane.showHabits
    _ = pane.habitsCollapsed
    _ = pane.includeSublists
    _ = pane.nestSubtasksInList
    _ = pane.isFlatSubtaskView
    _ = pane.activeView
    _ = pane.selectedViewID
    _ = pane.selectedHabitID
    _ = pane.foldedSections
    _ = pane.expandedLists
  }

  private func installObservations() {
    guard !observing else { return }
    observing = true
    withObservationTracking {
      observeDisplay(w)
      observeDisplay(w.secondPane)
      _ = w.selection
      _ = w.selecting
      _ = w.secondPane?.selection
      _ = w.secondPane?.selecting
    } onChange: { [weak self] in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.observing = false
        self.scheduleModelChange()
      }
    }
  }

  private func scheduleModelChange() {
    schedule([], checkModel: true)
  }

  private func schedule(_ invalidation: WorkspaceInvalidation, checkModel: Bool = false) {
    coordinator.schedule(invalidation, checkModel: checkModel)
  }

  private func commit(requested: WorkspaceInvalidation, checkModel: Bool, revision: UInt64) {
    var mask = requested
    if checkModel {
      let next = captureModelState()
      if let old = modelState {
        mask.formUnion(invalidation(from: old, to: next))
      } else {
        mask.formUnion(.all)
      }
      modelState = next
      configureSecondary()
    }
    apply(mask, revision: revision, modelChecked: checkModel)
    installObservations()
  }

  private func persistSplitIfNeeded() {
    let split = w.splitState
    guard split != lastSplitState || (split == nil && lastState != nil) else { return }
    let data = split.flatMap { try? JSONEncoder().encode($0) }
    if data != lastState {
      defaults.set(data, forKey: "TaskSplit.v3")
      lastState = data
    }
    lastSplitState = split
  }

  private func selectedNavigationIDs(for pane: TaskList) -> Set<String> {
    var ids = Set<String>()
    if pane.composer.isPresented { ids.insert("compose") }
    if pane.paneLayout == .projects {
      ids.insert("projects")
    } else if !pane.group.isEmpty {
      ids.insert("project:" + pane.group)
    } else if pane.scope == .habits {
      ids.insert("habits")
    } else if pane.namedView == nil, [.inbox, .today, .upcoming, .all].contains(pane.scope) {
      ids.insert("scope:" + pane.scope.rawValue)
    }
    return ids
  }

  private func refreshNavigation() {
    let pane = w.activePane
    outline.update(items: navigationItems(composerPresented: pane.composer.isPresented))
  }

  /// Full reconciliation used on first mount and explicit refresh requests.
  func refresh() {
    modelState = captureModelState()
    configureSecondary()
    coordinator.commitNow(.all, checkModel: false)
    installObservations()
  }

  private func apply(_ invalidation: WorkspaceInvalidation, revision: UInt64, modelChecked: Bool) {
    #if HARU_BENCH
      let preparationStart = WorkspaceTransitionMetrics.now()
    #endif
    let pane = w.activePane
    if lastContext != w.sidebarContext {
      lastContext = w.sidebarContext
      w.accessory.project = nil
    }
    let visual = invalidation.intersects([
      .route, .chrome, .navigation, .navigationSelection, .taskRows, .selection, .inspector, .presentation,
      .appearance, .geometry,
    ]) || modelChecked
    if visual {
      w.taskWindow?.beginCommit(revision)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
    }
    if invalidation.intersects([.route, .navigation, .navigationSelection]) {
      window?.existingPresentations?.closeAll()
    }
    if invalidation.intersects([.route, .navigation, .navigationSelection, .selection, .presentation]) {
      persistSplitIfNeeded()
    }
    if invalidation.contains(.navigation) {
      refreshNavigation()
    } else if invalidation.contains(.navigationSelection) {
      outline.updateSelection(selectedNavigationIDs(for: pane))
    }
    if invalidation.intersects([
      .route, .chrome, .navigation, .navigationSelection, .selection, .presentation, .appearance,
    ]) {
      controls[1].isEnabled = pane.canGoBack || pane.selected != nil
      controls[2].isEnabled = pane.canGoForward
      controls[3].contentTintColor = pane.paletteMode == .search ? Kind.tasks.tint : HaruColors.textSecondary
      history.update(selected: pane.isHistory)
      trash.update(selected: pane.scope == .trash && pane.group.isEmpty)
    }
    if invalidation.contains(.geometry) || invalidation.intersects([.route, .chrome]) {
      needsLayout = true
      workspace.needsLayout = true
    }
    let fullWorkspace = invalidation.intersects([
      .route, .chrome, .navigation, .navigationSelection, .taskRows, .presentation, .appearance, .geometry,
    ])
    if fullWorkspace || invalidation.intersects([.selection, .inspector]) {
      if fullWorkspace {
        workspace.update(w, invalidated: invalidation)
      } else {
        workspace.applyInvalidation(invalidation, for: w)
      }
      if invalidation.intersects([
        .route, .chrome, .navigation, .navigationSelection, .presentation, .geometry, .appearance,
      ]) {
        needsLayout = true
        workspace.needsLayout = true
      }
    }
    // Geometry is settled before the renderer swaps so the incoming surface is
    // laid out and its viewport restored while still hidden from display.
    // Pure destination/content updates keep their geometry and lay out on the
    // display pass; forcing the whole subtree here charged every switch for
    // sidebar tables and calendar pages that were not becoming more visible.
    if visual, window != nil, bounds.width > 0,
      invalidation.intersects([.geometry, .presentation, .appearance])
    {
      needsLayout = true
      layoutSubtreeIfNeeded()
    }
    if !invalidation.isEmpty {
      w.taskWindow?.syncNow(w, invalidation, revision: revision)
      if let other = w.secondPane { w.taskWindow?.syncNow(other, invalidation, revision: revision) }
    }
    #if HARU_BENCH
      if invalidation.intersects([.route, .navigation, .navigationSelection, .taskRows, .presentation]) {
        WorkspaceTransitionMetrics.preparationTimes.append(WorkspaceTransitionMetrics.now() - preparationStart)
      }
    #endif
    if visual {
      WorkspaceTiming.interval("Workspace transaction commit") {
        CATransaction.commit()
      }
    }
    if invalidation.contains(.presentation) {
      reconcilePresentedSheet()
      presentPending(pane)
    }
  }

  private func show(
    _ controller: NSViewController, owner: TaskList? = nil, key: String? = nil,
    dismiss: @escaping () -> Void = {}
  ) {
    guard let window else { return }
    let namespacedKey = key.map { "tasks.\($0)" }
    let didPresent = window.sheetPresenter.present(controller, key: namespacedKey) { [weak self] in
      guard let self else { return }
      self.presentedPane = nil
      dismiss()
      self.schedule([.presentation], checkModel: true)
    }
    if didPresent { presentedPane = owner }
  }

  private func pendingPresentationKey(for pane: TaskList) -> String? {
    if let panel = pane.panel { return "panel.\(panel.id.uuidString)" }
    if let connection = pane.connection { return "connection.\(connection.id.uuidString)" }
    if let task = pane.repeatTask { return "repeatTask.\(task.id.uuidString)" }
    if let project = pane.repeatProject { return "repeatProject.\(project.id)" }
    if let list = pane.listSettingsTarget { return "listSettings.\(list.id)" }
    if pane.managingLabels { return "labels" }
    if let review = pane.review { return "review.\(String(describing: review))" }
    return nil
  }

  private func reconcilePresentedSheet() {
    guard let window, let presenter = window.existingSheetPresenter,
      presenter.presentedKey?.hasPrefix("tasks.") == true,
      let owner = presentedPane else { return }
    let expected = pendingPresentationKey(for: owner).map { "tasks.\($0)" }
    if presenter.presentedKey != expected {
      presentedPane = nil
      presenter.dismiss(ifKeyNotEqualTo: expected)
    }
  }

  private func presentPending(_ pane: TaskList) {
    guard let window, !window.sheetPresenter.isPresenting, !Privacy.shared.locked else { return }
    if pane.composer.isPresented || pane.composer.pendingDiscardPrompt != nil {
      // TaskWindowContent owns the pane's TaskComposerHost; the composer is
      // presented through NativeModalHost so it blocks workspace interaction.
      return
    } else if let panel = pane.panel {
      show(
        TaskChooser(w: pane, panel: panel, tool: panel.tool),
        owner: pane, key: "panel.\(panel.id.uuidString)"
      ) { if pane.panel?.id == panel.id { pane.panel = nil } }
    } else if let panel = pane.connection {
      show(
        TaskConnectionPicker(w: pane, rows: panel.rows, tool: panel.tool) { [weak window] in
          if let sheet = window?.attachedSheet { window?.endSheet(sheet) }
        },
        owner: pane, key: "connection.\(panel.id.uuidString)"
      ) { pane.connection = nil }
    } else if let task = pane.repeatTask {
      show(RepeatEditor(w: pane, task: task), owner: pane, key: "repeatTask.\(task.id.uuidString)") {
        pane.repeatTask = nil
      }
    } else if let list = pane.repeatProject {
      show(RepeatEditor(w: pane, group: list), owner: pane, key: "repeatProject.\(list.id)") {
        pane.repeatProject = nil
      }
    } else if let list = pane.listSettingsTarget {
      show(ListSettingsSheet(w: pane, list: list), owner: pane, key: "listSettings.\(list.id)") {
        pane.listSettingsTarget = nil
      }
    } else if pane.managingLabels {
      show(TaskLabelManagement(library: pane), owner: pane, key: "labels") { pane.managingLabels = false }
    } else if let mode = pane.review {
      show(TaskReview(w: pane, mode: mode), owner: pane, key: "review.\(String(describing: mode))") {
        pane.review = nil
      }
    }
  }

  private func newList(_ parent: String?) {
    show(NewListSheet(w: w, initialParentID: parent) { [weak w] list in w?.activePane.browse(group: list.id) })
  }

  private func projectAction(_ request: ProjectRequest, _ list: CollectionRecord) {
    switch request {
    case .appearance: show(ListAppearanceSheet(w: w, list: list))
    case .child: newList(list.id)
    case .move: show(MoveListSheet(w: w, list: list))
    case .delete:
      if !w.catalog.listChildren(of: list.id).isEmpty { show(ListSubtreeDispositionSheet(w: w, list: list)); return }
      let count = w.items.filter { !$0.trashed && $0.collectionID == list.id }.count
      ConfirmationPresenter.present(
        "Delete “\(list.name)”?",
        message: "This list and its \(count) tasks will be moved to Trash.",
        confirm: "Move List to Trash",
        destructive: true,
        in: window
      ) { [weak w] in _ = w?.deleteProject(list) }
    }
  }
  private func dropOnListsRoot(_ values: [String]) -> Bool {
    var moved = false
    for value in values where value.hasPrefix("list:") {
      let id = String(value.dropFirst("list:".count))
      if let list = w.catalog.activeGroup(id), list.parentID != nil {
        moved = w.moveList(list, to: nil) || moved
      }
    }
    return moved
  }
  private func navigationItems(composerPresented: Bool) -> [SidebarItem] {
    let w = owner.activePane
    let tint = Kind.tasks.tint
    let newTitle = w.scope == .habits ? String(localized: "New habit") : String(localized: "New task")
    var items = [SidebarItem("compose", newTitle, icon: "plus", style: .compose,
      tint: tint, selected: composerPresented) { w.openComposer() }]
    items[0].tooltip = { .command(.newTask, titleOverride: newTitle) }
    for scope in [Scope.inbox, .today, .upcoming] {
      let active = w.scope == scope && w.group.isEmpty && w.namedView == nil && w.paneLayout != .projects
      let appearance = scope.navigationAppearance
      var item = SidebarItem("scope:" + scope.rawValue, scope.label, icon: appearance.symbol,
        style: .task, tint: tint, selected: active) { w.browse(scope) }
      item.iconTint = appearance.color
      item.tooltip = {
        switch scope {
        case .inbox: .init(title: String(localized: "Tasks without a list"))
        case .today: .init(title: String(localized: "Review today’s tasks and overdue work"))
        default: .init(title: String(localized: "Tasks scheduled after today"))
        }
      }
      item.canDrop = { values in
        !w.droppedTasks(from: values, includeTrashed: true).isEmpty
          || !w.droppedCalendarEvents(from: values).isEmpty
      }
      if w.canOpenBeside { item.menu = { close in
        let menu = DesktopActionMenu(close: close)
        menu.add("Open beside", "rectangle.split.2x1") { w.openBeside(.collection(scope)) }
        return menu
      } }
      item.drop = { [weak self] in self?.dropOnSidebarScope(scope, values: $0) ?? false }
      items.append(item)
    }
    do {
      let scope = Scope.all
      let active = w.scope == scope && w.group.isEmpty && w.namedView == nil && w.paneLayout != .projects
      let appearance = scope.navigationAppearance
      var item = SidebarItem("scope:" + scope.rawValue, scope.label, icon: appearance.symbol,
        style: .task, tint: tint, selected: active) { w.browse(scope) }
      item.iconTint = appearance.color
      item.tooltip = { .init(title: String(localized: "Browse tasks across all lists and the inbox")) }
      if w.canOpenBeside { item.menu = { close in
        let menu = DesktopActionMenu(close: close)
        menu.add("Open beside", "rectangle.split.2x1") { w.openBeside(.collection(scope)) }
        return menu
      } }
      item.drop = { [weak self] in self?.dropOnSidebarScope(scope, values: $0) ?? false }
      items.append(item)
    }
    do {
      let appearance = TaskNavigationAppearance.projects
      var item = SidebarItem("projects", String(localized: "Projects"), icon: appearance.symbol,
        style: .task, tint: tint, selected: w.paneLayout == .projects) { w.openPortfolio() }
      if w.canOpenBeside { item.menu = { close in
        let menu = DesktopActionMenu(close: close)
        menu.add("Open beside", "rectangle.split.2x1") { w.openBeside(.portfolio) }
        return menu
      } }
      item.tooltip = { .init(title: String(localized: "Compare project progress and target dates")) }
      item.iconTint = appearance.color
      items.append(item)
    }
    do {
      let appearance = Scope.habits.navigationAppearance
      var item = SidebarItem("habits", Scope.habits.label, icon: appearance.symbol,
        style: .task, tint: tint, selected: w.scope == .habits) { w.browse(.habits) }
      if w.canOpenBeside { item.menu = { close in
        let menu = DesktopActionMenu(close: close)
        menu.add("Open beside", "rectangle.split.2x1") { w.openBeside(.collection(.habits)) }
        return menu
      } }
      item.tooltip = { .init(title: String(localized: "Check in and review habit streaks")) }
      item.iconTint = appearance.color
      items.append(item)
    }
    let add: () -> Void = { [weak self] in self?.newList(nil) }
    var lists = SidebarItem("lists", String(localized: "Lists"), style: .caption, tint: tint, height: 32)
    lists.add = .init(label: String(localized: "New list"), perform: add)
    lists.drop = { [weak self] in self?.dropOnListsRoot($0) ?? false }
    items.append(lists)
    let projects = w.catalog.activeProjects
    let roots = w.catalog.listChildren(of: nil, using: projects)
    if roots.isEmpty {
      items.append(SidebarItem("empty", String(localized: "New list…"), icon: "plus", style: .create,
        tint: tint, activate: add))
    }
    return items + sidebarListOutline(roots, projects: projects, depth: 0)
  }

  private func sidebarListOutline(
    _ lists: [CollectionRecord], projects: [String: CollectionRecord], depth: Int
  ) -> [SidebarItem] {
    let w = owner.activePane
    return lists.map { list in
      let children = w.catalog.listChildren(of: list.id, using: projects)
      let hasChildren = !children.isEmpty
      let expanded = w.expandedLists.contains(list.id)
      let descendants = sidebarListOutline(children, projects: projects, depth: depth + 1)
      var item = SidebarItem("project:" + list.id, list.name, icon: list.listIconName, style: .project,
        tint: Kind.tasks.tint, selected: w.group == list.id, depth: depth, children: descendants,
        expanded: expanded) { w.browse(group: list.id) }
      item.tooltip = { w.listPreview(list) }
      item.iconTint = list.listTintColor
      item.editIcon = { [weak self] in self?.projectAction(.appearance, list) }
      if hasChildren { item.toggle = { w.toggleListExpanded(list.id) } }
      if renaming == list.id {
        item.editor = .init(initial: list.name, placeholder: String(localized: "List name")) { [weak self] value in
          self?.renaming = nil
          if let value, value != list.name, let current = w.catalog.activeGroup(list.id) { w.renameProject(current, to: value) }
          self?.refreshNavigation()
        }
      }
      item.menu = { [weak self] close in
        let menu = DesktopActionMenu(close: close)
        if w.canOpenBeside {
          menu.add("Project properties", "info.circle") { w.inspectProject(list.id) }
          menu.add("Open beside", "rectangle.split.2x1") { w.openBeside(.collection(.all, group: list.id)) }
        }
        menu.add("Rename", "pencil") { self?.renaming = list.id; self?.refreshNavigation() }
        menu.add("New task", "plus.circle") { w.browse(group: list.id); w.openComposer() }
        menu.add("Create sublist", "folder.badge.plus", enabled: w.catalog.canCreateChildList(under: list.id)) { self?.newList(list.id) }
        menu.add("Icon & color", "paintpalette") { self?.projectAction(.appearance, list) }
        menu.add("Move to…", "arrow.right.circle") { self?.projectAction(.move, list) }
        menu.add("List settings", "gearshape") { w.listSettingsTarget = list }
        menu.add("Move to Trash", "trash", destructive: true) { self?.projectAction(.delete, list) }
        return menu
      }
      item.drag = .init(id: list.id)
      item.canDrop = { values in
        if let listID = values.first(where: { $0.hasPrefix("list:") }).map({ String($0.dropFirst(5)) }) {
          return listID != list.id && !w.catalog.listDescendantIDs(of: listID).contains(list.id)
        }
        return !w.droppedTasks(from: values, includeTrashed: true).isEmpty
          || !w.droppedCalendarEvents(from: values).isEmpty
      }
      item.drop = { [weak self] values in
        let ok = self?.dropOnSidebarProject(list, values: values) ?? false
        if DragSessionCoordinator.shared.localPayload == nil {
          DragSessionCoordinator.shared.endDrag(committed: ok)
        }
        return ok
      }
      item.targeted = { targeted in
        if targeted {
          if hasChildren && !expanded {
            DragSessionCoordinator.shared.springLoader.hover(
              id: "sidebar:\(list.id)",
              delay: DragDropTuning.sidebarSpringLoadDelay,
              expand: {
                guard !w.expandedLists.contains(list.id) else { return false }
                w.expandedLists.insert(list.id)
                return true
              },
              revert: {
                w.expandedLists.remove(list.id)
              }
            )
          }
        } else {
          DragSessionCoordinator.shared.springLoader.cancelHover(for: "sidebar:\(list.id)")
        }
      }
      return item
    }
  }

  private func trashDroppedTasks(_ values: [String]) -> Bool {
    let targets = w.droppedTasks(from: values)
    guard !targets.isEmpty else { return false }
    return w.changeFromDrop(targets, "trash")
  }
  private func completeDroppedTasks(_ values: [String]) -> Bool {
    let targets = w.droppedTasks(from: values).filter { $0.completed == nil && $0.canceled == nil }
    guard !targets.isEmpty else { return false }
    return w.changeFromDrop(targets, "complete")
  }
  private func dropOnSidebarScope(_ targetScope: Scope, values: [String]) -> Bool {
    let allDropped = w.droppedTasks(from: values, includeTrashed: true)
    let trashed = allDropped.filter(\.trashed)
    let closed = allDropped.filter { !$0.trashed && ($0.completed != nil || $0.canceled != nil) }
    var changed = false
    if !trashed.isEmpty {
      changed = w.restoreFromTrash(trashed, destination: targetScope == .inbox ? "" : nil) || changed
    }
    if !closed.isEmpty {
      w.bulkReopen(closed)
      changed = true
    }
    let tasks = allDropped.compactMap { w.item($0.id) }.filter { !$0.trashed }
    let events = w.droppedCalendarEvents(from: values)
    switch targetScope {
    case .inbox:
      if !tasks.isEmpty {
        var spec = TaskMoveSpec()
        spec.project = .clear
        return w.commitTaskDrop(tasks, spec: spec, actionLabel: "project", toastDestination: "Inbox") || changed
      }
      if !events.isEmpty {
        return w.createTasks(from: events, projectID: nil)
      }
    case .today:
      if !tasks.isEmpty {
        var spec = TaskMoveSpec()
        spec.schedule = .set(Date())
        return w.commitTaskDrop(tasks, spec: spec, actionLabel: "schedule", toastDestination: "Today") || changed
      }
      if !events.isEmpty {
        return w.createTasks(from: events, plannedOverride: Date())
      }
    case .upcoming:
      let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) ?? Date()
      if !tasks.isEmpty {
        var spec = TaskMoveSpec()
        spec.schedule = .set(tomorrow)
        return w.commitTaskDrop(tasks, spec: spec, actionLabel: "schedule", toastDestination: "Tomorrow") || changed
      }
      if !events.isEmpty {
        return w.createTasks(from: events, plannedOverride: tomorrow)
      }
    case .all:
      if !events.isEmpty {
        return w.createTasks(from: events)
      }
    default:
      break
    }
    return changed
  }
  private func dropOnSidebarProject(_ project: CollectionRecord, values: [String]) -> Bool {
    var movedList = false
    for value in values where value.hasPrefix("list:") {
      let id = String(value.dropFirst("list:".count))
      if let dragged = w.catalog.activeGroup(id), w.catalog.canMoveList(dragged.id, to: project.id) {
        movedList = w.moveList(dragged, to: project.id) || movedList
      }
    }
    if movedList { return true }
    let allDropped = w.droppedTasks(from: values, includeTrashed: true)
    let trashed = allDropped.filter(\.trashed)
    let closed = allDropped.filter { !$0.trashed && ($0.completed != nil || $0.canceled != nil) }
    var changed = false
    if !trashed.isEmpty {
      changed = w.restoreFromTrash(trashed, destination: project.id) || changed
    }
    if !closed.isEmpty {
      w.bulkReopen(closed)
      changed = true
    }
    let tasks = allDropped.compactMap { w.item($0.id) }.filter { !$0.trashed }
    if !tasks.isEmpty {
      var spec = TaskMoveSpec()
      spec.project = .set(project.id)
      return w.commitTaskDrop(tasks, spec: spec, actionLabel: "project", toastDestination: project.name) || changed
    }
    let events = w.droppedCalendarEvents(from: values)
    if !events.isEmpty {
      return w.createTasks(from: events, projectID: project.id)
    }
    return changed
  }
}
