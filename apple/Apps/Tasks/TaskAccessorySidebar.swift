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

private final class SidebarSwipe: NSView {
    var changed: ((CGFloat, Bool) -> Void)?
    private var monitor: Any?
    private var horizontal: Bool? = false
    private var delta = CGPoint.zero
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
        MainActor.assumeIsolated { self?.consume(event) == true } ? nil : event
      }
    }
    private func consume(_ event: NSEvent) -> Bool {
      guard event.window === window, event.hasPreciseScrollingDeltas else { return false }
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

final class TaskAccessorySidebar: DesktopSurface {
  private let w: TaskList
  private let switcher = NSSegmentedControl()
  private let swipe = SidebarSwipe()
  private var content: NSView?
  private var controller: NSViewController?
  private var identity = ""
  init(_ w: TaskList) {
    self.w = w
    super.init(HaruColors.surfaceSidebar)
    clipsToBounds = true
    switcher.segmentCount = SidebarPage.allCases.count
    switcher.segmentStyle = .separated
    switcher.trackingMode = .selectOne
    for page in SidebarPage.allCases {
      switcher.setImage(NSImage(systemSymbolName: page.icon, accessibilityDescription: page.title), forSegment: page.rawValue)
      switcher.setToolTip(page.title, forSegment: page.rawValue)
      switcher.setWidth(HaruMetrics.AccessorySidebar.segmentWidth, forSegment: page.rawValue)
    }
    switcher.target = self
    switcher.action = #selector(select)
    swipe.changed = { [weak self] fraction, ended in
      guard let self else { return }
      let offset = self.userInterfaceLayoutDirection == .rightToLeft ? -fraction : fraction
      if ended {
        self.content?.layer?.setAffineTransform(.identity)
        if let page = SidebarPage(rawValue: self.switcher.selectedSegment + Int(offset.rounded())) {
          w.accessory.select(page, in: w)
        }
      } else { self.content?.layer?.setAffineTransform(.init(translationX: -fraction * self.bounds.width, y: 0)) }
    }
    addSubview(switcher)
    addSubview(swipe)
  }
  required init?(coder: NSCoder) { nil }
  @objc private func select() {
    if let page = SidebarPage(rawValue: switcher.selectedSegment) { w.accessory.select(page, in: w) }
  }
  func refresh() {
    let state = w.accessory, page = state.page(in: w), session = state.session(in: w)
    switcher.selectedSegment = page.rawValue
    switcher.isHidden = w.restrictedSidebar
    let selection = state.project.map(TaskList.ContextualSelection.project) ?? w.contextualSelection
    let key = w.sidebarContext + String(page.rawValue) + (page == .properties ? String(describing: selection) : "")
    guard key != identity else { (content as? TaskSidebarTasks)?.refresh(); return }
    identity = key
    content?.removeFromSuperview()
    controller = nil
    content = nil
    switch page {
    case .tasks: content = TaskSidebarTasks(w: w, session: session)
    case .schedule:
      session.anchor(w)
      content = CalendarPanel(w: w, calendar: session.calendar)
    case .properties:
      if case .task(let id) = selection, let row = w.item(id) {
        controller = TaskPropertiesInspector(w: w, row: row)
      } else {
        let summary = TaskFormController()
        let w = self.w
        switch selection {
        case .tasks(let ids):
          summary.form.label("\(ids.count) tasks selected", heading: true)
          summary.form.append(BatchBar(w: w), height: 40)
        case .habit:
          if let habit = w.selectedHabit {
            summary.form.label(habit.name, heading: true)
            summary.form.button("Habit properties", "info.circle") { w.habitPropertiesPresented = true }
          }
        case .project(let id):
          if let list = w.catalog.activeGroup(id) {
            if state.project != nil { summary.form.button("Follow selection") { state.project = nil } }
            summary.form.label(list.name, heading: true)
            let tasks = w.items.filter { !$0.trashed && $0.collectionID == list.id }
            summary.form.label("\(tasks.filter { $0.completed != nil }.count) of \(tasks.count) completed")
            summary.form.button("List settings", "gearshape") { w.listSettingsTarget = list }
            summary.form.button("Repeat", "repeat") { w.repeatProject = list }
            summary.form.button("Open overview", "doc.text") { w.browse(group: id); w.openProjectOverview() }
          }
        default: summary.form.label("Select a task to see its properties.")
        }
        controller = summary
      }
      content = controller?.view
    }
    if let content { content.wantsLayer = true; addSubview(content, positioned: .below, relativeTo: swipe) }
    needsLayout = true
  }
  override func layout() {
    super.layout()
    let size = switcher.intrinsicContentSize
    switcher.frame = CGRect(x: (bounds.width - size.width) / 2, y: 10, width: size.width, height: 26)
    content?.frame = CGRect(x: 0, y: 44, width: bounds.width, height: max(0, bounds.height - 44))
    swipe.frame = bounds
  }
}
