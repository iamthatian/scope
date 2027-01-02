import AppKit
import Combine

/// Width-dependent geometry contract for sections placed inside
/// `TaskDetailView`'s manually framed document column.
@MainActor protocol TaskDetailSection: AnyObject {
  var hasVisibleContent: Bool { get }
  func preferredHeight(for width: CGFloat) -> CGFloat
}

/// Manual-layout document surface that bubbles child invalidations to the
/// task detail container, which owns section placement and scroll extent.
private final class TaskDetailDocument: DesktopSurface {
  var onNeedsLayout: (() -> Void)?
  override var needsLayout: Bool {
    get { super.needsLayout }
    set {
      super.needsLayout = newValue
      if newValue { onNeedsLayout?() }
    }
  }
}

/// Keeps the native scroller at the pane edge while restricting the document's
/// interactive clip viewport to the main column ahead of the pinned inspector.
private final class TaskDetailScrollView: NSScrollView {
  var viewportWidth: CGFloat = 0

  override func tile() {
    super.tile()
    guard viewportWidth > 0 else { return }
    var frame = contentView.frame
    let width = max(0, min(frame.width, viewportWidth - frame.minX))
    if abs(frame.width - width) > 0.5 {
      frame.size.width = width
      contentView.frame = frame
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard viewportWidth > 0, let superview else { return super.hitTest(point) }
    let local = convert(point, from: superview)
    if local.x <= viewportWidth { return super.hitTest(point) }
    if let scroller = verticalScroller, !scroller.isHidden, scroller.frame.contains(local) {
      return super.hitTest(point)
    }
    return nil
  }
}

final class TaskWorkspace: DesktopSurface {
  private var primary: TaskPane?
  private(set) var secondary: TaskPane?
  private var accessory: TaskSidebarHost?
  private let divider = TaskDivider()
  private let accessoryBacking = DesktopSurface(HaruColors.surfaceSidebar)
  private var accessoryWidth: CGFloat = UserDefaults.standard.object(forKey: "TaskAccessoryWidth") as? Double ?? HaruMetrics.inspectorWidth

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { accessory?.cancelSlide() }
    super.viewWillMove(toWindow: newWindow)
  }

  func update(_ w: TaskList, invalidated invalidation: WorkspaceInvalidation = .all) {
    w.taskWindow?.workspaceView = self
    if primary == nil {
      let pane = TaskPane(w)
      primary = pane
      addSubview(accessoryBacking, positioned: .below, relativeTo: nil)
      addSubview(pane)
      let sidebar = TaskSidebarHost(TaskAccessorySidebar(w))
      accessory = sidebar
      addSubview(sidebar)
      addSubview(divider)
      divider.resize = { [weak self] value in
        guard let self else { return }
        self.accessory?.cancelSlide()
        if w.secondPane != nil { w.splitRatio = min(1, max(0, value / max(1, self.bounds.width))) }
        else {
          let limits = HaruMetrics.inspectorLimits
          self.accessoryWidth = min(limits.upperBound, max(limits.lowerBound, self.bounds.width - value))
          UserDefaults.standard.set(self.accessoryWidth, forKey: "TaskAccessoryWidth")
        }
        self.needsLayout = true
      }
    }
    if secondary?.w !== w.secondPane {
      secondary?.detach()
      secondary?.removeFromSuperview()
      secondary = w.secondPane.map(TaskPane.init)
      if let secondary { addSubview(secondary, positioned: .below, relativeTo: divider) }
    }
    if let desktop = w.taskWindow { applyChromeGeometry(desktop.chromeGeometry) }
    primary?.refresh(invalidation)
    secondary?.refresh(invalidation)
    if w.accessoryVisible { (accessory?.host as? TaskAccessorySidebar)?.refresh() }
    needsLayout = true
  }

  var paneViews: [TaskPane] { [primary, secondary].compactMap { $0 } }
  func pane(for w: TaskList) -> TaskPane? { paneViews.first { $0.w === w } }

  /// Applies a route-preserving invalidation after layout and refreshes the
  /// shared contextual sidebar when its owning page is visible.
  func applyCommit(_ invalidation: WorkspaceInvalidation, for w: TaskList) {
    for pane in paneViews where pane.w === w || (w.sourceLibrary == nil && pane.w === w.secondPane) {
      pane.commit(invalidation)
    }
  }

  /// Forwards the window's shared header axis to every pane navigation bar and
  /// the contextual sidebar so all controls align to the native traffic lights.
  func applyChromeGeometry(_ geometry: WindowChromeGeometry) {
    for pane in paneViews { pane.applyChromeGeometry(geometry) }
    (accessory?.host as? TaskAccessorySidebar)?.chromeGeometry = geometry
  }

  /// Window-scoped appearance changes (theme, privacy lock) apply to every
  /// pane immediately and show/hide native renderers accordingly.
  func applyAppearance(_ invalidation: WorkspaceInvalidation = [.appearance]) {
    for pane in paneViews {
      pane.refresh(invalidation)
      pane.commit(invalidation)
    }
    needsLayout = true
  }

  func releaseCaches() {
    for pane in paneViews {
      pane.pageHost.discardInactive()
      pane.w.releaseLayoutCaches()
    }
  }

  override func layout() {
    super.layout()
    guard let primary, let accessory else { return }
    if NSApp.currentEvent?.type != .leftMouseDragged,
      let saved = UserDefaults.standard.object(forKey: "TaskAccessoryWidth") as? Double
    {
      accessoryWidth = saved
    }
    let w = primary.w, width = bounds.width, height = bounds.height
    var reattachingAccessory = false
    if w.showsTaskDetail {
      if accessory.superview != nil { accessory.removeFromSuperview() }
    } else if accessory.superview == nil {
      reattachingAccessory = true
      addSubview(accessory, positioned: .below, relativeTo: divider)
      (accessory.host as? TaskAccessorySidebar)?.refresh()
    }
    let extent = min(accessoryWidth, max(HaruMetrics.inspectorLimits.lowerBound, width - 365))
    let accessoryFrame = CGRect(x: width - extent, y: 0, width: extent, height: height)
    if accessory.frame != accessoryFrame { accessory.frame = accessoryFrame }
    accessory.setVisible(
      w.accessoryVisible, offset: extent,
      reduceMotion: reattachingAccessory || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    // Programmatic show/hide uses endpoint geometry. The sidebar's layer
    // slides over the already-settled content, so list, detail and native
    // renderer layout never run on intermediate widths. Only a live divider
    // drag changes geometry continuously.
    let visibleExtent: CGFloat = secondary == nil && !w.showsTaskDetail && w.accessoryVisible ? extent : 0
    if accessory.superview != nil, secondary == nil, !w.showsTaskDetail {
      if accessoryBacking.superview == nil {
        addSubview(accessoryBacking, positioned: .below, relativeTo: primary)
      }
      if accessoryBacking.frame != accessoryFrame { accessoryBacking.frame = accessoryFrame }
      accessoryBacking.isHidden = !w.accessoryVisible && !accessory.isAnimatingSlide
    } else {
      accessoryBacking.isHidden = true
    }
    let dividerX = secondary == nil ? width - visibleExtent
      : max(320, min(width - 320, width * w.splitRatio))
    let primaryFrame = CGRect(x: 0, y: 0, width: dividerX, height: height)
    if primary.frame != primaryFrame {
      primary.frame = primaryFrame
      primary.needsLayout = true
    }
    if let secondary {
      let secondaryFrame = CGRect(x: dividerX + 1, y: 0, width: max(0, width - dividerX - 1), height: height)
      if secondary.frame != secondaryFrame {
        secondary.frame = secondaryFrame
        secondary.needsLayout = true
      }
    }
    divider.isHidden = secondary == nil && visibleExtent <= 0.5
    let dividerFrame = CGRect(x: dividerX - 3, y: 0, width: 7, height: height)
    if divider.frame != dividerFrame { divider.frame = dividerFrame }
  }
}
final class TaskDivider: NSView {
  var resize: ((CGFloat) -> Void)?
  override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
  override func mouseDragged(with event: NSEvent) {
    guard !DragSessionCoordinator.shared.isDragging, let superview else { return }
    resize?(superview.convert(event.locationInWindow, from: nil).x)
  }
  override func draw(_ dirtyRect: NSRect) {
    HaruColors.divider.setFill()
    NSRect(x: 3, y: 0, width: 1, height: bounds.height).fill()
  }
}
final class TaskPane: DesktopSurface {
  let w: TaskList
  let navigationBar: PaneNavigationBar
  let pageHost: TaskPageHost
  private let stripHost = NSView()
  private var strip: TaskViewStrip?
  private var batch: BatchBar?
  private var focus: TaskFocusPresentation?
  private var lastRoute: TaskPageRoute?
  private var lastChrome: PaneChromeState?

  init(_ w: TaskList) {
    self.w = w
    let owner = w.sourceLibrary as? TaskList ?? w
    navigationBar = PaneNavigationBar(w: w, owner: owner)
    pageHost = TaskPageHost(w: w)
    super.init()
    clipsToBounds = true
    addSubview(pageHost)
    stripHost.isHidden = true
    addSubview(stripHost)
    addSubview(navigationBar)
  }
  required init?(coder: NSCoder) { nil }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { detach() }
    super.viewWillMove(toWindow: newWindow)
  }

  /// Tears down pane-owned pages and presenter state when the pane leaves its
  /// window. Renderer and retained-surface caches are released here, not on
  /// page change.
  func detach() {
    navigationBar.dismissConfiguration(.paneClosed)
    pageHost.releaseAll()
    strip?.removeFromSuperview()
    strip = nil
    focus = nil
    batch = nil
    lastRoute = nil
    lastChrome = nil
  }

  var currentSurface: NSView? { pageHost.currentSurface }
  var currentRenderer: NSView? { pageHost.activeCollectionRenderer }
  var rendererHost: PaneSurfaceHost { pageHost.collectionPage.rendererHost }
  var currentRoute: TaskPageRoute? { pageHost.activeRoute }
  var currentDetail: TaskDetailView? { pageHost.activeDetailView }
  var chromeState: PaneChromeState? { lastChrome }

  func refresh(_ invalidation: WorkspaceInvalidation = .all) {
    if w.selecting && (w.searchActive || w.editingRowID != nil) { w.endSelection() }
    let route = w.resolvedPageRoute
    let chrome = w.paneChromeState(for: route)
    let routeChanged = route != lastRoute
    let chromeChanged = routeChanged || chrome != lastChrome
    lastRoute = route
    lastChrome = chrome
    let needsStrip = chrome.capabilities.showsViewStrip
    if needsStrip && strip == nil {
      // Toggle visibility on a plain host. TaskViewStrip rebuilds its pills in
      // isHidden.didSet, which made every destination switch pay for rebuilding
      // the strip during the workspace commit.
      let view = TaskViewStrip(w: w)
      view.autoresizingMask = [.width, .height]
      view.frame = stripHost.bounds
      stripHost.addSubview(view)
      strip = view
    }
    stripHost.isHidden = !needsStrip
    if needsStrip, let strip, strip.frame != stripHost.bounds, !stripHost.bounds.isEmpty {
      strip.frame = stripHost.bounds
    }
    pageHost.prepare(route: route, invalidated: invalidation)
    updateBatchBar()
    if w.focusRequest != nil && w.focusRequest != .manageActiveSession && focus == nil {
      focus = TaskFocusPresentation(w, in: self) { [weak self] in self?.focus = nil }
    }
    applyGeometry()
    if chromeChanged || invalidation.contains(.route) || invalidation.contains(.chrome) {
      navigationBar.apply(chrome)
      navigationBar.layout()
    }
    needsLayout = true
  }

  /// Applied after layout has settled so native renderer swaps and selection
  /// refreshes see the final pane size.
  func commit(_ invalidation: WorkspaceInvalidation) {
    let route = lastRoute ?? w.resolvedPageRoute
    pageHost.commit(route: route, invalidated: invalidation)
    applyGeometry()
  }

  /// Route-preserving invalidation used for selection, inspector and pointer
  /// updates. Chrome and page ownership are left untouched.
  func apply(_ invalidation: WorkspaceInvalidation) {
    if invalidation.intersects([
      .route, .chrome, .navigation, .navigationSelection, .taskRows, .presentation, .appearance, .geometry,
    ]) {
      refresh(invalidation)
    } else if invalidation.contains(.selection) {
      updateBatchBar()
      pageHost.apply(invalidation)
      needsLayout = true
    } else {
      pageHost.apply(invalidation)
    }
  }

  override func layout() {
    #if HARU_BENCH
      WorkspaceTransitionMetrics.paneLayouts += 1
    #endif
    super.layout()
    applyGeometry()
  }

  func applyChromeGeometry(_ geometry: WindowChromeGeometry) {
    if navigationBar.chromeGeometry != geometry {
      navigationBar.chromeGeometry = geometry
    }
  }

  private func updateBatchBar() {
    let selecting = w.selecting && !w.selection.isEmpty && w.scope != .trash
    if selecting && batch == nil {
      batch = BatchBar(w: w)
      addSubview(batch!)
    }
    batch?.isHidden = !selecting
  }

  private func layoutEnvironment() -> PaneLayoutEnvironment {
    let originX = convert(CGPoint.zero, to: nil).x
    let width = window?.contentView?.bounds.width ?? window?.frame.width ?? bounds.width
    return PaneLayoutEnvironment(
      windowWidth: width, paneOriginX: originX, isPrimaryPane: w.sourceLibrary == nil)
  }

  private func applyGeometry() {
    guard bounds.width > 0, bounds.height > 0 else { return }
    let chrome = lastChrome ?? w.paneChromeState(for: w.resolvedPageRoute)
    let environment = layoutEnvironment()
    let geometry = PaneLayout.resolve(bounds: bounds, chrome: chrome, environment: environment)
    let inset = PaneLayout.leadingInset(for: environment)
    if navigationBar.leadingInset != inset {
      navigationBar.leadingInset = inset
      navigationBar.needsLayout = true
    }
    if navigationBar.frame != geometry.navigation {
      navigationBar.frame = geometry.navigation
      navigationBar.needsLayout = true
    }
    if let frame = geometry.viewStrip {
      if stripHost.frame != frame { stripHost.frame = frame }
      if let strip, strip.frame != stripHost.bounds, !stripHost.bounds.isEmpty {
        strip.frame = stripHost.bounds
      }
    }
    if pageHost.frame != geometry.content {
      pageHost.frame = geometry.content
    }
    pageHost.layoutPages()
    if let batch {
      let width = min(bounds.width - 32, 440)
      let frame = CGRect(x: (bounds.width - width) / 2, y: bounds.height - 60, width: width, height: 44)
      if batch.frame != frame { batch.frame = frame }
    }
  }

  func focusAnchor(for id: UUID) -> CGPoint? {
    pageHost.collectionPage.focusAnchor(for: id, in: self)
  }

  func handleKey(_ event: NSEvent) -> Bool {
    if let detail = pageHost.activeDetailView, detail.window != nil {
      return detail.handle(event)
    }
    guard w.ownsKeyboard, w.panel == nil, w.editingRowID == nil, !w.searchActive else { return false }
    if [36, 48, 49].contains(event.keyCode),
      window?.firstResponder is AppKitTaskCell || window?.firstResponder is NSButton
    {
      return false
    }
    if navigationBar.handleKey(event) { return true }
    return pageHost.collectionPage.mode == .list && w.handleKey(event)
  }
}

final class TaskDetailView: DesktopSurface, RetainedSurface {
  private let w: TaskList
  private let id: UUID
  private var active = true
  private let scroll = TaskDetailScrollView()
  private let document = TaskDetailDocument()
  private let find = DocumentFindSession()
  private let title: TaskTitleField
  private var inspector: TaskPropertiesInspector?
  private let notice: NSView
  private let editor: TaskDetails
  private let subtasks: TaskSubtasksSection
  private let comments: TaskCommentsSection
  private var completion: TaskCompletionButton
  private let details = BoardButton("Properties", symbol: "info.circle") {}
  private var popover: NSPopover?
  private let propertiesPresentation = WindowPopoverHandle(peerID: "taskDetail.properties")
  private var observation: AnyCancellable?
  private var titleChange: AnyCancellable?
  private var modelChange: AnyCancellable?
  private var layoutScheduled = false
  private var previous: Todo
  var pendingRestorationOffset: CGFloat?
  var readingOffset: CGFloat { scroll.contentView.bounds.origin.y }

  init(w: TaskList, row: Todo) {
    self.w = w
    id = row.id
    previous = row
    let title = TaskTitleField(w: w, row: row)
    self.title = title
    notice = DocumentRecoveryNotice(library: w, id: row.id)
    completion = TaskCompletionButton(w: w, row: row, size: HaruMetrics.TaskDetail.completionIconSize)
    editor = TaskDetails(w: w, row: row, query: w.query, focusTitle: { [weak title] in
      if let title { title.window?.makeFirstResponder(title.field) }
    }, findSession: find)
    subtasks = TaskSubtasksSection(w: w, row: row) { [weak w] row in w?.highlighted = nil; w?.selected = row.id }
    comments = TaskCommentsSection(w: w, row: row)
    super.init(HaruColors.surfaceBase)
    w.prepareTitleEditing()
    clipsToBounds = true
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    scroll.documentView = document
    addSubview(scroll)
    [notice, completion, title, editor, subtasks, comments, details].forEach { document.addSubview($0) }
    document.onNeedsLayout = { [weak self] in self?.scheduleLayout() }
    details.click = { [weak self] in self?.toggleProperties() }
    editor.onPreferredSizeChanged = { [weak self] in self?.scheduleLayout() }
    observation = find.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.scheduleLayout()
    }
    titleChange = NotificationCenter.default
      .publisher(for: NSControl.textDidChangeNotification)
      .merge(with: NotificationCenter.default.publisher(for: NSText.didChangeNotification))
      .sink { [weak self] note in
        guard let self else { return }
        let object = note.object as AnyObject?
        guard object === self.title.field || object === self.title.field.currentEditor() else { return }
        self.scheduleLayout()
      }
    modelChange = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.refresh()
    }
    refresh()
  }
  required init?(coder: NSCoder) { nil }

  func activate() {
    guard !active else { return }
    active = true
    refresh()
    needsLayout = true
  }

  func deactivate() {
    guard active else { return }
    active = false
    closePropertiesPopover()
  }

  func refresh() {
    guard active, let row = w.item(id) else { return }
    var layoutDirty = false
    if row.completed != previous.completed || row.canceled != previous.canceled || w.stage(row).id != w.stage(previous).id {
      completion.removeFromSuperview()
      completion = TaskCompletionButton(w: w, row: row, size: HaruMetrics.TaskDetail.completionIconSize)
      document.addSubview(completion)
      layoutDirty = true
    }
    if !title.editing && previous.title != row.title {
      title.field.stringValue = row.title
      layoutDirty = true
    }
    let readOnly = row.trashed || w.isReadOnly(id)
    if title.field.isEnabled == readOnly { title.field.isEnabled = !readOnly }
    if find.canReplace == readOnly { find.canReplace = !readOnly }
    if row.trashed != previous.trashed { layoutDirty = true }
    previous = row
    if layoutDirty { needsLayout = true }
  }

  override func viewWillMove(toWindow next: NSWindow?) {
    if next == nil {
      title.onEditingEnded?()
      closePropertiesPopover()
    }
    super.viewWillMove(toWindow: next)
  }

  private func scheduleLayout() {
    guard active, !layoutScheduled else { return }
    layoutScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.layoutScheduled = false
      self.needsLayout = true
    }
  }

  private func closePropertiesPopover() {
    propertiesPresentation.close()
    popover?.contentViewController = nil
    popover = nil
  }

  private func propertiesInspector() -> TaskPropertiesInspector {
    if let inspector { return inspector }
    let created = TaskPropertiesInspector(w: w, row: w.item(id) ?? previous)
    inspector = created
    return created
  }

  private func toggleProperties() {
    guard TaskDetailLayout.resolve(availableWidth: bounds.width).compact else { return }
    if let popover, popover.isShown {
      popover.performClose(nil)
      return
    }
    closePropertiesPopover()
    let inspector = propertiesInspector()
    if inspector.view.superview === self { inspector.view.removeFromSuperview() }
    let popup = NSPopover()
    popover = popup
    popup.behavior = .transient
    inspector.view.isHidden = false
    let preferred = inspector.preferredContentSize
    popup.contentViewController = inspector
    popup.contentSize =
      preferred.width > 0 && preferred.height > 0
      ? preferred
      : CGSize(width: HaruMetrics.TaskDetail.columnWidth, height: 420)
    if let window {
      propertiesPresentation.track(popup, in: window) { [weak self, weak popup] in
        guard let self, let popup, self.popover === popup else { return }
        self.popover = nil
      }
    }
    popup.show(relativeTo: details.bounds, of: details, preferredEdge: .maxY)
  }

  private func measureTitle(width: CGFloat) -> CGFloat {
    let width = max(1, width)
    if title.frame.width != width { title.frame.size.width = width }
    return max(HaruMetrics.TaskDetail.minimumTitleHeight, ceil(title.intrinsicContentSize.height))
  }

  private func measuredHeight(of view: NSView, width: CGFloat) -> CGFloat {
    guard !view.isHidden else { return 0 }
    let width = max(1, width)
    if view.frame.width != width { view.frame.size.width = width }
    view.layoutSubtreeIfNeeded()
    return ceil(max(0, view.fittingSize.height))
  }

  private func sectionMetrics(of view: NSView, width: CGFloat) -> (visible: Bool, height: CGFloat) {
    if let section = view as? TaskDetailSection {
      let visible = section.hasVisibleContent
      return (visible, visible ? max(0, ceil(section.preferredHeight(for: width))) : 0)
    }
    let height = measuredHeight(of: view, width: width)
    return (height > 0, height)
  }

  private func editorLeadingInset() -> CGFloat {
    func findTextView(_ view: NSView) -> NSTextView? {
      if let text = view as? NSTextView { return text }
      for child in view.subviews {
        if let text = findTextView(child) { return text }
      }
      return nil
    }
    guard let text = findTextView(editor) else { return 0 }
    return text.textContainerInset.width + (text.textContainer?.lineFragmentPadding ?? 0)
  }

  override func layout() {
    super.layout()
    typealias Metrics = HaruMetrics.TaskDetail
    let geometry = TaskDetailLayout.resolve(availableWidth: bounds.width)
    scroll.frame = bounds
    scroll.viewportWidth = bounds.width
    scroll.tile()

    let width = geometry.contentWidth
    let x = geometry.contentLeading
    var y = geometry.topPadding

    // Recovery notice, if present.
    if notice.isHidden {
      notice.frame = .zero
    } else {
      let height = measuredHeight(of: notice, width: width)
      if height > 0 {
        notice.frame = CGRect(x: x, y: y, width: width, height: height)
        y += height + Metrics.noticeToTitle
      } else {
        notice.frame = .zero
      }
    }

    // Title and completion share the first line; hiding completion keeps the
    // content anchor fixed.
    let titleTop = y
    let titleHeight = measureTitle(width: width)
    title.frame = CGRect(x: x, y: titleTop, width: width, height: titleHeight)
    completion.isHidden = previous.trashed
    if completion.isHidden {
      completion.frame = .zero
    } else {
      let slot = Metrics.completionSlotWidth
      let firstLine = max(slot, ceil(title.size * 1.2))
      let completionTop = titleTop + max(0, (firstLine - slot) / 2)
      completion.frame = CGRect(x: geometry.pageLeading, y: completionTop, width: slot, height: slot)
    }
    y += titleHeight + Metrics.titleToDescription

    // Compact properties trigger sits between title and description.
    if geometry.compact {
      details.frame = CGRect(x: x, y: y, width: min(125, width), height: 26)
      y += 26 + 8
    }

    // Description editor owns its measurement; pull its left inset into the
    // title gutter so description text aligns flush with the title.
    let inset = min(x, editorLeadingInset())
    let editorWidth = width + inset
    let editorHeight = editor.preferredHeight(for: editorWidth)
    editor.frame = CGRect(x: x - inset, y: y, width: editorWidth, height: editorHeight)
    y += editorHeight

    // Subtasks section.
    let subtasksMetrics = sectionMetrics(of: subtasks, width: width)
    if subtasksMetrics.visible {
      y += Metrics.descriptionToSubtasks
      subtasks.frame = CGRect(x: x, y: y, width: width, height: subtasksMetrics.height)
      y += subtasksMetrics.height
    } else {
      subtasks.frame = CGRect(x: x, y: y, width: width, height: 0)
    }

    // Comments section.
    let commentsMetrics = sectionMetrics(of: comments, width: width)
    if commentsMetrics.visible {
      y += Metrics.subtasksToComments
      comments.frame = CGRect(x: x, y: y, width: width, height: commentsMetrics.height)
      y += commentsMetrics.height
    } else {
      comments.frame = CGRect(x: x, y: y, width: width, height: 0)
    }

    var totalHeight = y + Metrics.bottomPadding
    if geometry.compact {
      details.isHidden = false
      if let inspector, inspector.view.superview === document || inspector.view.superview === self {
        closePropertiesPopover()
        inspector.view.removeFromSuperview()
      }
    } else {
      details.isHidden = true
      if popover != nil { closePropertiesPopover() }
      let inspector = propertiesInspector()
      if inspector.view.superview !== document {
        inspector.view.removeFromSuperview()
        document.addSubview(inspector.view)
      }
      inspector.view.isHidden = false
      let inspectorHeight = max(
        max(0, bounds.height - titleTop),
        ceil(inspector.form.fittingSize.height) + 24)
      inspector.view.frame = CGRect(
        x: geometry.inspectorLeading,
        y: titleTop,
        width: geometry.inspectorWidth,
        height: inspectorHeight)
      totalHeight = max(totalHeight, titleTop + inspectorHeight + Metrics.bottomPadding)
    }

    let documentWidth = max(1, scroll.contentSize.width)
    document.frame = CGRect(
      x: 0, y: 0,
      width: documentWidth,
      height: totalHeight)
    if let offset = pendingRestorationOffset {
      pendingRestorationOffset = nil
      let maxY = max(0, document.frame.height - scroll.contentSize.height)
      let y = max(0, min(offset, maxY))
      scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
      scroll.reflectScrolledClipView(scroll.contentView)
    }
  }

  func handle(_ event: NSEvent) -> Bool {
    guard w.ownsKeyboard, w.panel == nil, w.paletteMode == nil, !w.searchActive,
      !(window?.firstResponder is NSTextView), !title.editing else { return false }
    return w.handleKey(event)
  }
}
