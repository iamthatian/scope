import AppKit
import Combine

final class TaskWorkspace: DesktopSurface {
  private var primary: TaskPane?
  private(set) var secondary: TaskPane?
  private var accessory: TaskSidebarHost?
  private let divider = TaskDivider()
  private var accessoryWidth: CGFloat = UserDefaults.standard.object(forKey: "TaskAccessoryWidth") as? Double ?? HaruMetrics.inspectorWidth

  func update(_ w: TaskList) {
    if primary == nil {
      let pane = TaskPane(w)
      primary = pane
      addSubview(pane)
      let sidebar = TaskSidebarHost(TaskAccessorySidebar(w))
      accessory = sidebar
      addSubview(sidebar)
      addSubview(divider)
      divider.resize = { [weak self] value in
        guard let self else { return }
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
    let w = primary.w, width = bounds.width, height = bounds.height
    let extent = min(accessoryWidth, max(HaruMetrics.inspectorLimits.lowerBound, width - 365))
    let dividerX = secondary == nil ? width - (w.accessoryVisible ? extent : 0)
      : max(320, min(width - 320, width * w.splitRatio))
    primary.frame = CGRect(x: 0, y: 0, width: dividerX, height: height)
    primary.needsLayout = true
    secondary?.frame = CGRect(x: dividerX + 1, y: 0, width: max(0, width - dividerX - 1), height: height)
    secondary?.needsLayout = true
    accessory.frame = CGRect(x: width - extent, y: 0, width: extent, height: height)
    accessory.setVisible(w.accessoryVisible, offset: extent, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    divider.isHidden = secondary == nil && !w.accessoryVisible
    divider.frame = CGRect(x: dividerX - 3, y: 0, width: 7, height: height)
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
  private let paneID = UUID()
  private var surface: NSView?
  private var controller: NSViewController?
  private var identity = ""
  private var strip: TaskViewStrip?
  private var header: TaskPaneHeader?
  private var batch: BatchBar?
  private var focus: TaskFocusPresentation?
  init(_ w: TaskList) {
    self.w = w
    super.init()
    clipsToBounds = true
  }
  required init?(coder: NSCoder) { nil }

  func detach() { w.taskWindow?.remove(w, owner: paneID) }

  func refresh() {
    if w.selecting && (w.searchActive || w.editingRowID != nil) { w.endSelection() }
    let detail = w.showsTaskDetail ? w.item(w.selected) : nil
    let habit = w.selectedHabit
    let key = [w.viewKey, w.paneLayout.rawValue, w.scope.rawValue, w.graphFocus?.uuidString,
      detail?.id.uuidString, habit?.id].compactMap { $0 }.joined(separator: "|")
    if identity != key {
      identity = key
      surface?.removeFromSuperview()
      controller = nil
      surface = nil
      if let habit { surface = HabitDetail(w: w, record: habit) }
      else if let detail { surface = TaskDetailView(w: w, row: detail) }
      else if let root = w.graphFocus { surface = GraphSheet(w: w, focus: root, projection: .all) }
      else if w.scope == .trash && w.group.isEmpty { surface = HaruTrashView(w: w) }
      else if w.scope == .habits { surface = HabitTracker(w: w, count: bounds.width < 440 ? 1 : bounds.width < 680 ? 3 : 7) }
      else if w.scope == .habitHistory { surface = HabitHistory(w: w) }
      else if w.scope == .sessionHistory { surface = SessionHistory(w: w) }
      else if !w.isHistory && w.scope != .trash {
        switch w.paneLayout {
        case .calendar: surface = CalendarPanel(w: w, calendar: w.workspaceCalendar)
        case .projects: surface = ProjectPortfolio(w: w)
        case .overview:
          if let project = w.currentProject { surface = ProjectOverviewCanvas(w: w, project: project) }
        case .timeline, .graph:
          if let mode = w.paneLayout.reviewMode {
            controller = TaskReview(w: w, mode: mode) { [weak w] in w?.selected = $0.id }
            surface = controller?.view
          }
        default: break
        }
      }
      if let surface { addSubview(surface, positioned: .below, relativeTo: nil) }
    }
    (surface as? TaskDetailView)?.refresh()
    let needsHeader = !w.usesCollectionToolbar || detail != nil || habit != nil
    if needsHeader && header == nil { header = TaskPaneHeader(w); addSubview(header!) }
    header?.isHidden = !needsHeader
    if needsHeader { header?.update() }
    let needsStrip = w.canUseViews && w.graphFocus == nil && detail == nil && habit == nil
    if needsStrip && strip == nil { strip = TaskViewStrip(w: w); addSubview(strip!) }
    strip?.isHidden = !needsStrip
    let selecting = w.selecting && !w.selection.isEmpty && w.scope != .trash
    if selecting && batch == nil { batch = BatchBar(w: w); addSubview(batch!) }
    batch?.isHidden = !selecting
    if w.focusRequest != nil && w.focusRequest != .manageActiveSession && focus == nil {
      focus = TaskFocusPresentation(w, in: self) { [weak self] in self?.focus = nil }
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    guard let window, let desktop = w.taskWindow else { return }
    let rect = convert(bounds, to: desktop)
    if w.sourceLibrary == nil { desktop.leftHost = self } else { desktop.rightHost = self }
    if w.sourceLibrary == nil { desktop.primaryDetail = surface as? TaskDetailView } else { desktop.secondaryDetail = surface as? TaskDetailView }
    if w.showsTaskDetail || w.selectedHabit != nil { detach() }
    else { desktop.place(w, in: rect, owner: paneID) }
    let padding = TaskHeaderLayout(windowWidth: window.frame.width).padding(at: rect.minX)
    header?.frame = CGRect(x: padding + 16, y: 0, width: max(0, bounds.width - padding - 32), height: 44)
    strip?.frame = CGRect(x: 16, y: 44, width: max(0, bounds.width - 32), height: 32)
    let top: CGFloat = strip?.isHidden == false ? 76 : 44
    surface?.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bounds.height - top))
    let width = min(bounds.width - 32, 440)
    batch?.frame = CGRect(x: (bounds.width - width) / 2, y: bounds.height - 60, width: width, height: 44)
  }
}

final class TaskDetailView: DesktopSurface {
  private let w: TaskList
  private let id: UUID
  private let scroll = NSScrollView()
  private let document = DesktopSurface()
  private let find = DocumentFindSession()
  private let title: TaskTitleField
  private let inspector: TaskPropertiesInspector
  private let notice: NSView
  private let editor: TaskDetails
  private let subtasks: TaskSubtasksSection
  private let comments: TaskCommentsSection
  private var completion: TaskCompletionButton
  private let details = BoardButton("Properties", symbol: "info.circle") {}
  private var popover: NSPopover?
  private var observation: AnyCancellable?
  private var previous: Todo

  init(w: TaskList, row: Todo) {
    self.w = w
    id = row.id
    previous = row
    let title = TaskTitleField(w: w, row: row)
    self.title = title
    notice = DocumentRecoveryNotice(library: w, id: row.id)
    completion = TaskCompletionButton(w: w, row: row, size: 21)
    inspector = TaskPropertiesInspector(w: w, row: row)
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
    addSubview(inspector.view)
    [notice, completion, title, editor, subtasks, comments, details].forEach { document.addSubview($0) }
    details.click = { [weak self] in
      guard let self else { return }
      self.inspector.view.removeFromSuperview()
      let popup = NSPopover()
      self.popover = popup
      popup.behavior = .transient
      popup.contentViewController = self.inspector
      popup.contentSize = CGSize(width: 298, height: 520)
      self.inspector.view.isHidden = false
      popup.show(relativeTo: self.details.bounds, of: self.details, preferredEdge: .maxY)
    }
    observation = find.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
      self?.needsLayout = true
    }
    refresh()
  }
  required init?(coder: NSCoder) { nil }

  func refresh() {
    guard let row = w.item(id) else { return }
    if row.completed != previous.completed || row.canceled != previous.canceled || w.stage(row).id != w.stage(previous).id {
      completion.removeFromSuperview()
      completion = TaskCompletionButton(w: w, row: row, size: 21)
      document.addSubview(completion)
    }
    if !title.editing && previous.title != row.title { title.field.stringValue = row.title }
    let readOnly = row.trashed || w.isReadOnly(id)
    title.field.isEnabled = !readOnly
    find.canReplace = !readOnly
    previous = row
    needsLayout = true
  }

  override func viewWillMove(toWindow next: NSWindow?) {
    if next == nil { title.onEditingEnded?(); popover?.performClose(nil) }
    super.viewWillMove(toWindow: next)
  }

  override func layout() {
    super.layout()
    typealias Metrics = HaruMetrics.TaskDetail
    let width = bounds.width
    let compact = width < Metrics.compactThreshold
    let gap = width < 960 ? Metrics.minimumGap : Metrics.columnGap
    let padding = width < 960 ? Metrics.minimumPadding : Metrics.outerPadding
    let reserved = compact ? 0 : gap + Metrics.columnWidth
    let margin = max(padding, (width - HaruMetrics.documentWidth - reserved) / 2)
    let column = max(1, width - margin * 2 - reserved)
    let indent: CGFloat = previous.trashed ? 0 : 36
    let bodyWidth = max(1, column - indent)
    let x = margin + indent
    scroll.frame = bounds
    details.isHidden = !compact
    if !compact {
      if inspector.view.superview !== self {
        popover?.performClose(nil)
        popover?.contentViewController = nil
        addSubview(inspector.view)
      }
      inspector.view.frame = CGRect(x: width - margin - Metrics.columnWidth, y: 0, width: Metrics.columnWidth, height: bounds.height)
    }
    if inspector.view.superview === self { inspector.view.isHidden = compact }
    var y: CGFloat = 20
    if !notice.isHidden {
      let height = max(0, notice.intrinsicContentSize.height)
      notice.frame = CGRect(x: margin, y: y, width: column, height: height)
      if height > 0 { y += height + HaruMetrics.sectionGap }
    }
    completion.isHidden = previous.trashed
    completion.frame = CGRect(x: margin, y: y + 2, width: 24, height: 24)
    title.frame = CGRect(x: x, y: y, width: bodyWidth, height: 30)
    title.frame.size.height = max(30, title.intrinsicContentSize.height)
    y += title.frame.height + HaruMetrics.sectionGap
    if compact {
      details.frame = CGRect(x: x, y: y, width: 125, height: 26)
      y += 36
    }
    for child: NSView in [editor, subtasks, comments] {
      child.frame = CGRect(x: x, y: y, width: bodyWidth, height: max(1, child.frame.height))
      let height = max(1, child.intrinsicContentSize.height, child.fittingSize.height)
      child.frame.size.height = height
      y += height + HaruMetrics.sectionGap
    }
    document.frame = CGRect(x: 0, y: 0, width: scroll.contentSize.width, height: max(y + 42, scroll.contentSize.height))
  }

  func handle(_ event: NSEvent) -> Bool {
    guard w.ownsKeyboard, w.panel == nil, w.paletteMode == nil, !w.searchActive,
      !(window?.firstResponder is NSTextView), !title.editing else { return false }
    return w.handleKey(event)
  }
}
