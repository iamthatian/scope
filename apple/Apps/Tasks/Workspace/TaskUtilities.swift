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

  func update(_ w: TaskList) {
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
    primary?.refresh()
    secondary?.refresh()
    if w.accessoryVisible { (accessory?.host as? TaskAccessorySidebar)?.refresh() }
    needsLayout = true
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

/// Retains native List, Board and Matrix renderers inside their pane. Inactive
/// views stay mounted for warm reuse but stop drawing, hit testing and
/// accessibility until the pane activates them again.
@MainActor final class PaneSurfaceHost: NSView {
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

final class TaskPane: DesktopSurface {
  let w: TaskList
  let rendererHost = PaneSurfaceHost()
  private let paneID = UUID()
  private let stripHost = NSView()
  private var surface: NSView?
  private var controller: NSViewController?
  private var identity = ""
  private var strip: TaskViewStrip?
  private var header: TaskPaneHeader?
  private var batch: BatchBar?
  private var focus: TaskFocusPresentation?
  private struct SurfaceEntry {
    let view: NSView
    let controller: NSViewController?
  }
  private var surfaceCache: [String: SurfaceEntry] = [:]
  private var surfaceOrder: [String] = []
  private static let surfaceCacheLimit = 8
  var currentSurface: NSView? { surface }
  var currentRenderer: NSView? { rendererHost.activeRenderer }

  init(_ w: TaskList) {
    self.w = w
    super.init()
    clipsToBounds = true
    addSubview(rendererHost)
    addSubview(stripHost)
  }
  required init?(coder: NSCoder) { nil }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { detach() }
    super.viewWillMove(toWindow: newWindow)
  }

  func detach() {
    releaseSurfaceCache()
    w.taskWindow?.remove(w, owner: paneID)
  }

  func releaseSurfaceCache() {
    for entry in surfaceCache.values {
      (entry.view as? RetainedSurface)?.deactivate()
      entry.view.removeFromSuperview()
    }
    surfaceCache.removeAll()
    surfaceOrder.removeAll()
  }

  private func cacheSurface(_ view: NSView, controller: NSViewController?, for key: String) {
    guard !key.isEmpty else { return }
    (view as? RetainedSurface)?.deactivate()
    view.isHidden = true
    view.setAccessibilityHidden(true)
    // Retained surfaces stay mounted so window attachment (calendar
    // connection, title fields, viewport binders) is not torn down and rebuilt
    // on every switch. Other surfaces detach to stop their model subscriptions.
    if !(view is RetainedSurface) {
      view.removeFromSuperview()
    }
    surfaceCache[key] = SurfaceEntry(view: view, controller: controller)
    surfaceOrder.removeAll { $0 == key }
    surfaceOrder.append(key)
    while surfaceOrder.count > Self.surfaceCacheLimit {
      let evicted = surfaceOrder.removeFirst()
      if let entry = surfaceCache.removeValue(forKey: evicted) {
        (entry.view as? RetainedSurface)?.deactivate()
        entry.view.removeFromSuperview()
      }
    }
  }

  private func makeSurface() -> NSView? {
    let detail = w.showsTaskDetail ? w.item(w.selected) : nil
    let habit = w.selectedHabit
    if let habit { return HabitDetail(w: w, record: habit) }
    if let detail { return TaskDetailView(w: w, row: detail) }
    if let root = w.graphFocus { return GraphSheet(w: w, focus: root, projection: .all) }
    if w.scope == .trash && w.group.isEmpty { return HaruTrashView(w: w) }
    if w.scope == .habits { return HabitTracker(w: w, count: bounds.width < 440 ? 1 : bounds.width < 680 ? 3 : 7) }
    if w.scope == .habitHistory { return HabitHistory(w: w) }
    if w.scope == .sessionHistory { return SessionHistory(w: w) }
    guard !w.isHistory && w.scope != .trash else { return nil }
    switch w.paneLayout {
    case .calendar: return CalendarPanel(w: w, calendar: w.workspaceCalendar)
    case .projects: return ProjectPortfolio(w: w)
    case .overview:
      return w.currentProject.map { ProjectOverviewCanvas(w: w, project: $0) }
    case .timeline, .graph:
      guard let mode = w.paneLayout.reviewMode else { return nil }
      let review = TaskReview(w: w, mode: mode) { [weak w] in w?.selected = $0.id }
      controller = review
      return review.view
    default: return nil
    }
  }

  private func computedHeaderFrame() -> CGRect? {
    guard let window, bounds.width > 0 else { return nil }
    let paneOrigin = convert(bounds, to: nil).minX
    let padding = w.sourceLibrary == nil
      ? TaskHeaderLayout(windowWidth: window.frame.width).padding(at: paneOrigin) : 0
    return CGRect(x: padding + 16, y: 0, width: max(0, bounds.width - padding - 32), height: 44)
  }

  func refresh() {
    if w.selecting && (w.searchActive || w.editingRowID != nil) { w.endSelection() }
    let detail = w.showsTaskDetail ? w.item(w.selected) : nil
    let habit = w.selectedHabit
    let key = [w.viewKey, w.paneLayout.rawValue, w.scope.rawValue, w.graphFocus?.uuidString,
      detail?.id.uuidString, habit?.id].compactMap { $0 }.joined(separator: "|")
    var surfaceChanged = false
    if identity != key {
      let previousIdentity = identity
      if let old = surface {
        cacheSurface(old, controller: controller, for: previousIdentity)
      }
      identity = key
      surfaceChanged = true
      controller = nil
      if let cached = surfaceCache.removeValue(forKey: key) {
        surfaceOrder.removeAll { $0 == key }
        surface = cached.view
        controller = cached.controller
      } else {
        surface = makeSurface()
      }
      if let surface {
        if surface.superview !== self {
          addSubview(surface, positioned: .below, relativeTo: nil)
        }
        surface.isHidden = false
        surface.setAccessibilityHidden(false)
        (surface as? RetainedSurface)?.activate()
        (surface as? TaskDetailView)?.refresh()
      }
    }
    if !surfaceChanged { (surface as? TaskDetailView)?.refresh() }
    let needsHeader = !w.usesCollectionToolbar || detail != nil || habit != nil
    let wasHeaderHidden = header?.isHidden ?? true
    if needsHeader && header == nil { header = TaskPaneHeader(w); addSubview(header!) }
    header?.isHidden = !needsHeader
    if needsHeader {
      if let frame = computedHeaderFrame(), header?.frame != frame { header?.frame = frame }
      header?.update()
      // Header layout settles in the display pass. Forcing layoutSubtree on
      // first reveal charged navigation for the breadcrumb/pill measurement.
      if wasHeaderHidden { header?.needsLayout = true }
    }
    let needsStrip = w.canUseViews && w.graphFocus == nil && detail == nil && habit == nil
    if needsStrip && strip == nil {
      // Toggle visibility on a plain host. TaskViewStrip rebuilds its pills in
      // isHidden.didSet, which made every Projects→Calendar transition pay for
      // rebuilding and unhiding the strip during the workspace commit.
      let view = TaskViewStrip(w: w)
      view.autoresizingMask = [.width, .height]
      view.frame = stripHost.bounds
      stripHost.addSubview(view)
      strip = view
    }
    stripHost.isHidden = !needsStrip
    if surfaceChanged, let surface, bounds.width > 0 {
      let top: CGFloat = needsStrip ? 76 : 44
      surface.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    }
    let selecting = w.selecting && !w.selection.isEmpty && w.scope != .trash
    if selecting && batch == nil { batch = BatchBar(w: w); addSubview(batch!) }
    batch?.isHidden = !selecting
    if w.focusRequest != nil && w.focusRequest != .manageActiveSession && focus == nil {
      focus = TaskFocusPresentation(w, in: self) { [weak self] in self?.focus = nil }
    }
    if let desktop = w.taskWindow {
      if w.sourceLibrary == nil { desktop.primaryDetail = surface as? TaskDetailView }
      else { desktop.secondaryDetail = surface as? TaskDetailView }
    }
    needsLayout = true
  }

  override func layout() {
    #if HARU_BENCH
      WorkspaceTransitionMetrics.paneLayouts += 1
    #endif
    super.layout()
    guard window != nil, let desktop = w.taskWindow else { return }
    let rect = convert(bounds, to: desktop)
    if rendererHost.frame != bounds { rendererHost.frame = bounds }
    if w.sourceLibrary == nil { desktop.leftHost = self } else { desktop.rightHost = self }
    if w.sourceLibrary == nil { desktop.primaryDetail = surface as? TaskDetailView } else { desktop.secondaryDetail = surface as? TaskDetailView }
    desktop.place(w, in: rect, owner: paneID, taskPane: self)
    if let frame = computedHeaderFrame(), header?.frame != frame { header?.frame = frame }
    stripHost.frame = CGRect(x: 16, y: 44, width: max(0, bounds.width - 32), height: 32)
    if let strip, strip.frame != stripHost.bounds { strip.frame = stripHost.bounds }
    let top: CGFloat = stripHost.isHidden ? 44 : 76
    surface?.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    let width = min(bounds.width - 32, 440)
    batch?.frame = CGRect(x: (bounds.width - width) / 2, y: bounds.height - 60, width: width, height: 44)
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
  }

  func handle(_ event: NSEvent) -> Bool {
    guard w.ownsKeyboard, w.panel == nil, w.paletteMode == nil, !w.searchActive,
      !(window?.firstResponder is NSTextView), !title.editing else { return false }
    return w.handleKey(event)
  }
}
