import AppKit
import Combine

enum SidebarPage: Int, CaseIterable {
  case properties, tasks, schedule
  var icon: String { ["info.circle", "checklist", "calendar"][rawValue] }
  var title: String { [String(localized: "Properties"), String(localized: "Tasks"), String(localized: "Schedule")][rawValue] }
}

@MainActor final class ContextualSidebarState: ObservableObject {
  @Published var project: String?
  private let store = ViewPreferencesStore(domain: "tasks.sidebar")
  @Published private var preferences = [String: Int]()
  private var inboxDefault: SidebarPage?
  private var sessions = [String: SidebarSession]()
  func session(in w: TaskList) -> SidebarSession {
    if let session = sessions[w.sidebarContext] { return session }
    let session = SidebarSession(w)
    sessions[w.sidebarContext] = session
    return session
  }
  func page(in w: TaskList) -> SidebarPage {
    if w.restrictedSidebar { return .properties }
    if let value = preferences[w.sidebarContext] ?? store.read(w.sidebarContext), let page = SidebarPage(rawValue: value) { return page }
    if w.graphFocus != nil { return .properties }
    if w.layout == .calendar || w.layout == .timeline { return .tasks }
    if w.layout == .list && [.today, .upcoming].contains(w.scope) { return .schedule }
    if w.layout == .list && w.scope == .inbox && w.group.isEmpty {
      if let inboxDefault { return inboxDefault }
      let initial: SidebarPage = w.contextualSelection == .none ? .tasks : .properties
      inboxDefault = initial
      return initial
    }
    return .properties
  }
  func select(_ page: SidebarPage, in w: TaskList) {
    guard !w.restrictedSidebar, !DragSessionCoordinator.shared.isDragging else { return }
    preferences[w.sidebarContext] = page.rawValue
    store.write(page.rawValue, to: w.sidebarContext, afterUpdate: true)
  }
}

@MainActor final class SidebarSession: ObservableObject {
  private struct Configuration: Codable {
    var source: String
    var criteria: SearchFilter
  }
  private let store = ViewPreferencesStore(domain: "tasks.sidebar.query")
  private let context: String
  private var configured = false
  private func save() {
    guard configured else { return }
    store.write(Configuration(source: source, criteria: criteria), to: context, afterUpdate: true)
  }
  let calendar = AppleCalendar()
  let propertiesPosition = TaskViewportPosition()
  private var schedulePositions = [Date: TaskViewportPosition]()
  func schedulePosition(on date: Date) -> TaskViewportPosition {
    let day = Calendar.current.startOfDay(for: date)
    if let position = schedulePositions[day] { return position }
    let position = TaskViewportPosition()
    let hour = Calendar.current.isDateInToday(day) ? Calendar.current.component(.hour, from: .now) : 8
    position.offset.y = CGFloat(min(22, max(8, hour - 1))) * CalendarPanel.hourHeight - 8
    schedulePositions[day] = position
    return position
  }
  @Published var source: String { didSet { save() } }
  @Published var criteria = SearchFilter() { didSet { save() } }
  func filterUnset(_ field: String) {
    criteria.rule = TaskRule(op: "all", children: [TaskRule(field: field, op: "empty")])
  }
  var unscheduled: Bool {
    guard let rule = criteria.rule, rule.op == "all", !rule.exclude,
      let children = rule.children, children.count == 1, let leaf = children.first else { return false }
    return leaf.field == "date" && leaf.op == "empty" && !leaf.exclude && leaf.children == nil
  }
  @Published var search = ""
  private var projection: TaskList?
  func query(for w: TaskList) -> TaskList {
    if let projection { return projection }
    let query = TaskList(projectionOf: w)
    projection = query
    return query
  }
  let tasksPosition = TaskViewportPosition()
  var anchored = false
  init(_ w: TaskList) {
    context = w.sidebarContext
    defer { configured = true }
    if let saved: Configuration = store.read(context) {
      source = saved.source
      criteria = saved.criteria
      return
    }
    source = w.scope == .today ? "scope.Inbox" : "scope.All"
    if !w.group.isEmpty { source = "list." + w.group }
    switch w.layout {
    case .list:
      source = w.scope == .inbox && w.group.isEmpty ? "scope.Today" : "scope.Inbox"
      if w.scope == .upcoming { filterUnset("date") }
    case .matrix: filterUnset("priority")
    case .board, .timeline, .calendar:
      source = w.group.isEmpty ? "scope.All" : "list." + w.group
      if w.scope == .inbox { source = "scope.Inbox" }
      filterUnset("date")
    default:
      if w.scope == .upcoming { filterUnset("date") }
    }
  }
  func anchor(_ w: TaskList) {
    guard !anchored else { return }
    anchored = true
    if w.layout == .calendar { calendar.date = w.workspaceCalendar.date }
    else if let date = w.timelinePositions[w.viewPlaceKey]?.date { calendar.date = date }
    else if w.scope == .upcoming, let date = w.visible.first?.scheduledStart { calendar.date = date }
  }
}

// Only phased, horizontal trackpad events that began inside this host qualify.
// Leave pointer drags, unphased wheels and horizontal child scroll views alone.
private final class SidebarSwipe: NSView {
  var changed: ((CGFloat, Bool) -> Void)?
  var isEnabled = true {
    didSet {
      guard !isEnabled else { return }
      horizontal = false
      delta = .zero
    }
  }
  private var monitor: Any?
  private var horizontal: Bool? = false
  private var delta = CGPoint.zero
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { stopMonitoring() }
    super.viewWillMove(toWindow: newWindow)
  }
  override func viewDidMoveToWindow() {
    stopMonitoring()
    guard window != nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      MainActor.assumeIsolated { self?.consume(event) == true } ? nil : event
    }
  }
  private func stopMonitoring() {
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
  }
  private func consume(_ event: NSEvent) -> Bool {
    guard isEnabled, event.window === window, event.hasPreciseScrollingDeltas else { return false }
    if !event.momentumPhase.isEmpty { return horizontal == true }
    guard !event.phase.isEmpty else { return false }
    if event.phase.contains(.began) {
      horizontal = false
      guard !isHiddenOrHasHiddenAncestor, bounds.contains(convert(event.locationInWindow, from: nil)),
        !DragSessionCoordinator.shared.isDragging, NSEvent.pressedMouseButtons == 0 else { return false }
      var child = window?.contentView?.hitTest(event.locationInWindow)
      while let view = child {
        if let scroll = view as? NSScrollView, scroll.hasHorizontalScroller,
           (scroll.documentView?.frame.width ?? 0) > scroll.contentSize.width + 1 { return false }
        child = view.superview
      }
      horizontal = nil
      delta = .zero
    }
    guard horizontal != false else { return false }
    delta.x -= event.scrollingDeltaX
    delta.y += event.scrollingDeltaY
    if horizontal == nil, max(abs(delta.x), abs(delta.y)) >= 3 {
      horizontal = abs(delta.x) > abs(delta.y)
    }
    guard horizontal == true else { return false }
    let finished = !event.phase.intersection([.ended, .cancelled]).isEmpty
    let fraction = min(1, max(-1, delta.x / max(1, bounds.width * 0.7)))
    changed?(event.phase.contains(.cancelled) ? 0 : fraction, finished)
    return true
  }
}

private final class AccessorySidebarClipView: DesktopSurface {
  init() {
    super.init(.clear)
    clipsToBounds = true
    wantsLayer = true
    layer?.masksToBounds = true
  }
  required init?(coder: NSCoder) { nil }
}

private final class AccessorySidebarTrackView: NSView {
  override var isFlipped: Bool { true }
  override init(frame frameRect: NSRect = .zero) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.masksToBounds = false
  }
  required init?(coder: NSCoder) { nil }
}

final class TaskAccessorySidebar: DesktopSurface {
  private let w: TaskList
  /// Shared window header axis owned by `TaskWindowContent`.
  var chromeGeometry: WindowChromeGeometry = .fallback {
    didSet { if oldValue != chromeGeometry { needsLayout = true } }
  }
  private let switcher = AccessorySidebarSwitcher()
  private let clip = AccessorySidebarClipView()
  private let track = AccessorySidebarTrackView()
  private let swipe = SidebarSwipe()
  private var pages: [SidebarPage: NSView] = [:]
  private var contextPages: [String: [SidebarPage: NSView]] = [:]
  private var contextOrder: [String] = []
  private var activeContext: String?
  private var currentPage: SidebarPage = .properties
  private var logicalPosition: CGFloat = 0
  private var interactiveProgress: CGFloat = 0
  private var transitionRevision = 0
  private var active = true
  private static let trackAnimationKey = "accessorySidebarTrack"

  init(_ w: TaskList) {
    self.w = w
    super.init(HaruColors.surfaceSidebar)
    clipsToBounds = true
    clip.addSubview(track)
    addSubview(clip)
    switcher.onSelect = { [weak self] page in self?.select(page) }
    addSubview(switcher)
    swipe.changed = { [weak self] fraction, finished in self?.swipeChanged(fraction, finished) }
    addSubview(swipe)
  }
  required init?(coder: NSCoder) { nil }

  private var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  private var isRTL: Bool { userInterfaceLayoutDirection == .rightToLeft }

  private func visualPosition(_ logical: CGFloat) -> CGFloat {
    isRTL ? CGFloat(SidebarPage.allCases.count - 1) - logical : logical
  }

  func refresh() {
    guard active, !w.showsTaskDetail else { return }
    let state = w.accessory
    let page = state.page(in: w)
    let session = state.session(in: w)
    let context = w.sidebarContext
    if context != activeContext {
      transitionRevision &+= 1
      switchContext(to: context)
      currentPage = page
      logicalPosition = CGFloat(page.rawValue)
      interactiveProgress = 0
      switcher.setSelection(page, progress: CGFloat(page.rawValue), animated: false)
      ensurePage(page, session: session)
      updatePageVisibility()
      if bounds.width <= 0 || bounds.height <= 0 { needsLayout = true }
      applyRestingLayoutIfPossible()
    } else if page != currentPage {
      if currentPage == .properties { dismissPropertiesPresentations() }
      transitionRevision &+= 1
      currentPage = page
      logicalPosition = CGFloat(page.rawValue)
      interactiveProgress = 0
      ensurePage(page, session: session)
      updatePageVisibility()
      switcher.setSelection(page, progress: CGFloat(page.rawValue), animated: false)
      if bounds.width <= 0 || bounds.height <= 0 { needsLayout = true }
      applyRestingLayoutIfPossible()
    } else {
      ensurePage(page, session: session)
    }
    switcher.setRestricted(w.restrictedSidebar)
    swipe.isEnabled = !w.restrictedSidebar
    refreshPage(page, session: session)
  }

  private func refreshPage(_ page: SidebarPage, session: SidebarSession) {
    switch page {
    case .properties:
      let override = w.accessory.project.flatMap {
        w.catalog.activeGroup($0) != nil && !w.restrictedSidebar ? $0 : nil
      }
      (pages[.properties] as? AccessorySidebarPropertiesPage)?
        .refresh(projectOverride: override, restricted: w.restrictedSidebar)
    case .tasks:
      (pages[.tasks] as? TaskSidebarTasks)?.refresh()
    case .schedule:
      session.anchor(w)
    }
  }

  private func ensurePage(_ page: SidebarPage, session: SidebarSession) {
    guard pages[page] == nil else { return }
    let view: NSView
    switch page {
    case .properties:
      view = AccessorySidebarPropertiesPage(w: w, session: session)
    case .tasks:
      view = TaskSidebarTasks(w: w, session: session)
    case .schedule:
      session.anchor(w)
      view = AccessorySidebarSchedulePage(w: w, session: session)
    }
    pages[page] = view
    view.isHidden = page != currentPage
    setPageActive(view, active && page == currentPage)
    track.addSubview(view)
    needsLayout = true
  }

  private func setPageActive(_ view: NSView, _ active: Bool) {
    guard let retained = view as? RetainedSurface else { return }
    if active { retained.activate() } else { retained.deactivate() }
  }

  private func setActive(_ active: Bool) {
    guard self.active != active else { return }
    self.active = active
    if !active { dismissPropertiesPresentations() }
    updatePageVisibility()
    if active {
      needsLayout = true
      applyRestingLayoutIfPossible()
      refresh()
    }
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { setActive(false) }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil { setActive(false) }
    else if !isHiddenOrHasHiddenAncestor { setActive(true) }
  }

  override func viewDidHide() {
    super.viewDidHide()
    setActive(false)
  }

  override func viewDidUnhide() {
    super.viewDidUnhide()
    if !isHiddenOrHasHiddenAncestor { setActive(true) }
  }

  private func dismissPropertiesPresentations() {
    (pages[.properties] as? AccessorySidebarPropertiesPage)?.dismissPresentations()
  }

  private func switchContext(to next: String) {
    dismissPropertiesPresentations()
    transitionRevision &+= 1
    if let activeContext {
      for view in pages.values {
        view.isHidden = true
        view.setAccessibilityHidden(true)
        setPageActive(view, false)
      }
      contextPages[activeContext] = pages
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    track.layer?.removeAnimation(forKey: Self.trackAnimationKey)
    track.layer?.transform = CATransform3DIdentity
    CATransaction.commit()
    activeContext = next
    pages = contextPages[next] ?? [:]
    contextOrder.removeAll { $0 == next }
    contextOrder.append(next)
    while contextOrder.count > 6 {
      let evicted = contextOrder.removeFirst()
      if evicted == next { continue }
      if let stale = contextPages.removeValue(forKey: evicted) {
        for view in stale.values { view.removeFromSuperview() }
      }
    }
  }

  private func updatePageVisibility(extra: Set<SidebarPage> = []) {
    for (page, view) in pages {
      let visible = page == currentPage || extra.contains(page)
      if view.isHidden != !visible {
        view.isHidden = !visible
        // A hidden page skips layout while inactive; its bounds may already
        // match after a resize, so mark the newly visible page explicitly.
        if visible { view.needsLayout = true }
      }
      view.setAccessibilityHidden(page != currentPage)
      setPageActive(view, active && visible)
    }
  }

  private func select(_ page: SidebarPage) {
    guard !w.restrictedSidebar || page == .properties else { return }
    guard !DragSessionCoordinator.shared.isDragging else { return }
    guard page != currentPage || interactiveProgress != 0 else { return }
    settle(to: page, animated: !reduceMotion)
  }

  private func swipeChanged(_ fraction: CGFloat, _ finished: Bool) {
    guard !w.restrictedSidebar, !DragSessionCoordinator.shared.isDragging else { return }
    let sign: CGFloat = isRTL ? -1 : 1
    let base = CGFloat(currentPage.rawValue)
    let session = w.accessory.session(in: w)
    let value = min(2, max(0, base + sign * fraction))
    if finished {
      let destination = SidebarPage(rawValue: Int(value.rounded())) ?? currentPage
      if destination != currentPage { settle(to: destination, animated: !reduceMotion) }
      else { snapBack() }
      return
    }
    guard !reduceMotion else { return }
    let width = clip.bounds.width
    guard width > 0 else { return }
    transitionRevision &+= 1
    if let lower = SidebarPage(rawValue: Int(floor(value))) { ensurePage(lower, session: session) }
    if let upper = SidebarPage(rawValue: Int(ceil(value))) { ensurePage(upper, session: session) }
    let low = max(0, Int(floor(value)))
    let high = min(2, Int(ceil(value)))
    var visible = Set<SidebarPage>()
    for index in low...high {
      if let page = SidebarPage(rawValue: index) { visible.insert(page) }
    }
    visible.remove(currentPage)
    updatePageVisibility(extra: visible)
    layoutPages()
    logicalPosition = value
    interactiveProgress = value - base
    let resting = -visualPosition(base) * width
    if abs(track.frame.origin.x - resting) > 0.01 {
      track.frame = CGRect(x: resting, y: 0, width: width * CGFloat(SidebarPage.allCases.count),
        height: clip.bounds.height)
    }
    let delta = -(visualPosition(value) - visualPosition(base)) * width
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    track.layer?.removeAnimation(forKey: Self.trackAnimationKey)
    track.layer?.transform = CATransform3DMakeTranslation(delta, 0, 0)
    CATransaction.commit()
    switcher.setProgress(value, animated: false)
  }

  private func snapBack() {
    let base = CGFloat(currentPage.rawValue)
    logicalPosition = base
    interactiveProgress = 0
    transitionRevision &+= 1
    let revision = transitionRevision
    let currentTx = track.layer?.presentation()?.transform.m41 ?? track.layer?.transform.m41 ?? 0
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    track.layer?.removeAnimation(forKey: Self.trackAnimationKey)
    track.layer?.transform = CATransform3DIdentity
    CATransaction.commit()
    if !reduceMotion, abs(currentTx) > 0.5 {
      let slide = CABasicAnimation(keyPath: "transform.translation.x")
      slide.fromValue = currentTx
      slide.toValue = 0
      slide.duration = 0.18
      slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.72, 0.22, 1)
      CATransaction.begin()
      CATransaction.setCompletionBlock { [weak self] in
        MainActor.assumeIsolated { self?.finishTransition(revision) }
      }
      track.layer?.add(slide, forKey: Self.trackAnimationKey)
      CATransaction.commit()
    } else {
      finishTransition(revision)
    }
    switcher.setSelection(currentPage, progress: base, animated: !reduceMotion)
  }

  private func settle(to destination: SidebarPage, animated: Bool) {
    guard !w.restrictedSidebar || destination == .properties else { return }
    guard !DragSessionCoordinator.shared.isDragging else { return }
    let session = w.accessory.session(in: w)
    let oldPage = currentPage
    ensurePage(destination, session: session)
    updatePageVisibility()
    guard bounds.width > 0 else {
      transitionRevision &+= 1
      currentPage = destination
      logicalPosition = CGFloat(destination.rawValue)
      interactiveProgress = 0
      updatePageVisibility()
      w.accessory.select(destination, in: w)
      switcher.setSelection(destination, progress: CGFloat(destination.rawValue), animated: false)
      return
    }
    layoutPages()
    let width = clip.bounds.width
    let currentTx = track.layer?.presentation()?.transform.m41 ?? track.layer?.transform.m41 ?? 0
    let currentOrigin = track.frame.minX + currentTx
    let targetOrigin = -visualPosition(CGFloat(destination.rawValue)) * width
    let targetLogical = CGFloat(destination.rawValue)
    let from = currentOrigin - targetOrigin
    if destination != .properties { dismissPropertiesPresentations() }
    currentPage = destination
    logicalPosition = targetLogical
    interactiveProgress = 0
    updatePageVisibility(extra: [oldPage])
    w.accessory.select(destination, in: w)
    transitionRevision &+= 1
    let revision = transitionRevision
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    track.frame.origin.x = targetOrigin
    track.layer?.removeAnimation(forKey: Self.trackAnimationKey)
    track.layer?.transform = CATransform3DIdentity
    CATransaction.commit()
    if animated, !reduceMotion, abs(from) > 0.5 {
      let slide = CABasicAnimation(keyPath: "transform.translation.x")
      slide.fromValue = from
      slide.toValue = 0
      slide.duration = 0.18
      slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.72, 0.22, 1)
      CATransaction.begin()
      CATransaction.setCompletionBlock { [weak self] in
        MainActor.assumeIsolated { self?.finishTransition(revision) }
      }
      track.layer?.add(slide, forKey: Self.trackAnimationKey)
      CATransaction.commit()
    } else {
      finishTransition(revision)
    }
    switcher.setSelection(destination, progress: targetLogical, animated: animated && !reduceMotion)
    refreshPage(destination, session: session)
    needsLayout = true
  }

  private func applyRestingLayoutIfPossible() {
    guard bounds.width > 0, bounds.height > 0 else { return }
    layoutTrackResting()
    layoutPages()
    // Page content lays out on the display pass. Forcing the active page's
    // subtree here made every navigation pay for sidebar table/calendar layout.
  }

  private func finishTransition(_ revision: Int) {
    guard transitionRevision == revision else { return }
    updatePageVisibility()
  }

  private func layoutPages() {
    let width = clip.bounds.width
    let height = clip.bounds.height
    guard width > 0, height > 0 else { return }
    for (page, view) in pages {
      let frame = CGRect(x: visualPosition(CGFloat(page.rawValue)) * width, y: 0, width: width, height: height)
      if view.frame != frame {
        view.frame = frame
        view.needsLayout = true
      }
    }
  }

  private func layoutTrackResting() {
    let width = clip.bounds.width
    let height = clip.bounds.height
    guard width > 0, height > 0 else { return }
    let restingOrigin = -visualPosition(CGFloat(currentPage.rawValue)) * width
    let target = CGRect(x: restingOrigin, y: 0, width: width * CGFloat(SidebarPage.allCases.count), height: height)
    let frameChanged = track.frame != target
    let settling = track.layer?.animation(forKey: Self.trackAnimationKey) != nil
    if frameChanged || (interactiveProgress == 0 && !settling) {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      track.frame = target
      if interactiveProgress == 0 {
        track.layer?.removeAnimation(forKey: Self.trackAnimationKey)
        track.layer?.transform = CATransform3DIdentity
      } else {
        let delta = -(visualPosition(logicalPosition) - visualPosition(CGFloat(currentPage.rawValue))) * width
        track.layer?.transform = CATransform3DMakeTranslation(delta, 0, 0)
      }
      CATransaction.commit()
    } else if interactiveProgress != 0 {
      let delta = -(visualPosition(logicalPosition) - visualPosition(CGFloat(currentPage.rawValue))) * width
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      track.layer?.transform = CATransform3DMakeTranslation(delta, 0, 0)
      CATransaction.commit()
    }
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
    switcher.needsDisplay = true
    switcher.needsLayout = true
  }

  override func layout() {
    super.layout()
    let switcherSize = CGSize(
      width: HaruMetrics.AccessorySidebar.segmentWidth * CGFloat(SidebarPage.allCases.count)
        + HaruMetrics.AccessorySidebar.switcherInset * 2,
      height: HaruMetrics.AccessorySidebar.segmentHeight + HaruMetrics.AccessorySidebar.switcherInset * 2)
    switcher.frame = chromeGeometry.frame(
      x: floor((bounds.width - switcherSize.width) / 2),
      width: switcherSize.width,
      height: switcherSize.height,
      in: self)
    let top = WindowChrome.barHeight
    clip.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    layoutTrackResting()
    layoutPages()
    swipe.frame = bounds
    AccessorySidebarProbe.record("switcher", switcher)
  }
}
