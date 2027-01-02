#if TASKS
import Combine
import EventKit
#if os(macOS)
import AppKit
typealias CalendarPanelBase = NSView
private typealias PanelLabel = NSTextField
private typealias PanelColor = NSColor
private typealias PanelFont = NSFont
#else
import UIKit
typealias CalendarPanelBase = UIViewController
private typealias PanelLabel = UILabel
private typealias PanelColor = UIColor
private typealias PanelFont = UIFont
#endif

struct CalendarDayIndex {
  private(set) var tasks = [Date: [Todo]]()
  private(set) var events = [Date: [AppleCalendar.Appointment]]()
  private(set) var monthCounts = [Date: Int]()

  init(tasks: [Todo], events: [AppleCalendar.Appointment], days: [Date], year: Bool,
       calendar: Calendar = .current) {
    guard let first = days.first, let last = days.last,
      let end = calendar.dateInterval(of: .day, for: last)?.end else { return }
    for task in tasks where !task.trashed && task.completed == nil && task.canceled == nil {
      guard let date = task.taskDate else { continue }
      var day = max(first, calendar.startOfDay(for: date.start))
      var previousMonth: Date?
      while day < end && day <= date.last {
        if year, let month = calendar.dateInterval(of: .month, for: day)?.start, month != previousMonth {
          monthCounts[month, default: 0] += 1
          previousMonth = month
        }
        self.tasks[day, default: []].append(task)
        guard let next = calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
        day = next
      }
    }
    // Bound multi-day events to the visible interval. Include zero-length events
    // on their start day, but never spill a midnight end into the next day.
    for event in events where event.start < end {
      var day = max(first, calendar.startOfDay(for: event.start))
      while day < end && (event.end > day || event.start >= day) {
        self.events[day, default: []].append(event)
        guard let next = calendar.dateInterval(of: .day, for: day)?.end, next > day else { break }
        day = next
      }
    }
  }
}

@MainActor final class CalendarPanel: CalendarPanelBase, RetainedSurface {
  static let hourHeight: CGFloat = 52
  private typealias Metrics = HaruMetrics.AccessorySidebar

  let w: TaskList
  let calendar: AppleCalendar
  let embedded: Bool
  let accessory: Bool

  // MARK: - Interactive State
  private var taskBlocksOnly = false
  private var unscheduledExpanded = false
  private var trackedBlocksExpanded = false
  private var resizingEventID: String?
  private var targetedDay: Date?
  private var scheduling: (day: Date, rows: [Todo])?
  private var unscheduledDropTargeted = false
  private var timelineMode = false
  private var liveResizeMinutes: [String: Int] = [:]
  private var timePreview: DropProposal = .none
  private var taskResize: (id: UUID, date: TaskDate)?
  private var timedTaskIDs: [UUID] = []
  private var liftedIDs = Set<UUID>()
  private var trayOrder: [UUID] = []
  private var returning: [Todo] = []
  private let hourColumns = HourColumns.History()
  private var movingEvent: String?
  private var movingHabit: UUID?
  private var lastPersistedSpan: AppleCalendar.Span?
  private var didRestoreSpan = false
  private var presentedDraftID: UUID?
  private var connectionAttempted = false

  private var dragCoordinator: DragSessionCoordinator { .shared }
  private var dragScope: DropPresentationID {
    DropPresentationID(paneID: ObjectIdentifier(w), surface: accessory ? "sidebar-schedule" : "calendar")
  }

  #if os(iOS)
  private let touchSize: CGFloat = 44
  private var rootView: UIView { view }
  private weak var presentedDraftController: UIViewController?
  private weak var presentedDatePickerController: UIViewController?
  #else
  private let touchSize: CGFloat = 28
  private var rootView: NSView { self }
  private var activePopover: NSPopover?
  private var presentedDraftSheet: NSWindow?
  #endif

  // MARK: - Native Subviews
  private let headerContainer = CalendarFlippedSurface(frame: .zero)
  private let dragSurface = CalendarDragSurface(frame: .zero)
  private let viewport = TaskViewportController()
  private let contentContainer = CalendarFlippedSurface(frame: .zero)
  private var cancellables = Set<AnyCancellable>()
  private var renderQueued = false
  private var active = true
  private var renderWhenActive = false
  private var headerDirty = true
  private var rendering = false
  private var renderGeneration: UInt64 = 0
  private var renderedRevision: RenderRevision?

  private struct RenderRevision: Equatable {
    let library: UUID
    let catalog: UUID
    let itemCount: Int
  }
  #if os(macOS) && HARU_BENCH
    private weak var probeScheduleHeader: NSView?
    private weak var probeTodayButton: NSView?
    private weak var probeAllDay: NSView?
  #endif
  private var lastWidth: CGFloat = 0
  private var landingIDs = Set<String>()
  private var landingReturning = Set<String>()

  init(w: TaskList, calendar: AppleCalendar, embedded: Bool = false, accessory: Bool = false) {
    self.w = w
    self.calendar = calendar
    self.embedded = embedded
    self.accessory = accessory
    #if os(macOS)
    super.init(frame: .zero)
    install()
    #else
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "Calendar")
    #endif
  }
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
  override var isFlipped: Bool { true }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
      if !accessory && !didRestoreSpan {
        didRestoreSpan = true
        if let raw: String = w.views.read("calendar.span"), let span = AppleCalendar.Span(rawValue: raw) {
          calendar.span = span
          lastPersistedSpan = span
        }
      }
      connectIfNeeded()
      scheduleRender()
    } else {
      connectionAttempted = false
      calendar.suspend()
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    scheduleRender()
  }

    override func layout() {
    super.layout()
    if abs(bounds.width - lastWidth) > 0.5 || contentContainer.subviews.isEmpty {
      lastWidth = bounds.width
      headerDirty = true
      render()
    } else {
      layoutMainContainers()
      recordSidebarProbes()
    }
  }
  #else
  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = accessory ? HaruColors.surfaceSidebar : HaruColors.surfaceBase
    install()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    connectIfNeeded()
    scheduleRender()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    if isBeingDismissed || isMovingFromParent {
      connectionAttempted = false
      calendar.suspend()
    }
  }

  override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
    super.traitCollectionDidChange(previousTraitCollection)
    if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
      scheduleRender()
    }
  }

    override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if abs(view.bounds.width - lastWidth) > 0.5 || contentContainer.subviews.isEmpty {
      lastWidth = view.bounds.width
      headerDirty = true
      render()
    } else {
      layoutMainContainers()
      recordSidebarProbes()
    }
  }
  #endif

  /// EventKit authorization is an XPC round trip. Attempt it once while
  /// mounted; app activation or a new window attach clears the flag.
  private func connectIfNeeded() {
    #if os(macOS)
      let mounted = window != nil
    #else
      let mounted = viewIfLoaded?.window != nil
    #endif
    guard !connectionAttempted, !calendar.connected, mounted else { return }
    connectionAttempted = true
    try? calendar.connectAuthorized()
  }

  func activate() {
    guard !active else { return }
    active = true
    let revisionChanged = renderedRevision != currentRevision()
    let dirty = renderWhenActive || revisionChanged || headerDirty
      || contentContainer.subviews.isEmpty
    renderWhenActive = false
    connectIfNeeded()
    if dirty { scheduleRender() }
  }

  func deactivate() {
    guard active else { return }
    active = false
    if renderQueued { renderWhenActive = true }
    renderGeneration &+= 1
    renderQueued = false
  }

  private func currentRevision() -> RenderRevision {
    RenderRevision(library: w.libraryRevision, catalog: w.catalogRevision, itemCount: w.items.count)
  }

  private func install() {
    rootView.addSubview(headerContainer)
    rootView.addSubview(dragSurface)
    #if os(iOS)
    addChild(viewport)
    dragSurface.addSubview(viewport.view)
    viewport.didMove(toParent: self)
    #else
    dragSurface.addSubview(viewport.view)
    #endif
    viewport.canvas.addSubview(contentContainer)

    w.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self else { return }
        guard self.active else { return }
        // The schedule page displays all library tasks, independent of route
        // and scroll state. A queued willChange from navigation can arrive
        // after the cached page reactivates; ignore it when rendered content
        // inputs have not changed.
        if self.accessory, self.renderedRevision == self.currentRevision() { return }
        if self.calendar.connected { self.calendar.reviewLinks() }
        self.scheduleRender()
      }
      .store(in: &cancellables)

    calendar.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self else { return }
        guard self.active else {
          self.renderWhenActive = true
          return
        }
        self.scheduleRender()
        DispatchQueue.main.async { [weak self] in
          guard let self, self.active else { return }
          self.syncDraftSheet()
        }
      }
      .store(in: &cancellables)

    calendar.$span
      .dropFirst()
      .receive(on: DispatchQueue.main)
      .sink { [weak self] span in
        guard let self else { return }
        guard self.active else {
          self.renderWhenActive = true
          return
        }
        #if os(macOS)
        if !self.accessory && self.lastPersistedSpan != span {
          self.lastPersistedSpan = span
          self.w.views.write(span.rawValue, to: "calendar.span", afterUpdate: true)
        }
        #endif
      }
      .store(in: &cancellables)

    dragCoordinator.$stateRevision
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self else { return }
        let nextLifted = self.dragCoordinator.suppressedSourceTaskIDs(in: self.dragScope)
        let nextTimed = self.dragCoordinator.activeTaskIDs
        let nextMovingEvent = self.dragCoordinator.activeEventPayload
        let nextMovingHabit = self.dragCoordinator.activeHabitID
        let proposal = self.dragCoordinator.proposal(for: self.dragScope)
        let nextPreview: DropProposal
        if case .timeBlockPreview = proposal { nextPreview = proposal }
        else { nextPreview = .none }

        let selectionChanged = nextLifted != self.liftedIDs
          || nextTimed != self.timedTaskIDs
          || nextMovingEvent != self.movingEvent
          || nextMovingHabit != self.movingHabit
        let tracksPointerPreview = !nextTimed.isEmpty || nextMovingEvent != nil || nextMovingHabit != nil
        let previewChanged = tracksPointerPreview && nextPreview != self.timePreview

        self.liftedIDs = nextLifted
        self.timedTaskIDs = nextTimed
        self.movingEvent = nextMovingEvent
        self.movingHabit = nextMovingHabit
        self.timePreview = nextPreview
        // Pointer-only proposal updates over an inactive surface never need a calendar rebuild.
        guard selectionChanged || previewChanged else { return }
        if self.active {
          self.scheduleRender(header: false)
        } else {
          self.renderWhenActive = true
        }
      }
      .store(in: &cancellables)

    LandingVisibility.shared.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self else { return }
        let ids = LandingVisibility.shared.ids
        let returning = LandingVisibility.shared.returning
        guard ids != self.landingIDs || returning != self.landingReturning else { return }
        self.landingIDs = ids
        self.landingReturning = returning
        if self.active {
          self.scheduleRender(header: false)
        } else {
          self.renderWhenActive = true
        }
      }
      .store(in: &cancellables)

    #if os(macOS)
    NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in
        guard let self else { return }
        self.connectionAttempted = false
        guard self.active else { return }
        self.connectIfNeeded()
        self.calendar.refresh()
      }
      .store(in: &cancellables)
    #else
    NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)
      .sink { [weak self] _ in
        guard let self else { return }
        self.connectionAttempted = false
        guard self.active else { return }
        self.connectIfNeeded()
        self.calendar.refresh()
      }
      .store(in: &cancellables)
    #endif
  }

  private func scheduleRender(header: Bool = true) {
    guard active else { return }
    if header { headerDirty = true }
    guard !renderQueued else { return }
    renderQueued = true
    let generation = renderGeneration
    DispatchQueue.main.async { [weak self] in
      guard let self, self.renderQueued, self.renderGeneration == generation else { return }
      self.renderQueued = false
      guard self.active else { return }
      self.renderWhenActive = false
      self.render()
    }
  }

  // MARK: - Derived Data

  private var visibleTasks: [Todo] {
    accessory
      ? w.items.filter { !$0.trashed && $0.canceled == nil && $0.completed == nil }
      : (embedded || w.hasActiveFilter ? w.matchingRows : w.items)
  }

  private func buildIndex(tasks: [Todo]) -> CalendarDayIndex {
    let ids = !accessory && (embedded || w.hasActiveFilter) ? Set(tasks.map(\.id)) : nil
    let events = calendar.events.filter { event in
      guard let ids, let task = event.task else { return true }
      return ids.contains(task)
    }
    return CalendarDayIndex(tasks: tasks, events: events, days: calendar.days, year: calendar.span == .year)
  }

  private var isViewingToday: Bool {
    let cal = Calendar.current
    switch calendar.span {
    case .day: return cal.isDateInToday(calendar.date)
    case .week: return cal.isDate(calendar.date, equalTo: Date(), toGranularity: .weekOfYear)
    case .month: return cal.isDate(calendar.date, equalTo: Date(), toGranularity: .month)
    case .year: return cal.isDate(calendar.date, equalTo: Date(), toGranularity: .year)
    }
  }

  private var headerDateLabel: String {
    if accessory { return calendar.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) }
    switch calendar.span {
    case .day:
      return calendar.date.formatted(.dateTime.month(.wide).day())
    case .week:
      if let first = calendar.days.first, let last = calendar.days.last {
        let cal = Calendar.current
        if cal.component(.month, from: first) == cal.component(.month, from: last) {
          return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.day()))"
        }
        return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day()))"
      }
      return calendar.date.formatted(.dateTime.month(.abbreviated).day())
    case .month:
      return calendar.date.formatted(.dateTime.month(.wide).year())
    case .year:
      return calendar.date.formatted(.dateTime.year())
    }
  }

  private var unscheduledTasks: [Todo] {
    let base = w.visible.filter { row in
      row.scheduledStart == nil && row.completed == nil && row.canceled == nil && !row.trashed
    }
    let hovering = unscheduledDropTargeted
      ? timedTaskIDs.compactMap { w.item($0) }.filter { $0.scheduledStart != nil } : []
    let pinned = trayOrder.compactMap { id in base.first { $0.id == id } }
    var seen = Set(scheduling?.rows.map(\.id) ?? [])
    return (hovering + returning + pinned + base).filter { seen.insert($0.id).inserted }
  }

  private var pendingReviews: [AppleCalendar.Review] {
    calendar.reviews.filter { $0.decision.status != "current" }
  }

  private var selectedTask: Todo? {
    guard case .task(let id) = w.contextualSelection else { return nil }
    return w.item(id)
  }

  private var selectedProject: CollectionRecord? {
    guard case .project(let id) = w.contextualSelection else { return nil }
    return w.catalog.records.first { $0.id == id }
  }

  private func isSelectedTaskDay(_ day: Date) -> Bool {
    guard let task = selectedTask else { return false }
    return Calendar.current.dateInterval(of: .day, for: day).map { task.taskDate?.intersects($0) == true } ?? false
  }

  private func isSelectedTaskMonth(_ monthStart: Date) -> Bool {
    guard let task = selectedTask else { return false }
    return Calendar.current.dateInterval(of: .month, for: monthStart).map { task.taskDate?.intersects($0) == true } ?? false
  }

  private var selectedTaskOutOfRangeDate: Date? {
    guard let task = selectedTask else { return nil }
    let dates = [task.scheduledStart, task.date].compactMap { $0 }
    guard let primary = dates.first, let interval = calendar.interval else { return nil }
    if task.taskDate?.intersects(interval) == true { return nil }
    return primary
  }

  private func availableSlot(for task: Todo) -> TaskDate? {
    let cal = Calendar.current
    guard let day = cal.dateInterval(of: .day, for: calendar.date),
      let morning = cal.date(bySettingHour: 9, minute: 0, second: 0, of: day.start)
    else { return nil }
    let snap = Double(DragDropTuning.calendarSnapMinutes) * 60
    let next = Date(timeIntervalSinceReferenceDate: ceil(Date.now.timeIntervalSinceReferenceDate / snap) * snap)
    let start = max(morning, next)
    guard start < day.end else { return nil }
    var busy = w.items.compactMap { row -> DateInterval? in
      guard !row.trashed, row.canceled == nil, row.completed == nil,
        let date = row.taskDate, date.kind == .timeRange, date.intersects(day) else { return nil }
      return DateInterval(start: date.start, end: date.due)
    }
    for event in calendar.events where event.end > event.start {
      busy.append(DateInterval(start: event.start, end: event.end))
    }
    return TaskDate.firstSlot(in: DateInterval(start: start, end: day.end),
      busy: busy, minutes: task.estimate ?? 30)
  }

  private func planned(_ day: Date, index: CalendarDayIndex, tasks: [Todo], targeted: Bool? = nil) -> [Todo] {
    var rows = index.tasks[day] ?? []
    rows.removeAll { row in
      returning.contains { $0.id == row.id } ||
        (scheduling?.day != day && scheduling?.rows.contains { $0.id == row.id } == true)
    }
    let additions: [Todo]
    if let scheduling, scheduling.day == day {
      additions = scheduling.rows
    } else if targeted ?? (day == targetedDay), !dragCoordinator.activeTaskIDs.isEmpty {
      additions = dragCoordinator.activeTaskIDs.compactMap { w.item($0) }
    } else {
      return rows
    }
    let existing = Set(rows.map(\.id))
    let wanted = existing.union(additions.map(\.id))
    return tasks.filter { wanted.contains($0.id) }
  }

  private func dayEvents(on day: Date, index: CalendarDayIndex) -> [AppleCalendar.Appointment] {
    let events = index.events[day] ?? []
    return taskBlocksOnly ? events.filter { $0.task != nil } : events
  }

  private func eventColor(_ event: AppleCalendar.Appointment) -> HaruColors.Native {
    if event.task != nil { return Kind.tasks.tint }
    if let cg = event.calendarColor {
      #if os(macOS)
      return NSColor(cgColor: cg) ?? HaruColors.textSecondary
      #else
      return UIColor(cgColor: cg)
      #endif
    }
    return HaruColors.textSecondary
  }

  private func eventDurationMinutes(_ event: AppleCalendar.Appointment) -> Int? {
    event.allDay ? nil : max(5, Int(event.end.timeIntervalSince(event.start) / 60))
  }

  private func eventDragPayload(_ event: AppleCalendar.Appointment) -> String {
    if let taskID = event.task, let task = w.item(taskID) {
      return task.referenceText
    }
    let minutes = eventDurationMinutes(event)
    return CalendarEventDropPayload(title: event.title, start: event.start, duration: minutes).encoded
  }

  private func shift(_ n: Int) {
    if let next = Calendar.current.date(byAdding: calendar.span.component, value: n, to: calendar.date) {
      calendar.date = next
    }
  }

  private func scheduleDroppedTasks(_ values: [String], on day: Date) -> Bool {
    if let result = w.dropHabit(values, on: day, timed: false) { return result }
    let dropped = w.droppedTasks(from: values, expandSelection: dragCoordinator.localPayload != nil)
    guard !dropped.isEmpty else { return false }
    var spec = TaskMoveSpec()
    spec.schedule = .set(day)
    let label = Calendar.current.isDateInToday(day)
      ? String(localized: "Today")
      : day.formatted(date: .abbreviated, time: .omitted)
    let ok = w.commitTaskDrop(dropped, spec: spec, actionLabel: "schedule",
      toastDestination: label, finish: { [weak self] _ in
        self?.scheduling = nil
        self?.scheduleRender()
      })
    if ok { scheduling = (day, dropped) }
    dragCoordinator.endDrag(committed: ok)
    scheduleRender()
    return ok
  }

  private func accessoryTimeRange(_ start: Date, minutes: Int) -> String {
    let format = Date.VerbatimFormatStyle(
      format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
      timeZone: .current, calendar: .current)
    let end = start.addingTimeInterval(Double(minutes) * 60)
    return "\(start.formatted(format))–\(end.formatted(format))"
  }

  // MARK: - Top-Level Render & Layout

  private var headerHeight: CGFloat = 0

  private func layoutMainContainers() {
    let bounds = rootView.bounds
    guard bounds.width > 0, bounds.height > 0 else { return }
    #if os(iOS)
    let safeTop = view.safeAreaInsets.top
    let safeBottom = view.safeAreaInsets.bottom
    #else
    let safeTop: CGFloat = 0
    let safeBottom: CGFloat = 0
    #endif
    let padLeft: CGFloat = accessory ? Metrics.horizontalPadding : 12
    let padRight: CGFloat = accessory ? Metrics.horizontalPadding : (embedded ? 12 : 12)
    let padTop: CGFloat = safeTop + (accessory ? Metrics.contentTopPadding : (embedded ? 8 : 12))
    let innerWidth = max(0, bounds.width - padLeft - padRight)

    headerContainer.frame = CGRect(x: padLeft, y: padTop, width: innerWidth, height: headerHeight)
    let bodyY = padTop + headerHeight + (accessory ? Metrics.sectionSpacing : 10)
    let bodyH = max(0, bounds.height - bodyY - safeBottom - 8)
    dragSurface.frame = CGRect(x: padLeft, y: bodyY, width: innerWidth, height: bodyH)
    viewport.view.frame = dragSurface.bounds
  }

  private func render() {
    guard !rendering else { return }
    let bounds = rootView.bounds
    guard bounds.width > 0, bounds.height > 0 else { return }
    rendering = true
    defer { rendering = false }

    let tasks = visibleTasks
    let index = buildIndex(tasks: tasks)
    let padLeft: CGFloat = accessory ? Metrics.horizontalPadding : 12
    let padRight: CGFloat = accessory ? Metrics.horizontalPadding : 12
    let innerWidth = max(1, bounds.width - padLeft - padRight)
    let wide = innerWidth >= 540

    // 1. Rebuild Header when structure changed (drag updates only rebuild the body)
    if headerDirty {
      headerContainer.subviews.forEach { $0.removeFromSuperview() }
      headerHeight = buildHeader(width: innerWidth, tasks: tasks)
      headerDirty = false
    }

    // 2. Layout containers before populating viewport
    layoutMainContainers()

    // 3. Rebuild Body
    contentContainer.subviews.forEach { $0.removeFromSuperview() }
    let bodyWidth = max(1, dragSurface.bounds.width)
    let contentHeight: CGFloat
    if accessory {
      let day = Calendar.current.startOfDay(for: calendar.date)
      let events = dayEvents(on: day, index: index)
      let dayTasks = planned(day, index: index, tasks: tasks)
      let habits = w.habitRows(on: day, agenda: true)
      contentHeight = buildDayTimeline(
        in: contentContainer,
        width: bodyWidth,
        day: day,
        events: events,
        tasks: dayTasks,
        habits: habits
      )
    } else {
      contentHeight = buildCalendarViewportBody(
        in: contentContainer,
        width: bodyWidth,
        wide: wide,
        tasks: tasks,
        index: index
      )
    }

    contentContainer.frame = CGRect(x: 0, y: 0, width: bodyWidth, height: contentHeight + 12)
    viewport.setDocumentHeight(contentHeight + 12)
    renderedRevision = currentRevision()
    recordSidebarProbes()
  }

  #if os(macOS) && HARU_BENCH
    private func recordSidebarProbes() {
      guard accessory, let content = window?.contentView else { return }
      if let view = probeScheduleHeader {
        SidebarLayoutProbe.frames["schedule"] = view.convert(view.bounds, to: content)
      }
      if let view = probeTodayButton {
        SidebarLayoutProbe.frames["today"] = view.convert(view.bounds, to: content)
      }
      if let view = probeAllDay {
        SidebarLayoutProbe.frames["allDay"] = view.convert(view.bounds, to: content)
      }
    }
  #else
    private func recordSidebarProbes() {}
  #endif

  // MARK: - Header Construction

  private func buildHeader(width: CGFloat, tasks: [Todo]) -> CGFloat {
    var y: CGFloat = 0
    let spacing: CGFloat = accessory ? Metrics.sectionSpacing : 10

    if !embedded && !accessory {
      let titleLabel = makeLabel(String(localized: "Calendar"), font: HaruTypography.inlineTitle, color: HaruColors.textPrimary)
      let h = ceil(titleLabel.intrinsicContentSize.height)
      titleLabel.frame = CGRect(x: 0, y: y, width: width, height: h)
      headerContainer.addSubview(titleLabel)
      y += h + spacing
    }

    if accessory {
      let bar = buildAccessoryControls(width: width)
      bar.frame = CGRect(x: 0, y: y, width: width, height: Metrics.headerHeight)
      headerContainer.addSubview(bar)
      #if os(macOS) && HARU_BENCH
        probeScheduleHeader = bar
      #endif
      y += Metrics.headerHeight + Metrics.sectionSpacing

      let strip = buildWeekStrip(width: width)
      let stripH: CGFloat = 46
      strip.frame = CGRect(x: 0, y: y, width: width, height: stripH)
      headerContainer.addSubview(strip)
      y += stripH
    } else {
      let controls = buildStandardControls(width: width)
      let h = controls.frame.height
      controls.frame = CGRect(x: 0, y: y, width: width, height: h)
      headerContainer.addSubview(controls)
      y += h
    }

    if let error = calendar.error {
      y += spacing
      let banner = buildErrorBanner(error, width: width)
      banner.frame = CGRect(x: 0, y: y, width: width, height: banner.frame.height)
      headerContainer.addSubview(banner)
      y += banner.frame.height
    }

    if !embedded, let strip = buildContextualScheduleStrip(width: width, tasks: tasks) {
      y += spacing
      strip.frame = CGRect(x: 0, y: y, width: width, height: strip.frame.height)
      headerContainer.addSubview(strip)
      y += strip.frame.height
    }

    return y
  }

  private func buildAccessoryControls(width: CGFloat) -> ScheduleSurface {
    let row = CalendarFlippedSurface(frame: CGRect(x: 0, y: 0, width: width, height: Metrics.headerHeight))
    let h = Metrics.controlSize
    let y = (Metrics.headerHeight - h) / 2

    let nextBtn = CalendarCommandButton(String(localized: "Next"), symbol: "chevron.forward") { [weak self] in self?.shift(1) }
    nextBtn.color(HaruColors.textSecondary)
    let prevBtn = CalendarCommandButton(String(localized: "Previous"), symbol: "chevron.backward") { [weak self] in self?.shift(-1) }
    prevBtn.color(HaruColors.textSecondary)

    let current = Calendar.current.isDateInToday(calendar.date)
    let todayBtn = CalendarCommandButton(String(localized: "Today")) { [weak self] in
      self?.calendar.date = Date()
    }
    #if os(macOS) && HARU_BENCH
      probeTodayButton = todayBtn
    #endif
    todayBtn.label(String(localized: "Today"), tint: current ? HaruColors.textTertiary : HaruColors.textPrimary)
    todayBtn.isEnabled = !current
    applyPillBackground(todayBtn, color: HaruColors.primaryTone(opacity: current ? 0.04 : 0.07), radius: h / 2)

    let dateBtn = CalendarCommandButton(headerDateLabel) { [weak self] in
      guard let self else { return }
      self.presentDatePicker(from: row)
    }
    dateBtn.label(headerDateLabel, tint: HaruColors.textPrimary)
    configureDateButton(dateBtn, title: headerDateLabel)

    var right = width
    nextBtn.frame = CGRect(x: right - h, y: y, width: h, height: h)
    right -= h
    prevBtn.frame = CGRect(x: right - h, y: y, width: h, height: h)
    right -= h + Metrics.rowSpacing
    let todayW = max(52, ceil(todayBtn.intrinsicContentSize.width) + 20)
    todayBtn.frame = CGRect(x: right - todayW, y: y, width: todayW, height: h)
    right -= todayW + Metrics.rowSpacing
    dateBtn.frame = CGRect(x: 0, y: y, width: max(0, right), height: h)

    for sub in [dateBtn, todayBtn, prevBtn, nextBtn] { row.addSubview(sub) }
    return row
  }

  private func buildWeekStrip(width: CGFloat) -> ScheduleSurface {
    let cal = Calendar.current
    let first = cal.dateInterval(of: .weekOfYear, for: calendar.date)?.start ?? calendar.date
    let strip = CalendarFlippedSurface(frame: CGRect(x: 0, y: 0, width: width, height: 46))
    let colW = width / 7
    for idx in 0..<7 {
      let day = cal.date(byAdding: .day, value: idx, to: first) ?? first
      let selected = cal.isDate(day, inSameDayAs: calendar.date)
      let today = cal.isDateInToday(day)

      let cell = CalendarTapSurface { [weak self] in self?.calendar.date = day }
      cell.frame = CGRect(x: CGFloat(idx) * colW, y: 0, width: colW, height: 46)

      let wk = makeLabel(day.formatted(.dateTime.weekday(.narrow)), font: .systemFont(ofSize: 10.5, weight: .medium), color: HaruColors.textSecondary, align: .center)
      wk.frame = CGRect(x: 0, y: 0, width: colW, height: 15)
      cell.addSubview(wk)

      let circleSize: CGFloat = 25
      let badge = CalendarFlippedSurface(frame: CGRect(x: (colW - circleSize) / 2, y: 18, width: circleSize, height: circleSize))
      applyRoundedStyle(
        badge,
        fill: selected ? Kind.tasks.tint.withAlphaComponent(0.16) : .clear,
        stroke: today ? Kind.tasks.tint : nil,
        lineWidth: 1.5,
        radius: circleSize / 2
      )
      let dayNum = makeLabel(day.formatted(.dateTime.day()), font: .monospacedDigitSystemFont(ofSize: 13, weight: selected || today ? .semibold : .regular), color: HaruColors.textPrimary, align: .center)
      let numH = ceil(dayNum.intrinsicContentSize.height)
      dayNum.frame = CGRect(x: 0, y: floor((circleSize - numH) / 2), width: circleSize, height: numH)
      badge.addSubview(dayNum)
      cell.addSubview(badge)

      #if os(macOS)
      cell.setAccessibilityElement(true)
      cell.setAccessibilityRole(.button)
      cell.setAccessibilityLabel(day.formatted(date: .complete, time: .omitted))
      cell.setAccessibilitySelected(selected)
      #else
      cell.isAccessibilityElement = true
      cell.accessibilityTraits = selected ? [.button, .selected] : .button
      cell.accessibilityLabel = day.formatted(date: .complete, time: .omitted)
      cell.accessibilityValue = today ? String(localized: "Today") : nil
      #endif
      strip.addSubview(cell)
    }
    return strip
  }

  private func buildStandardControls(width: CGFloat) -> ScheduleSurface {
    let rowH: CGFloat = touchSize
    let container = CalendarFlippedSurface(frame: .zero)

    let dateBtn = CalendarCommandButton(headerDateLabel) { [weak self] in
      guard let self else { return }
      self.presentDatePicker(from: container)
    }
    dateBtn.label(headerDateLabel, tint: HaruColors.textPrimary)
    configureDateButton(dateBtn, title: headerDateLabel)

    let scaleBtn = makeScalePicker()

    let prevBtn = CalendarCommandButton(String(localized: "Previous"), symbol: "chevron.left") { [weak self] in self?.shift(-1) }
    prevBtn.color(HaruColors.textSecondary)
    let nextBtn = CalendarCommandButton(String(localized: "Next"), symbol: "chevron.right") { [weak self] in self?.shift(1) }
    nextBtn.color(HaruColors.textSecondary)

    let todayBtn: CalendarCommandButton? = isViewingToday ? nil : {
      let btn = CalendarCommandButton(String(localized: "Today")) { [weak self] in self?.calendar.date = Date() }
      btn.label(String(localized: "Today"), tint: Kind.tasks.tint)
      applyPillBackground(btn, color: Kind.tasks.tint.withAlphaComponent(0.11), radius: rowH / 2)
      return btn
    }()

    let filterBtn = makeFilterButton()

    if embedded && width >= 360 {
      var x: CGFloat = 0
      let dateW = min(180, max(90, ceil(dateBtn.intrinsicContentSize.width) + 12))
      dateBtn.frame = CGRect(x: x, y: 0, width: dateW, height: rowH)
      x += dateW + 8

      let scaleW: CGFloat = 86
      scaleBtn.frame = CGRect(x: x, y: 0, width: scaleW, height: rowH)
      x += scaleW + 8

      prevBtn.frame = CGRect(x: x, y: 0, width: rowH, height: rowH)
      x += rowH + 2
      nextBtn.frame = CGRect(x: x, y: 0, width: rowH, height: rowH)
      x += rowH + 8

      if let todayBtn {
        let tw = max(56, ceil(todayBtn.intrinsicContentSize.width) + 18)
        todayBtn.frame = CGRect(x: x, y: 0, width: tw, height: rowH)
      }

      filterBtn.frame = CGRect(x: width - rowH, y: 0, width: rowH, height: rowH)
      for sub in [dateBtn, scaleBtn, prevBtn, nextBtn, filterBtn] { container.addSubview(sub) }
      if let todayBtn { container.addSubview(todayBtn) }
      container.frame = CGRect(x: 0, y: 0, width: width, height: rowH)
    } else {
      // Two-row compact layout
      var right1 = width
      nextBtn.frame = CGRect(x: right1 - rowH, y: 0, width: rowH, height: rowH)
      right1 -= rowH + 2
      prevBtn.frame = CGRect(x: right1 - rowH, y: 0, width: rowH, height: rowH)
      right1 -= rowH + 6
      if let todayBtn {
        let tw = max(56, ceil(todayBtn.intrinsicContentSize.width) + 18)
        todayBtn.frame = CGRect(x: right1 - tw, y: 0, width: tw, height: rowH)
        right1 -= tw + 6
      }
      dateBtn.frame = CGRect(x: 0, y: 0, width: max(0, right1), height: rowH)

      let y2 = rowH + 6
      scaleBtn.frame = CGRect(x: 0, y: y2, width: 96, height: rowH)
      filterBtn.frame = CGRect(x: width - rowH, y: y2, width: rowH, height: rowH)

      for sub in [dateBtn, scaleBtn, prevBtn, nextBtn, filterBtn] { container.addSubview(sub) }
      if let todayBtn { container.addSubview(todayBtn) }
      container.frame = CGRect(x: 0, y: 0, width: width, height: y2 + rowH)
    }
    return container
  }

  private func makeScalePicker() -> ScheduleSurface {
    #if os(macOS)
    let popup = NSPopUpButton(frame: .zero, pullsDown: false)
    popup.controlSize = .small
    popup.bezelStyle = .rounded
    for span in AppleCalendar.Span.allCases { popup.addItem(withTitle: span.rawValue) }
    if let idx = AppleCalendar.Span.allCases.firstIndex(of: calendar.span) {
      popup.selectItem(at: idx)
    }
    popup.target = self
    popup.action = #selector(scaleChanged(_:))
    popup.toolTip = String(localized: "Calendar scale")
    popup.setAccessibilityLabel(String(localized: "Calendar scale"))
    return popup
    #else
    var config = UIButton.Configuration.tinted()
    config.title = calendar.span.rawValue
    config.cornerStyle = .medium
    config.baseForegroundColor = HaruColors.textPrimary
    config.baseBackgroundColor = HaruColors.surfaceInput
    config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
    let button = UIButton(configuration: config)
    button.showsMenuAsPrimaryAction = true
    button.accessibilityLabel = String(localized: "Calendar scale")
    button.menu = UIMenu(children: AppleCalendar.Span.allCases.map { span in
      UIAction(title: span.rawValue, state: span == calendar.span ? .on : .off) { [weak self] _ in
        self?.calendar.span = span
      }
    })
    return button
    #endif
  }

  #if os(macOS)
  @objc private func scaleChanged(_ sender: NSPopUpButton) {
    let all = AppleCalendar.Span.allCases
    if all.indices.contains(sender.indexOfSelectedItem) {
      calendar.span = all[sender.indexOfSelectedItem]
    }
  }
  #endif

  private func makeFilterButton() -> ScheduleSurface {
    let symbol = taskBlocksOnly ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle"
    let tint = taskBlocksOnly ? Kind.tasks.tint : HaruColors.textSecondary
    #if os(macOS)
    let button = CalendarCommandButton(String(localized: "Calendar filter & sources"), symbol: symbol) { [weak self] in
      guard let self else { return }
      self.showFilterMenu(from: self.headerContainer)
    }
    button.color(tint)
    return button
    #else
    let button = UIButton(type: .system)
    button.setImage(UIImage(systemName: symbol), for: .normal)
    button.tintColor = tint
    button.accessibilityLabel = String(localized: "Calendar filter & sources")
    button.showsMenuAsPrimaryAction = true
    var items = [UIAction]()
    if calendar.connected {
      items.append(UIAction(
        title: String(localized: "Only show task blocks"),
        state: taskBlocksOnly ? .on : .off
      ) { [weak self] _ in
        self?.taskBlocksOnly.toggle()
        self?.scheduleRender()
      })
      items.append(UIAction(
        title: String(localized: "Refresh events"),
        image: UIImage(systemName: "arrow.clockwise")
      ) { [weak self] _ in self?.calendar.refresh() })
      items.append(UIAction(
        title: String(localized: "Disconnect Apple Calendar"),
        image: UIImage(systemName: "xmark.circle"),
        attributes: .destructive
      ) { [weak self] _ in self?.calendar.disconnect() })
    } else {
      items.append(UIAction(
        title: String(localized: "Connect Apple Calendar…"),
        image: UIImage(systemName: "calendar.badge.plus")
      ) { [weak self] _ in
        guard let self else { return }
        Task { await self.calendar.connect() }
      })
    }
    button.menu = UIMenu(title: String(localized: "Apple Calendar"), children: items)
    return button
    #endif
  }

  #if os(macOS)
  private func showFilterMenu(from source: NSView) {
    let menu = NSMenu(title: String(localized: "Calendar filter & sources"))
    if calendar.connected {
      let toggle = CalendarMenuItem(title: String(localized: "Only show task blocks")) { [weak self] in
        self?.taskBlocksOnly.toggle()
        self?.scheduleRender()
      }
      toggle.state = taskBlocksOnly ? .on : .off
      menu.addItem(toggle)
      menu.addItem(.separator())
      let status = NSMenuItem(title: String(localized: "Apple Calendar: Connected"), action: nil, keyEquivalent: "")
      status.isEnabled = false
      menu.addItem(status)
      menu.addItem(CalendarMenuItem(title: String(localized: "Refresh events"), symbol: "arrow.clockwise") { [weak self] in
        self?.calendar.refresh()
      })
      menu.addItem(CalendarMenuItem(title: String(localized: "Disconnect Apple Calendar"), symbol: "xmark.circle", destructive: true) { [weak self] in
        self?.calendar.disconnect()
      })
    } else {
      menu.addItem(CalendarMenuItem(title: String(localized: "Connect Apple Calendar…"), symbol: "calendar.badge.plus") { [weak self] in
        guard let self else { return }
        Task { await self.calendar.connect() }
      })
    }
    menu.popUp(positioning: nil, at: CGPoint(x: source.bounds.maxX - 180, y: source.bounds.maxY), in: source)
  }
  #endif

  private func configureDateButton(_ button: CalendarCommandButton, title: String) {
    #if os(macOS)
    button.toolTip = nil
    button.setAccessibilityLabel(String(localized: "Jump to date"))
    button.setAccessibilityValue(title)
    #else
    button.accessibilityLabel = String(localized: "Jump to date")
    button.accessibilityValue = title
    #endif
  }

  private func setButtonHelp(_ button: CalendarCommandButton, _ help: String) {
    #if os(macOS)
    button.toolTip = nil
    button.setAccessibilityHelp(help)
    #else
    button.accessibilityHint = help
    #endif
  }

  private func presentDatePicker(from source: ScheduleSurface) {
    let content = HaruDatePickerContent(
      selectedDate: calendar.date,
      configuration: .calendarNavigation,
      calendar: .current,
      referenceDate: Date(),
      onDismiss: { [weak self] in self?.dismissDatePicker() },
      onSelect: { [weak self] picked in self?.calendar.date = picked }
    )
    #if os(macOS)
    let width = HaruCalendarMetrics.popoverWidth
    let size = content.preferredSize(width: width)
    content.frame = CGRect(origin: .zero, size: size)
    let vc = NSViewController()
    vc.view = content
    vc.preferredContentSize = size
    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = vc
    popover.contentSize = size
    content.onPreferredSizeChange = { [weak vc, weak popover] newSize in
      vc?.preferredContentSize = newSize
      popover?.contentSize = newSize
    }
    activePopover?.close()
    popover.show(relativeTo: source.bounds, of: source, preferredEdge: .maxY)
    activePopover = popover
    #else
    let width = max(HaruCalendarMetrics.popoverWidth, min(340, view.bounds.width - 32))
    let size = content.preferredSize(width: width)
    content.frame = CGRect(origin: .zero, size: size)
    let vc = UIViewController()
    vc.view = content
    vc.view.backgroundColor = HaruColors.surfacePopover
    vc.preferredContentSize = size
    content.onPreferredSizeChange = { [weak vc] newSize in vc?.preferredContentSize = newSize }
    vc.modalPresentationStyle = .popover
    vc.popoverPresentationController?.sourceView = source
    vc.popoverPresentationController?.sourceRect = source.bounds
    presentedDatePickerController?.dismiss(animated: false)
    presentedDatePickerController = vc
    present(vc, animated: true)
    #endif
  }

  private func dismissDatePicker() {
    #if os(macOS)
    activePopover?.close()
    activePopover = nil
    #else
    let controller = presentedDatePickerController
    presentedDatePickerController = nil
    controller?.dismiss(animated: true)
    #endif
  }

  private func buildErrorBanner(_ error: String, width: CGFloat) -> ScheduleSurface {
    let banner = CalendarFlippedSurface(frame: .zero)
    applyRoundedStyle(banner, fill: HaruColors.statusWaiting.withAlphaComponent(0.09), stroke: nil, lineWidth: 0, radius: 8)
    let dismiss = CalendarCommandButton(String(localized: "Dismiss"), symbol: "xmark") { [weak self] in
      self?.calendar.error = nil
    }
    dismiss.color(HaruColors.textSecondary)
    let msg = makeWrappingLabel(error, font: HaruTypography.supporting, color: HaruColors.textSecondary)
    let textW = max(1, width - 48)
    let textH = measureHeight(msg, width: textW)
    let totalH = max(32, textH + 16)
    msg.frame = CGRect(x: 10, y: (totalH - textH) / 2, width: textW, height: textH)
    dismiss.frame = CGRect(x: width - 30, y: (totalH - 24) / 2, width: 24, height: 24)
    banner.addSubview(msg)
    banner.addSubview(dismiss)
    banner.frame = CGRect(x: 0, y: 0, width: width, height: totalH)
    return banner
  }

  private func buildContextualScheduleStrip(width: CGFloat, tasks: [Todo]) -> ScheduleSurface? {
    if let task = selectedTask, !task.trashed {
      let cal = Calendar.current
      let plannedOnViewed = task.scheduledStart.map { cal.isDate($0, inSameDayAs: calendar.date) } == true
      let strip = CalendarFlippedSurface(frame: .zero)
      var y: CGFloat = 6

      if let reveal = selectedTaskOutOfRangeDate {
        let revealTitle = String(localized: "Reveal \(reveal.formatted(.dateTime.month(.abbreviated).day()))")
        let revealBtn = CalendarCommandButton(revealTitle) { [weak self] in
          self?.calendar.date = reveal
        }
        revealBtn.label(revealTitle, tint: Kind.tasks.tint)
        setButtonHelp(revealBtn, String(localized: "Jump calendar to this task's scheduled date"))
        revealBtn.frame = CGRect(x: 8, y: y, width: min(width - 16, 180), height: 20)
        strip.addSubview(revealBtn)
        y += 24
      }

      var right = width - 8
      if calendar.connected && task.completed == nil && task.canceled == nil {
        let blockBtn = CalendarCommandButton(String(localized: "Block time for \(task.name)"), symbol: "calendar.badge.plus") { [weak self] in
          guard let self else { return }
          self.calendar.prepare(task, day: task.scheduledStart ?? self.calendar.date)
        }
        blockBtn.color(Kind.tasks.tint)
        blockBtn.frame = CGRect(x: right - 24, y: y, width: 24, height: 22)
        strip.addSubview(blockBtn)
        right -= 28
      }

      if !plannedOnViewed && task.completed == nil && task.canceled == nil {
        let title = String(localized: "Due \(calendar.date.formatted(.dateTime.month(.abbreviated).day()))")
        let dueBtn = CalendarCommandButton(title) { [weak self] in
          guard let self else { return }
          _ = self.w.change([task], "schedule", .taskDate(task.taskDate?.onDay(self.calendar.date) ?? TaskDate(self.calendar.date)))
        }
        dueBtn.label(title, tint: Kind.tasks.tint)
        let bw = ceil(dueBtn.intrinsicContentSize.width) + 10
        dueBtn.frame = CGRect(x: right - bw, y: y, width: bw, height: 22)
        strip.addSubview(dueBtn)
        right -= bw + 6
      }

      if task.taskDate == nil, task.completed == nil, task.canceled == nil, let slot = availableSlot(for: task) {
        let title = String(localized: "Book \(slot.start.formatted(date: .omitted, time: .shortened))")
        let bookBtn = CalendarCommandButton(title) { [weak self] in
          _ = self?.w.change([task], "schedule", .taskDate(slot))
        }
        bookBtn.label(title, tint: Kind.tasks.tint)
        setButtonHelp(bookBtn, slot.label)
        let bw = ceil(bookBtn.intrinsicContentSize.width) + 10
        bookBtn.frame = CGRect(x: right - bw, y: y, width: bw, height: 22)
        strip.addSubview(bookBtn)
        right -= bw + 6
      }

      let dateText = task.taskDate?.label ?? String(localized: "Unscheduled")
      let dateColor: HaruColors.Native = task.taskDate.map { $0.overdue() ? HaruColors.statusOverdue : HaruColors.textSecondary } ?? HaruColors.textTertiary
      let dateLbl = makeLabel(dateText, font: HaruTypography.supporting, color: dateColor)
      dateLbl.frame = CGRect(x: 8, y: y + 2, width: max(0, right - 12), height: 18)
      strip.addSubview(dateLbl)

      y += 26
      strip.frame = CGRect(x: 0, y: 0, width: width, height: y)
      return strip
    }

    if let project = selectedProject {
      let count = tasks.filter {
        !$0.trashed && $0.completed == nil && $0.canceled == nil
          && $0.collectionID == project.id && ($0.scheduledStart != nil || $0.date != nil)
      }.count
      let strip = CalendarFlippedSurface(frame: CGRect(x: 0, y: 0, width: width, height: 24))
      let countLbl = makeLabel(String(localized: "\(count) scheduled"), font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular), color: HaruColors.textTertiary, align: .right)
      let cw = ceil(countLbl.intrinsicContentSize.width) + 4
      countLbl.frame = CGRect(x: width - cw - 4, y: 3, width: cw, height: 18)
      let nameLbl = makeLabel(project.name, font: .systemFont(ofSize: 11.5, weight: .medium), color: HaruColors.textSecondary)
      nameLbl.frame = CGRect(x: 4, y: 3, width: max(0, width - cw - 12), height: 18)
      strip.addSubview(nameLbl)
      strip.addSubview(countLbl)
      return strip
    }
    return nil
  }

  // MARK: - Main Viewport Body

  private func buildCalendarViewportBody(
    in container: ScheduleSurface,
    width: CGFloat,
    wide: Bool,
    tasks: [Todo],
    index: CalendarDayIndex
  ) -> CGFloat {
    var y: CGFloat = 0

    if !pendingReviews.isEmpty {
      let changesView = buildCalendarChanges(width: width)
      changesView.frame = CGRect(x: 0, y: y, width: width, height: changesView.frame.height)
      container.addSubview(changesView)
      y += changesView.frame.height + 12
    }

    switch calendar.span {
    case .day:
      let day = Calendar.current.startOfDay(for: calendar.date)
      let dv = buildDayView(day, showDayHeading: true, width: width, tasks: tasks, index: index)
      dv.frame = CGRect(x: 0, y: y, width: width, height: dv.frame.height)
      container.addSubview(dv)
      y += dv.frame.height

    case .week:
      #if os(macOS)
      if wide {
        let rangesView = buildWeekRanges(width: width, index: index)
        if rangesView.frame.height > 0 {
          rangesView.frame = CGRect(x: 0, y: y, width: width, height: rangesView.frame.height)
          container.addSubview(rangesView)
          y += rangesView.frame.height + 8
        }
        let weekGrid = buildExpandedWeekGrid(width: width, tasks: tasks, index: index)
        weekGrid.frame = CGRect(x: 0, y: y, width: width, height: weekGrid.frame.height)
        container.addSubview(weekGrid)
        y += weekGrid.frame.height
      } else {
        for day in calendar.days {
          let dv = buildDayView(day, showDayHeading: true, width: width, tasks: tasks, index: index)
          dv.frame = CGRect(x: 0, y: y, width: width, height: dv.frame.height)
          container.addSubview(dv)
          y += dv.frame.height + 12
        }
      }
      #else
      for day in calendar.days {
        let dv = buildDayView(day, showDayHeading: true, width: width, tasks: tasks, index: index)
        dv.frame = CGRect(x: 0, y: y, width: width, height: dv.frame.height)
        container.addSubview(dv)
        y += dv.frame.height + 12
      }
      #endif

    case .month:
      #if os(macOS)
      let grid: ScheduleSurface = wide
        ? buildExpandedMonthGrid(width: width, tasks: tasks, index: index)
        : buildCompactMonthGrid(width: width, tasks: tasks, index: index)
      #else
      let grid = buildCompactMonthGrid(width: width, tasks: tasks, index: index)
      #endif
      grid.frame = CGRect(x: 0, y: y, width: width, height: grid.frame.height)
      container.addSubview(grid)
      y += grid.frame.height + 12

      let divider = makeDivider(width: width)
      divider.frame = CGRect(x: 0, y: y, width: width, height: 1)
      container.addSubview(divider)
      y += 13

      let day = Calendar.current.startOfDay(for: calendar.date)
      let dv = buildDayView(day, showDayHeading: true, width: width, tasks: tasks, index: index)
      dv.frame = CGRect(x: 0, y: y, width: width, height: dv.frame.height)
      container.addSubview(dv)
      y += dv.frame.height

    case .year:
      let grid = buildYearOverviewGrid(width: width, index: index)
      grid.frame = CGRect(x: 0, y: y, width: width, height: grid.frame.height)
      container.addSubview(grid)
      y += grid.frame.height
    }

    #if os(iOS)
    y += 12
    let divider = makeDivider(width: width)
    divider.frame = CGRect(x: 0, y: y, width: width, height: 1)
    container.addSubview(divider)
    y += 13

    let tray = buildUnscheduledSection(unscheduledTasks, width: width)
    tray.frame = CGRect(x: 0, y: y, width: width, height: tray.frame.height)
    container.addSubview(tray)
    y += tray.frame.height
    #endif

    return y
  }

  // MARK: - Year Overview Grid

  private func buildYearOverviewGrid(width: CGFloat, index: CalendarDayIndex) -> ScheduleSurface {
    let cal = Calendar.current
    let grid = TaskCalendarGrid(frame: .zero)
    grid.configure(
      dates: calendar.months,
      columns: 3,
      columnSpacing: 6,
      rowSpacing: 8
    ) { [weak self] monthStart, _ in
      guard let self else { return (CalendarFlippedSurface(frame: .zero), 54) }
      let isCurrentMonth = cal.isDate(monthStart, equalTo: Date(), toGranularity: .month)
      let isSelectedMonth = cal.isDate(monthStart, equalTo: self.calendar.date, toGranularity: .month)
      let hasSelectedTask = self.isSelectedTaskMonth(monthStart)
      let taskCount = index.monthCounts[monthStart, default: 0]

      let card = CalendarTapSurface { [weak self] in
        self?.calendar.date = monthStart
        self?.calendar.span = .month
      }
      applyRoundedStyle(
        card,
        fill: (isSelectedMonth || hasSelectedTask)
          ? Kind.tasks.tint.withAlphaComponent(0.12)
          : HaruColors.primaryTone(opacity: 0.04),
        stroke: hasSelectedTask
          ? Kind.tasks.tint.withAlphaComponent(0.65)
          : isCurrentMonth ? Kind.tasks.tint.withAlphaComponent(0.35) : nil,
        lineWidth: hasSelectedTask ? 1.5 : 1,
        radius: 8
      )
      let monthLbl = self.makeLabel(
        monthStart.formatted(.dateTime.month(.abbreviated)),
        font: .systemFont(ofSize: 12, weight: isSelectedMonth || isCurrentMonth || hasSelectedTask ? .semibold : .medium),
        color: isCurrentMonth || hasSelectedTask ? Kind.tasks.tint : HaruColors.textPrimary
      )
      let countText = taskCount == 0 ? "—" : String(localized: "\(taskCount) tasks")
      let countLbl = self.makeLabel(
        countText,
        font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular),
        color: HaruColors.textSecondary
      )
      card.layoutHandler = { view in
        monthLbl.frame = CGRect(x: 8, y: 8, width: max(0, view.bounds.width - 16), height: 16)
        countLbl.frame = CGRect(x: 8, y: 28, width: max(0, view.bounds.width - 16), height: 14)
      }
      card.addSubview(monthLbl)
      card.addSubview(countLbl)
      return (card, 52)
    }
    let size = grid.measure(width)
    grid.frame = CGRect(origin: .zero, size: size)
    return grid
  }

  // MARK: - Compact Month Grid

  private func buildCompactMonthGrid(width: CGFloat, tasks: [Todo], index: CalendarDayIndex) -> ScheduleSurface {
    let cal = Calendar.current
    let leading = (cal.component(.weekday, from: calendar.interval?.start ?? calendar.date) - cal.firstWeekday + 7) % 7
    let grid = TaskCalendarGrid(frame: .zero)
    grid.configure(
      dates: calendar.days,
      columns: 7,
      columnSpacing: 2,
      rowSpacing: 3,
      leading: leading,
      weekday: { [weak self] col in
        guard let self else { return (CalendarFlippedSurface(frame: .zero), 18) }
        let symbol = cal.veryShortStandaloneWeekdaySymbols[(col + cal.firstWeekday - 1) % 7]
        let lbl = self.makeLabel(symbol, font: .systemFont(ofSize: 10.5, weight: .medium), color: HaruColors.textTertiary, align: .center)
        return (lbl, 18)
      },
      cell: { [weak self] day, _ in
        guard let self else { return (CalendarFlippedSurface(frame: .zero), self?.touchSize ?? 28) }
        let selected = cal.isDate(day, inSameDayAs: self.calendar.date)
        let isToday = cal.isDateInToday(day)
        let matchesTask = self.isSelectedTaskDay(day)
        let busy = !self.planned(day, index: index, tasks: tasks).isEmpty || index.events[day] != nil
        let isTargeted = self.targetedDay.map { cal.isDate($0, inSameDayAs: day) } == true
        let title = day.formatted(date: .complete, time: .omitted)

        let cellHost = CalendarFlippedSurface(frame: .zero)
        let buttons = CalendarButtons(
          columns: 1,
          height: self.touchSize,
          gap: 0,
          items: [CalendarButtons.Item(
            title: day.formatted(.dateTime.day()),
            label: title,
            value: busy ? String(localized: "Has events") : String(localized: "No events"),
            selected: selected,
            current: isToday,
            focused: isTargeted || (matchesTask && !selected),
            interior: isTargeted || matchesTask,
            dots: busy || matchesTask ? 1 : 0,
            action: { [weak self] in self?.calendar.date = day }
          )]
        )
        let btnGrid = CalendarButtons.Grid(frame: .zero)
        btnGrid.apply(buttons, accent: Kind.tasks.tint, fill: Kind.tasks.tint, enabled: true, rightToLeft: false)
        cellHost.addSubview(btnGrid)

        var landing: MarkerView?
        if isTargeted {
          let l = Landing.make()
          cellHost.addSubview(l)
          landing = l
        }

        let drop = Region(handler: SpatialStringDropDelegate(
          onEntered: { [weak self] _ in
            self?.targetedDay = day
            self?.scheduleRender()
          },
          onUpdated: { _ in .move },
          onExited: { [weak self] in
            if self?.targetedDay.map({ cal.isDate($0, inSameDayAs: day) }) == true {
              self?.targetedDay = nil
              self?.scheduleRender()
            }
          },
          onPerform: { [weak self] values, _ in
            self?.scheduleDroppedTasks(values, on: day) ?? false
          }
        )).make()
        cellHost.addSubview(drop)

        cellHost.layoutHandler = { view in
          btnGrid.frame = view.bounds
          landing?.frame = view.bounds
          drop.frame = view.bounds
        }
        return (cellHost, self.touchSize)
      }
    )
    let size = grid.measure(width)
    grid.frame = CGRect(origin: .zero, size: size)
    return grid
  }

  // MARK: - Wide macOS Week & Month Grids

  #if os(macOS)
  private func buildWeekRanges(width: CGFloat, index: CalendarDayIndex) -> ScheduleSurface {
    let days = calendar.days
    guard !days.isEmpty else { return CalendarFlippedSurface(frame: .zero) }
    let rows = days.flatMap { index.tasks[$0] ?? [] }
    var seen = Set<UUID>()
    let ranges = rows.filter { $0.taskDate?.kind == .dayRange && seen.insert($0.id).inserted }
    let container = CalendarFlippedSurface(frame: .zero)
    let unit = width / CGFloat(days.count)
    var y: CGFloat = 0
    for task in ranges {
      let covered = days.indices.filter { i in index.tasks[days[i]]?.contains { $0.id == task.id } == true }
      guard let first = covered.first, let last = covered.last else { continue }
      let rowView = buildDayTaskRow(task, on: days[first], selectedID: selectedTask?.id, width: unit * CGFloat(last - first + 1))
      applyRoundedStyle(rowView, fill: Kind.tasks.tint.withAlphaComponent(0.14), stroke: nil, lineWidth: 0, radius: 5)
      rowView.frame = CGRect(x: unit * CGFloat(first), y: y, width: unit * CGFloat(last - first + 1), height: 28)
      container.addSubview(rowView)
      y += 31
    }
    container.frame = CGRect(x: 0, y: 0, width: width, height: max(0, y - 3))
    return container
  }

  private func buildExpandedWeekGrid(width: CGFloat, tasks: [Todo], index: CalendarDayIndex) -> ScheduleSurface {
    let cal = Calendar.current
    let days = calendar.days
    let container = CalendarFlippedSurface(frame: .zero)
    guard !days.isEmpty else { return container }
    let colW = width / CGFloat(days.count)
    var maxH: CGFloat = 280

    var colViews = [ScheduleSurface]()
    for (idx, day) in days.enumerated() {
      let isToday = cal.isDateInToday(day)
      let isTargeted = targetedDay.map { cal.isDate($0, inSameDayAs: day) } == true
      let events = dayEvents(on: day, index: index)
      let dayTasks = planned(day, index: index, tasks: tasks, targeted: isTargeted)
        .filter { $0.taskDate?.kind != .dayRange }

      let col = CalendarFlippedSurface(frame: .zero)
      let card = CalendarFlippedSurface(frame: .zero)
      let cardW = max(1, colW - 6)
      applyRoundedStyle(
        card,
        fill: isTargeted && dragCoordinator.localPayload == nil
          ? Kind.tasks.tint.withAlphaComponent(0.12)
          : isToday ? Kind.tasks.tint.withAlphaComponent(0.045) : HaruColors.primaryTone(opacity: 0.025),
        stroke: isTargeted
          ? Kind.tasks.tint
          : isToday ? Kind.tasks.tint.withAlphaComponent(0.32) : HaruColors.primaryTone(opacity: 0.06),
        lineWidth: isTargeted ? 1.5 : 1,
        radius: 8
      )

      var cy: CGFloat = 7
      let innerW = max(1, cardW - 14)

      let wkLbl = makeLabel(day.formatted(.dateTime.weekday(.abbreviated)), font: .systemFont(ofSize: 10.5, weight: .semibold), color: isToday ? Kind.tasks.tint : HaruColors.textSecondary)
      wkLbl.frame = CGRect(x: 7, y: cy, width: max(0, innerW - 22), height: 14)
      let dayLbl = makeLabel(day.formatted(.dateTime.day()), font: .monospacedDigitSystemFont(ofSize: 15, weight: isToday ? .bold : .medium), color: isToday ? Kind.tasks.tint : HaruColors.textPrimary)
      dayLbl.frame = CGRect(x: 7, y: cy + 15, width: max(0, innerW - 22), height: 18)
      let addTitle = String(localized: "Add task on \(day.formatted(date: .abbreviated, time: .omitted))")
      let addBtn = CalendarCommandButton(addTitle, symbol: "plus") { [weak self] in
        self?.w.openCalendarComposer(date: day)
      }
      addBtn.color(HaruColors.textSecondary)
      setButtonHelp(addBtn, addTitle)
      addBtn.frame = CGRect(x: cardW - 27, y: cy + 6, width: 20, height: 20)
      card.addSubview(wkLbl)
      card.addSubview(dayLbl)
      card.addSubview(addBtn)
      cy += 38

      let div = makeDivider(width: innerW)
      div.frame = CGRect(x: 7, y: cy, width: innerW, height: 1)
      card.addSubview(div)
      cy += 6

      for event in events {
        let accent = eventColor(event)
        let chip = CalendarFlippedSurface(frame: .zero)
        applyRoundedStyle(chip, fill: accent.withAlphaComponent(0.1), stroke: nil, lineWidth: 0, radius: 5)
        let stripe = CalendarFlippedSurface(frame: CGRect(x: 4, y: 4, width: 2, height: event.allDay ? 16 : 28))
        applyRoundedStyle(stripe, fill: accent, stroke: nil, lineWidth: 0, radius: 1)
        chip.addSubview(stripe)
        var ey: CGFloat = 4
        if !event.allDay {
          let tLbl = makeLabel(event.start.formatted(date: .omitted, time: .shortened), font: .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular), color: HaruColors.textSecondary)
          tLbl.frame = CGRect(x: 10, y: ey, width: max(0, innerW - 14), height: 12)
          chip.addSubview(tLbl)
          ey += 13
        }
        let titleLbl = makeLabel(event.title, font: .systemFont(ofSize: 11, weight: .medium), color: HaruColors.textPrimary)
        titleLbl.frame = CGRect(x: 10, y: ey, width: max(0, innerW - 14), height: 15)
        chip.addSubview(titleLbl)
        let chipH = ey + 19

        let dragWrap = CalendarDragItemView(
          content: chip,
          payload: { [weak self] in self?.eventDragPayload(event) ?? "" },
          onBegin: { [weak self] _ in
            guard let self else { return }
            let mins = max(15, Int(event.end.timeIntervalSince(event.start) / 60))
            self.dragCoordinator.beginEventDrag(payload: event.identifier, durationMinutes: mins, sourceScope: self.dragScope)
          },
          onEnd: { [weak self] ok in
            guard let self else { return }
            if self.dragCoordinator.activeEventPayload == event.identifier {
              self.dragCoordinator.endDrag(committed: ok)
            }
          }
        )
        dragWrap.frame = CGRect(x: 7, y: cy, width: innerW, height: chipH)
        card.addSubview(dragWrap)
        cy += chipH + 5
      }

      for task in dayTasks {
        let line = CalendarLine(
          style: .week,
          name: task.name,
          statusView: TaskCompletionButton(w: w, row: task, size: 10),
          statusEnabled: !task.trashed && !Privacy.shared.locked,
          hint: w.statePresentation(for: task).accessibilityHint,
          open: { [weak self] in self?.w.jump(task) }
        )
        let row = CalendarLine.Row(frame: .zero)
        row.apply(line, enabled: !Privacy.shared.locked)
        applyRoundedStyle(row, fill: HaruColors.primaryTone(opacity: 0.035), stroke: nil, lineWidth: 0, radius: 5)

        let dragWrap = CalendarDragItemView(
          content: row,
          payload: { task.referenceText },
          onBegin: { [weak self] size in
            guard let self else { return }
            self.dragCoordinator.beginTaskDrag(ids: [task.id], itemHeight: size.height, itemWidth: size.width, sourceKind: .other, sourceScope: self.dragScope)
          },
          onEnd: { [weak self] ok in self?.dragCoordinator.endDrag(committed: ok) }
        )
        dragWrap.contextMenuProvider = { [weak self] in
          let menu = NSMenu()
          menu.addItem(CalendarMenuItem(title: String(localized: "Due date")) { self?.w.present(.schedule, [task]) })
          return menu
        }

        let landing = CalendarLandingRow(id: task.id, content: dragWrap, height: line.height, spacing: 5)
        landing.update(enabled: isTargeted && dragCoordinator.activeTaskIDs.contains(task.id), moving: liftedIDs.contains(task.id))
        let lh = landing.effectiveHeight
        landing.frame = CGRect(x: 7, y: cy, width: innerW, height: lh)
        card.addSubview(landing)
        cy += lh
      }

      let colH = max(280, cy + 16)
      maxH = max(maxH, colH)
      card.frame = CGRect(x: 3, y: 0, width: cardW, height: colH)
      col.addSubview(card)

      let drop = Region(handler: SpatialStringDropDelegate(
        onEntered: { [weak self] _ in
          self?.targetedDay = day
          self?.scheduleRender()
        },
        onUpdated: { _ in .move },
        onExited: { [weak self] in
          if self?.targetedDay.map({ cal.isDate($0, inSameDayAs: day) }) == true {
            self?.targetedDay = nil
            self?.scheduleRender()
          }
        },
        onPerform: { [weak self] values, _ in
          self?.scheduleDroppedTasks(values, on: day) ?? false
        }
      )).make()
      col.addSubview(drop)
      col.layoutHandler = { view in
        card.frame = CGRect(x: 3, y: 0, width: max(1, view.bounds.width - 6), height: view.bounds.height)
        drop.frame = view.bounds
      }
      col.frame = CGRect(x: CGFloat(idx) * colW, y: 0, width: colW, height: colH)
      container.addSubview(col)
      colViews.append(col)
    }

    for col in colViews { col.frame.size.height = maxH }
    container.frame = CGRect(x: 0, y: 0, width: width, height: maxH)
    return container
  }

  private func buildExpandedMonthGrid(width: CGFloat, tasks: [Todo], index: CalendarDayIndex) -> ScheduleSurface {
    let cal = Calendar.current
    let leading = (cal.component(.weekday, from: calendar.interval?.start ?? calendar.date) - cal.firstWeekday + 7) % 7
    let grid = TaskCalendarGrid(frame: .zero)
    grid.configure(
      dates: calendar.days,
      columns: 7,
      columnSpacing: 4,
      rowSpacing: 4,
      leading: leading,
      weekday: { [weak self] col in
        guard let self else { return (CalendarFlippedSurface(frame: .zero), 18) }
        let sym = cal.shortStandaloneWeekdaySymbols[(col + cal.firstWeekday - 1) % 7]
        let lbl = self.makeLabel(sym, font: .systemFont(ofSize: 10.5, weight: .semibold), color: HaruColors.textSecondary)
        return (lbl, 18)
      },
      cell: { [weak self] day, _ in
        guard let self else { return (CalendarFlippedSurface(frame: .zero), 74) }
        let isToday = cal.isDateInToday(day)
        let isSelected = cal.isDate(day, inSameDayAs: self.calendar.date)
        let isTargeted = self.targetedDay.map { cal.isDate($0, inSameDayAs: day) } == true
        let events = self.dayEvents(on: day, index: index)
        let dayTasks = self.planned(day, index: index, tasks: tasks)
        let totalCount = events.count + dayTasks.count
        let overflowCount = max(0, totalCount - 3)

        let cell = CalendarTapSurface { [weak self] in self?.calendar.date = day }
        applyRoundedStyle(
          cell,
          fill: isTargeted
            ? Kind.tasks.tint.withAlphaComponent(0.14)
            : isSelected ? Kind.tasks.tint.withAlphaComponent(0.08)
            : isToday ? Kind.tasks.tint.withAlphaComponent(0.04)
            : HaruColors.primaryTone(opacity: 0.025),
          stroke: isTargeted
            ? Kind.tasks.tint
            : isSelected ? Kind.tasks.tint.withAlphaComponent(0.5)
            : isToday ? Kind.tasks.tint.withAlphaComponent(0.3)
            : HaruColors.primaryTone(opacity: 0.06),
          lineWidth: isTargeted ? 1.5 : 1,
          radius: 7
        )

        let dayLbl = self.makeLabel(
          day.formatted(.dateTime.day()),
          font: .monospacedDigitSystemFont(ofSize: 11.5, weight: isToday || isSelected ? .bold : .medium),
          color: isToday ? Kind.tasks.tint : HaruColors.textPrimary
        )
        cell.addSubview(dayLbl)

        var itemViews = [(ScheduleSurface, CGFloat)]()
        for event in events.prefix(2) {
          let accent = self.eventColor(event)
          let pill = CalendarFlippedSurface(frame: .zero)
          applyRoundedStyle(pill, fill: accent.withAlphaComponent(0.13), stroke: nil, lineWidth: 0, radius: 3.5)
          let lbl = self.makeLabel(event.title, font: .systemFont(ofSize: 10), color: HaruColors.textPrimary)
          pill.layoutHandler = { v in lbl.frame = CGRect(x: 3.5, y: 1, width: max(0, v.bounds.width - 7), height: max(0, v.bounds.height - 2)) }
          pill.addSubview(lbl)
          let dragWrap = CalendarDragItemView(
            content: pill,
            payload: { [weak self] in self?.eventDragPayload(event) ?? "" },
            onBegin: { [weak self] _ in
              guard let self else { return }
              let mins = max(15, Int(event.end.timeIntervalSince(event.start) / 60))
              self.dragCoordinator.beginEventDrag(payload: event.identifier, durationMinutes: mins, sourceScope: self.dragScope)
            },
            onEnd: { [weak self] ok in
              guard let self else { return }
              if self.dragCoordinator.activeEventPayload == event.identifier { self.dragCoordinator.endDrag(committed: ok) }
            }
          )
          cell.addSubview(dragWrap)
          itemViews.append((dragWrap, 15))
        }

        let maxTasks = max(0, 3 - min(2, events.count))
        for task in dayTasks.prefix(maxTasks) {
          let line = CalendarLine(style: .month, name: task.name)
          let row = CalendarLine.Row(frame: .zero)
          row.apply(line, enabled: !Privacy.shared.locked)
          let dragWrap = CalendarDragItemView(
            content: row,
            payload: { task.referenceText },
            onBegin: { [weak self] size in
              guard let self else { return }
              self.dragCoordinator.beginTaskDrag(ids: [task.id], itemHeight: size.height, itemWidth: size.width, sourceKind: .other, sourceScope: self.dragScope)
            },
            onEnd: { [weak self] ok in self?.dragCoordinator.endDrag(committed: ok) }
          )
          let landing = CalendarLandingRow(id: task.id, content: dragWrap, height: line.height, spacing: 3)
          landing.update(enabled: isTargeted && self.dragCoordinator.activeTaskIDs.contains(task.id), moving: self.liftedIDs.contains(task.id))
          cell.addSubview(landing)
          itemViews.append((landing, landing.effectiveHeight))
        }

        var overflowLbl: PanelLabel?
        if overflowCount > 0 {
          let lbl = self.makeLabel("+\(overflowCount)", font: .systemFont(ofSize: 9.5), color: HaruColors.textTertiary)
          cell.addSubview(lbl)
          overflowLbl = lbl
        }

        let drop = Region(handler: SpatialStringDropDelegate(
          onEntered: { [weak self] _ in
            self?.targetedDay = day
            self?.scheduleRender()
          },
          onUpdated: { _ in .move },
          onExited: { [weak self] in
            if self?.targetedDay.map({ cal.isDate($0, inSameDayAs: day) }) == true {
              self?.targetedDay = nil
              self?.scheduleRender()
            }
          },
          onPerform: { [weak self] values, _ in
            self?.scheduleDroppedTasks(values, on: day) ?? false
          }
        )).make()
        cell.addSubview(drop)

        cell.layoutHandler = { view in
          let w = max(0, view.bounds.width - 10)
          dayLbl.frame = CGRect(x: 5, y: 5, width: w, height: 15)
          var cy: CGFloat = 23
          for (item, h) in itemViews {
            item.frame = CGRect(x: 5, y: cy, width: w, height: h)
            cy += h + 2
          }
          overflowLbl?.frame = CGRect(x: 5, y: cy, width: w, height: 12)
          drop.frame = view.bounds
        }
        return (cell, 78)
      }
    )
    let size = grid.measure(width)
    grid.frame = CGRect(origin: .zero, size: size)
    return grid
  }
  #endif

  // MARK: - Day View (Compact Agenda & Timeline Mode)

  private func buildDayView(
    _ day: Date,
    showDayHeading: Bool,
    width: CGFloat,
    tasks: [Todo],
    index: CalendarDayIndex
  ) -> ScheduleSurface {
    let cal = Calendar.current
    let dayTasks = planned(day, index: index, tasks: tasks)
    let selectedID = selectedTask?.id
    let habits = w.habitRows(on: day, agenda: true)
    let events = dayEvents(on: day, index: index)
    let isToday = cal.isDateInToday(day)
    let isTargeted = targetedDay.map { cal.isDate($0, inSameDayAs: day) } == true

    let container = CalendarFlippedSurface(frame: .zero)
    var y: CGFloat = 0

    if showDayHeading || calendar.span == .day {
      let headH: CGFloat = 24
      var right = width
      let addTitle = String(localized: "Add task on \(day.formatted(date: .abbreviated, time: .omitted))")
      let addBtn = CalendarCommandButton(addTitle, symbol: "plus") { [weak self] in
        self?.w.openCalendarComposer(date: day)
      }
      addBtn.color(HaruColors.textSecondary)
      setButtonHelp(addBtn, String(localized: "Add task on this day"))
      addBtn.frame = CGRect(x: right - 24, y: y, width: 24, height: headH)
      container.addSubview(addBtn)
      right -= 28

      if calendar.span == .day {
        let modeBtn = CalendarCommandButton(
          timelineMode ? String(localized: "Compact agenda view") : String(localized: "Hourly timeline view"),
          symbol: timelineMode ? "list.bullet" : "clock"
        ) { [weak self] in
          self?.timelineMode.toggle()
          self?.scheduleRender()
        }
        modeBtn.color(timelineMode ? Kind.tasks.tint : HaruColors.textSecondary)
        setButtonHelp(modeBtn, timelineMode ? String(localized: "Switch to compact agenda") : String(localized: "Switch to hourly timeline"))
        modeBtn.frame = CGRect(x: right - 24, y: y, width: 24, height: headH)
        container.addSubview(modeBtn)
        right -= 28
      }

      if showDayHeading {
        let title = calendar.span == .day
          ? day.formatted(.dateTime.weekday(.wide))
          : day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        let lbl = makeLabel(title, font: .systemFont(ofSize: 12, weight: .semibold), color: isToday ? Kind.tasks.tint : HaruColors.textSecondary)
        lbl.frame = CGRect(x: 0, y: y + 3, width: max(0, right), height: 18)
        container.addSubview(lbl)
      }
      y += headH + 6
    }

    if calendar.span == .day && timelineMode {
      let untimedHabits = habits.filter { $0.plannedTime == nil }
      if !untimedHabits.isEmpty {
        let hView = buildHabitRows(untimedHabits, width: width)
        hView.frame = CGRect(x: 0, y: y, width: width, height: hView.frame.height)
        container.addSubview(hView)
        y += hView.frame.height + 6
      }
      let timelineHost = CalendarFlippedSurface(frame: .zero)
      let th = buildDayTimeline(
        in: timelineHost,
        width: width,
        day: day,
        events: events,
        tasks: dayTasks,
        habits: habits.filter { $0.plannedTime != nil }
      )
      timelineHost.frame = CGRect(x: 0, y: y, width: width, height: th)
      container.addSubview(timelineHost)
      y += th
    } else {
      if !habits.isEmpty {
        let hView = buildHabitRows(habits, width: width)
        hView.frame = CGRect(x: 0, y: y, width: width, height: hView.frame.height)
        container.addSubview(hView)
        y += hView.frame.height + 6
      }

      for event in events {
        let evView = buildAgendaEventRow(event, width: width)
        evView.frame = CGRect(x: 0, y: y, width: width, height: evView.frame.height)
        container.addSubview(evView)
        y += evView.frame.height + 6
      }

      let tasksSection = CalendarFlippedSurface(frame: .zero)
      var ty: CGFloat = 0
      for task in dayTasks {
        let rowView = buildDayTaskRow(task, on: day, selectedID: selectedID, width: width)
        let lineH: CGFloat = CalendarLine(style: .agenda, name: task.name).height
        let landing = CalendarLandingRow(id: task.id, content: rowView, height: lineH, spacing: 4)
        landing.update(enabled: isTargeted && dragCoordinator.activeTaskIDs.contains(task.id), moving: liftedIDs.contains(task.id))
        let lh = landing.effectiveHeight
        landing.frame = CGRect(x: 0, y: ty, width: width, height: lh)
        tasksSection.addSubview(landing)
        ty += lh
      }

      if dayTasks.isEmpty && events.isEmpty && habits.isEmpty {
        let empty = makeLabel(String(localized: "No events or scheduled tasks"), font: .systemFont(ofSize: 11.5), color: HaruColors.textTertiary)
        empty.frame = CGRect(x: 4, y: 2, width: max(0, width - 8), height: 18)
        tasksSection.addSubview(empty)
        ty = 24
      }

      let drop = Region(handler: SpatialStringDropDelegate(
        onEntered: { [weak self] _ in
          self?.targetedDay = day
          self?.scheduleRender()
        },
        onUpdated: { _ in .move },
        onExited: { [weak self] in
          if self?.targetedDay.map({ cal.isDate($0, inSameDayAs: day) }) == true {
            self?.targetedDay = nil
            self?.scheduleRender()
          }
        },
        onPerform: { [weak self] values, _ in
          self?.scheduleDroppedTasks(values, on: day) ?? false
        }
      )).make()
      tasksSection.addSubview(drop)
      tasksSection.frame = CGRect(x: 0, y: y, width: width, height: max(28, ty))
      drop.frame = tasksSection.bounds
      container.addSubview(tasksSection)
      y += tasksSection.frame.height
    }

    container.frame = CGRect(x: 0, y: 0, width: width, height: y)
    return container
  }

  private func buildHabitRows(_ habits: [HabitProgress], width: CGFloat) -> ScheduleSurface {
    let container = CalendarFlippedSurface(frame: .zero)
    var y: CGFloat = 0
    for habit in habits {
      let row = TimedHabitRow(w: w, progress: habit, time: habit.plannedTime ?? habit.date)
      row.frame = CGRect(x: 0, y: y, width: width, height: 30)
      container.addSubview(row)
      y += 34
    }
    container.frame = CGRect(x: 0, y: 0, width: width, height: max(0, y - 4))
    return container
  }

  private func buildAgendaEventRow(_ event: AppleCalendar.Appointment, width: CGFloat) -> ScheduleSurface {
    let accent = eventColor(event)
    let linked = event.task.flatMap { w.item($0) }
    let isSelected = event.task != nil && event.task == selectedTask?.id

    let card = CalendarFlippedSurface(frame: .zero)
    applyRoundedStyle(
      card,
      fill: isSelected ? Kind.tasks.tint.withAlphaComponent(0.14) : accent.withAlphaComponent(0.055),
      stroke: isSelected ? Kind.tasks.tint.withAlphaComponent(0.55) : nil,
      lineWidth: 1,
      radius: 6
    )

    let hasOptions = linked != nil && !event.allDay
    let rowW = max(1, width - 8 - (hasOptions ? 28 : 0))
    let agendaModel = NativeAgendaEvent(event: event, accent: accent, open: linked.map { task in
      { [weak self] in self?.w.receive(Kind.tasks.entityURL(task.id, canonical: true)) }
    })
    let measured = agendaModel.measure(rowW)
    let evRow = agendaModel.makeRow()
    evRow.frame = CGRect(x: 4, y: 4, width: rowW, height: measured.height)
    card.addSubview(evRow)

    if let task = linked, !event.allDay {
      let optBtn = makeEventOptionsButton(event: event, task: task)
      optBtn.frame = CGRect(x: width - 28, y: 4 + (measured.height - 24) / 2, width: 24, height: 24)
      card.addSubview(optBtn)
    }

    var totalH = measured.height + 8
    if resizingEventID == event.id, let task = linked, !event.allDay {
      let editor = buildBlockLengthEditor(event: event, task: task, width: max(1, width - 66))
      editor.frame = CGRect(x: 62, y: totalH, width: max(1, width - 66), height: editor.frame.height)
      card.addSubview(editor)
      totalH += editor.frame.height + 4
    }

    card.frame = CGRect(x: 0, y: 0, width: width, height: totalH)
    let dragWrap = CalendarDragItemView(
      content: card,
      payload: { [weak self] in self?.eventDragPayload(event) ?? "" },
      onBegin: { [weak self] _ in self?.dragCoordinator.beginEventDrag(payload: event.identifier) },
      onEnd: { [weak self] ok in
        guard let self else { return }
        if self.dragCoordinator.activeEventPayload == event.identifier {
          self.dragCoordinator.endDrag(committed: ok)
        }
      }
    )
    dragWrap.frame = card.frame
    return dragWrap
  }

  private func makeEventOptionsButton(event: AppleCalendar.Appointment, task: Todo) -> ScheduleSurface {
    #if os(macOS)
    let btn = CalendarCommandButton(String(localized: "Event options"), symbol: "ellipsis") { [weak self] in
      guard let self else { return }
      let menu = NSMenu()
      menu.addItem(CalendarMenuItem(title: String(localized: "Adjust duration…")) { [weak self] in
        self?.resizingEventID = self?.resizingEventID == event.id ? nil : event.id
        self?.scheduleRender()
      })
      if !self.calendar.reviews.contains(where: { $0.id == event.identifier }) {
        menu.addItem(CalendarMenuItem(title: String(localized: "Track edits on this device")) { [weak self] in
          self?.calendar.adopt(event, task: task)
        })
      }
      menu.popUp(positioning: nil, at: CGPoint(x: 0, y: 24), in: self.contentContainer)
    }
    btn.color(HaruColors.textSecondary)
    return btn
    #else
    let btn = UIButton(type: .system)
    btn.setImage(UIImage(systemName: "ellipsis"), for: .normal)
    btn.tintColor = HaruColors.textSecondary
    btn.accessibilityLabel = String(localized: "Event options")
    btn.showsMenuAsPrimaryAction = true
    var actions = [UIAction(title: String(localized: "Adjust duration…")) { [weak self] _ in
      self?.resizingEventID = self?.resizingEventID == event.id ? nil : event.id
      self?.scheduleRender()
    }]
    if !calendar.reviews.contains(where: { $0.id == event.identifier }) {
      actions.append(UIAction(title: String(localized: "Track edits on this device")) { [weak self] _ in
        self?.calendar.adopt(event, task: task)
      })
    }
    btn.menu = UIMenu(children: actions)
    return btn
    #endif
  }

  private func buildBlockLengthEditor(event: AppleCalendar.Appointment, task: Todo, width: CGFloat) -> ScheduleSurface {
    let container = CalendarFlippedSurface(frame: CGRect(x: 0, y: 0, width: width, height: 30))
    let currentMinutes = min(1440, max(1, Int(event.end.timeIntervalSince(event.start) / 60)))
    var minutes = currentMinutes

    let field = CalendarMinuteField(frame: .zero)
    field.configure(minutes: currentMinutes)
    let unit = makeLabel(String(localized: "min"), font: .systemFont(ofSize: 10.5), color: HaruColors.textTertiary)

    var applyBtn: CalendarCommandButton!
    field.onValue = { text in
      guard let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), (1...1440).contains(value) else {
        applyBtn?.isEnabled = false
        return
      }
      minutes = value
      applyBtn?.isEnabled = true
    }

    let decrement = {
      minutes = max(5, minutes - 5)
      field.setMinutes(minutes)
      applyBtn?.isEnabled = true
    }
    let increment = {
      minutes = min(1440, minutes + 5)
      field.setMinutes(minutes)
      applyBtn?.isEnabled = true
    }

    let minusBtn = CalendarCommandButton(String(localized: "Decrease duration"), symbol: "minus", invoke: decrement)
    minusBtn.color(HaruColors.textSecondary)
    let plusBtn = CalendarCommandButton(String(localized: "Increase duration"), symbol: "plus", invoke: increment)
    plusBtn.color(HaruColors.textSecondary)

    let commitDuration = { [weak self] in
      guard let self, (1...1440).contains(minutes) else { return }
      self.calendar.resize(event, task: task, minutes: minutes)
      self.resizingEventID = nil
      self.scheduleRender()
    }
    applyBtn = CalendarCommandButton(String(localized: "Apply"), invoke: commitDuration)
    applyBtn.label(String(localized: "Apply"), tint: Kind.tasks.tint)
    field.onCommit = {
      if applyBtn.isEnabled { commitDuration() }
    }

    let cancelBtn = CalendarCommandButton(String(localized: "Cancel")) { [weak self] in
      self?.resizingEventID = nil
      self?.scheduleRender()
    }
    cancelBtn.label(String(localized: "Cancel"), tint: HaruColors.textSecondary)

    field.frame = CGRect(x: 0, y: 4, width: 40, height: 22)
    unit.frame = CGRect(x: 42, y: 6, width: 18, height: 16)
    minusBtn.frame = CGRect(x: 64, y: 3, width: 24, height: 24)
    plusBtn.frame = CGRect(x: 88, y: 3, width: 24, height: 24)
    applyBtn.frame = CGRect(x: 116, y: 3, width: 48, height: 24)
    cancelBtn.frame = CGRect(x: 168, y: 3, width: 52, height: 24)

    for sub in [field, unit, minusBtn, plusBtn, applyBtn!, cancelBtn] { container.addSubview(sub) }
    return container
  }

  private func buildDayTaskRow(_ task: Todo, on day: Date, selectedID: UUID?, dueOnly: Bool = false, width: CGFloat) -> ScheduleSurface {
    let isCurrentTask = task.id == selectedID
    let isDueOnDay = task.date.map { Calendar.current.isDate($0, inSameDayAs: day) } == true
    let model = CalendarLine(
      style: .agenda,
      name: task.name,
      current: isCurrentTask,
      due: isDueOnDay,
      statusView: TaskCompletionButton(w: w, row: task, size: 14),
      statusEnabled: !task.trashed && !Privacy.shared.locked,
      hint: w.statePresentation(for: task).accessibilityHint,
      open: { [weak self] in self?.w.jump(task) },
      block: calendar.connected ? { [weak self] in self?.calendar.prepare(task, day: day) } : nil
    )
    let row = CalendarLine.Row(frame: .zero)
    row.apply(model, enabled: !Privacy.shared.locked)
    if isCurrentTask {
      applyRoundedStyle(
        row,
        fill: Kind.tasks.tint.withAlphaComponent(0.11),
        stroke: accessory ? nil : Kind.tasks.tint.withAlphaComponent(0.45),
        lineWidth: 1,
        radius: 6
      )
    }

    let dragWrap = CalendarDragItemView(
      content: row,
      payload: { dueOnly ? "haru-due|" + task.id.uuidString : task.referenceText },
      onBegin: { [weak self] size in
        guard let self else { return }
        if dueOnly { Regions.shared.dueID = task.id; return }
        self.dragCoordinator.beginTaskDrag(
          ids: [task.id],
          itemHeight: size.height,
          itemWidth: size.width,
          sourceKind: .other,
          sourceScope: self.dragScope
        )
      },
      onEnd: { [weak self] ok in
        if dueOnly {
          Regions.shared.dueID = nil
          Regions.shared.leave()
        } else {
          self?.dragCoordinator.endDrag(committed: ok)
        }
      }
    )

    #if os(macOS)
    dragWrap.contextMenuProvider = { [weak self] in
      let menu = NSMenu()
      menu.addItem(CalendarMenuItem(title: String(localized: "Due date")) { self?.w.present(.schedule, [task]) })
      return menu
    }
    dragWrap.frame = CGRect(x: 0, y: 0, width: width, height: model.height)
    return dragWrap
    #else
    let host = CalendarFlippedSurface(frame: CGRect(x: 0, y: 0, width: width, height: model.height))
    let dateBtn = CalendarDateActionButton(task: task, w: w)
    host.addSubview(dragWrap)
    host.addSubview(dateBtn)
    host.layoutHandler = { view in
      dragWrap.frame = view.bounds
      dateBtn.frame = CGRect(x: view.bounds.width - 32, y: (view.bounds.height - 28) / 2, width: 32, height: 28)
    }
    return host
    #endif
  }

  // MARK: - Hourly Day Timeline

  private func buildDayTimeline(
    in container: ScheduleSurface,
    width: CGFloat,
    day: Date,
    events: [AppleCalendar.Appointment],
    tasks: [Todo],
    habits: [HabitProgress]
  ) -> CGFloat {
    let cal = Calendar.current
    let startHour = 0, endHour = 24
    let hourHeight = CalendarPanel.hourHeight
    let gridHeight = CGFloat(endHour - startHour) * hourHeight
    let selectedID = selectedTask?.id
    let timedEvents = events.filter { !$0.allDay }
    let allDayEvents = events.filter(\.allDay)
    let dayStart = cal.startOfDay(for: day)
    let dayEnd = cal.dateInterval(of: .day, for: day)?.end ?? dayStart.addingTimeInterval(86400)

    func dateForY(_ y: CGFloat) -> Date {
      let clampedY = max(0, min(gridHeight - 13, y))
      let rawMinutes = Int((clampedY / hourHeight) * 60)
      let snap = DragDropTuning.calendarSnapMinutes
      let snapped = (rawMinutes / snap) * snap
      let totalMinutes = startHour * 60 + snapped
      return cal.date(bySettingHour: totalMinutes / 60, minute: totalMinutes % 60, second: 0, of: dayStart) ?? dayStart
    }

    func yForDate(_ date: Date) -> CGFloat {
      let comps = cal.dateComponents([.hour, .minute], from: date)
      let minutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
      return CGFloat(minutes - startHour * 60) / 60.0 * hourHeight
    }

    func taskHeight(_ start: Date, _ end: Date) -> CGFloat {
      let top = yForDate(max(dayStart, start))
      let bottom = end >= dayEnd ? gridHeight : yForDate(end)
      return max(26, bottom - top)
    }

    var y: CGFloat = 0

    // Accessory "All-day" header + drop target
    if accessory {
      let row = CalendarFlippedSurface(frame: CGRect(x: 0, y: y, width: width, height: Metrics.controlSize))
      if targetedDay == day {
        applyRoundedStyle(row, fill: Kind.tasks.tint.withAlphaComponent(0.12), stroke: nil, lineWidth: 0, radius: 4)
        let l = Landing.make()
        l.frame = row.bounds
        row.addSubview(l)
      }
      let lbl = makeLabel(String(localized: "All-day"), font: HaruTypography.input, color: HaruColors.textSecondary)
      lbl.frame = CGRect(x: 0, y: 2, width: max(0, width - Metrics.controlSize - 4), height: Metrics.controlSize - 4)
      let addBtn = CalendarCommandButton(String(localized: "Add task on this day"), symbol: "plus") { [weak self] in
        self?.w.openCalendarComposer(date: day)
      }
      addBtn.color(HaruColors.textSecondary)
      addBtn.frame = CGRect(x: width - Metrics.controlSize, y: 0, width: Metrics.controlSize, height: Metrics.controlSize)
      let drop = Region(handler: SpatialStringDropDelegate(
        onEntered: { [weak self] _ in self?.targetedDay = day; self?.scheduleRender() },
        onUpdated: { _ in .move },
        onExited: { [weak self] in
          if self?.targetedDay == day { self?.targetedDay = nil; self?.scheduleRender() }
        },
        onPerform: { [weak self] values, _ in self?.scheduleDroppedTasks(values, on: day) ?? false }
      )).make()
      drop.frame = row.bounds
      row.addSubview(lbl)
      row.addSubview(addBtn)
      row.addSubview(drop)
      container.addSubview(row)
      y += Metrics.controlSize + Metrics.rowSpacing
    }

    // All-day events, untimed habits, and due-only tasks
    let due = tasks.filter { $0.taskDate?.timed != true }
    let untimedHabits = accessory ? habits.filter { $0.plannedTime == nil } : []
    if !allDayEvents.isEmpty || !due.isEmpty || !untimedHabits.isEmpty {
      let allDayBox = CalendarFlippedSurface(frame: .zero)
      var ay: CGFloat = 0

      if !untimedHabits.isEmpty {
        let hv = buildHabitRows(untimedHabits, width: width)
        if ay > 0 { ay += Metrics.rowSpacing }
        hv.frame = CGRect(x: 0, y: ay, width: width, height: hv.frame.height)
        allDayBox.addSubview(hv)
        ay += hv.frame.height
      }

      for event in allDayEvents {
        if ay > 0 { ay += Metrics.rowSpacing }
        let accent = eventColor(event)
        let pill = CalendarFlippedSurface(frame: CGRect(x: 0, y: ay, width: width, height: 22))
        applyRoundedStyle(pill, fill: accent.withAlphaComponent(0.14), stroke: nil, lineWidth: 0, radius: 5)
        if accessory {
          let bar = CalendarFlippedSurface(frame: CGRect(x: 3, y: 3, width: 3, height: 16))
          applyRoundedStyle(bar, fill: accent, stroke: nil, lineWidth: 0, radius: 1.5)
          pill.addSubview(bar)
        }
        let lbl = makeLabel(event.title, font: .systemFont(ofSize: 11, weight: .medium), color: HaruColors.textPrimary)
        lbl.frame = CGRect(x: accessory ? 10 : 7, y: 3, width: max(0, width - 16), height: 16)
        pill.addSubview(lbl)
        allDayBox.addSubview(pill)
        ay += 22
      }

      if accessory {
        for task in due {
          let hidden = liftedIDs.contains(task.id)
          let rv = buildDayTaskRow(task, on: day, selectedID: selectedID, width: width)
          let h = CalendarLine(style: .agenda, name: task.name).height
          if ay > 0 { ay += Metrics.rowSpacing }
          rv.frame = CGRect(x: 0, y: ay, width: width, height: h)
          #if os(macOS)
          rv.alphaValue = hidden ? 0 : 1
          #else
          rv.alpha = hidden ? 0 : 1
          rv.isUserInteractionEnabled = !hidden
          #endif
          allDayBox.addSubview(rv)
          ay += h
        }
      } else if !due.isEmpty {
        let dueRows = DueRowsView(frame: .zero)
        let rowH = CalendarLine(style: .agenda, name: "").height
        dueRows.configure(tasks: due, rowHeight: rowH) { [weak self] task in
          self?.buildDayTaskRow(task, on: day, selectedID: selectedID, dueOnly: true, width: width) ?? CalendarFlippedSurface(frame: .zero)
        }
        let dh = dueRows.totalHeight
        dueRows.frame = CGRect(x: 0, y: ay, width: width, height: dh)
        allDayBox.addSubview(dueRows)
        ay += dh
      }

      let finalAllDayH = accessory ? min(Metrics.allDayLimit, ay) : ay
      if accessory {
        allDayBox.frame = CGRect(x: 0, y: 0, width: width, height: ay)
        let host = makeAllDayScrollHost(content: allDayBox, width: width, height: finalAllDayH)
        host.frame = CGRect(x: 0, y: y, width: width, height: finalAllDayH)
        container.addSubview(host)
        #if os(macOS) && HARU_BENCH
          probeAllDay = host
        #endif
      } else {
        allDayBox.frame = CGRect(x: 0, y: y, width: width, height: finalAllDayH)
        container.addSubview(allDayBox)
      }
      y += finalAllDayH + (accessory ? Metrics.sectionSpacing : 8)
    }

    // 24-Hour Grid
    let grid = CalendarFlippedSurface(frame: CGRect(x: 0, y: y, width: width, height: gridHeight))
    let hoursBg = ScheduleDrawing.hours(startHour..<endHour, pitch: hourHeight)
    hoursBg.frame = grid.bounds
    #if os(iOS)
    hoursBg.isUserInteractionEnabled = false
    #endif
    grid.addSubview(hoursBg)

    let dragged = timedTaskIDs.compactMap { w.item($0) }
    let snapStart: Date? = {
      guard case .timeBlockPreview(let target, let start, _, _) = timePreview,
        cal.isDate(target, inSameDayAs: day) else { return nil }
      return start
    }()
    let projected = snapStart.map { TaskDate.hourlyDrops(dragged, at: $0) } ?? []
    let datesByID = Dictionary(uniqueKeysWithValues: zip(dragged.map(\.id), projected))
    let timed = tasks.filter { $0.taskDate?.timed == true }
    let incoming = dragged.filter { row in
      guard let date = datesByID[row.id], date.start < dayEnd else { return false }
      return !timed.contains { $0.id == row.id }
    }
    let previewMinutes = dragCoordinator.activeEventDurationMinutes
      ?? (dragged.isEmpty ? 30 : dragged.reduce(0) { $0 + ($1.hourlyDrop(at: day).reservedMinutes ?? 0) })

    var columnItems = [HourColumns.Item]()

    // Timed tasks
    for task in timed + incoming {
      let projectedDate = datesByID[task.id]
      guard let date = projectedDate ?? (taskResize?.id == task.id ? taskResize?.date : task.taskDate) else { continue }
      let top = yForDate(max(date.start, dayStart))
      let h = taskHeight(date.start, date.due)

      let block = CalendarFlippedSurface(frame: .zero)
      applyRoundedStyle(
        block,
        fill: Kind.tasks.tint.withAlphaComponent(accessory && date.kind == .instant ? 0 : 0.12),
        stroke: nil,
        lineWidth: 0,
        radius: 5
      )
      let rowView = buildDayTaskRow(task, on: day, selectedID: selectedID, width: max(1, width - 50))
      block.addSubview(rowView)

      let indicator: CalendarFlippedSurface? = {
        if date.kind == .instant {
          let dot = CalendarFlippedSurface(frame: .zero)
          applyRoundedStyle(dot, fill: Kind.tasks.tint, stroke: nil, lineWidth: 0, radius: 3)
          return dot
        } else if accessory {
          let bar = CalendarFlippedSurface(frame: .zero)
          applyRoundedStyle(bar, fill: Kind.tasks.tint, stroke: nil, lineWidth: 0, radius: 1.5)
          return bar
        }
        return nil
      }()
      if let indicator { block.addSubview(indicator) }

      let topHandle: ScheduleSurface? = (date.kind == .timeRange && date.start >= dayStart)
        ? makeResizeHandle(task: task, leading: true, hourHeight: hourHeight) : nil
      let bottomHandle: ScheduleSurface? = (date.kind == .timeRange && date.due <= dayEnd)
        ? makeResizeHandle(task: task, leading: false, hourHeight: hourHeight) : nil
      if let topHandle { block.addSubview(topHandle) }
      if let bottomHandle { block.addSubview(bottomHandle) }

      let previewTimeLbl: PanelLabel? = projectedDate.map { d in
        let l = makeLabel(d.start.formatted(date: .omitted, time: .shortened), font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium), color: HaruColors.textSecondary, align: .right)
        block.addSubview(l)
        return l
      }

      let landing: MarkerView? = projectedDate != nil ? {
        let l = Landing.make()
        block.addSubview(l)
        return l
      }() : nil

      block.layoutHandler = { [accessory] view in
        let lead: CGFloat = accessory ? 8 : 0
        rowView.frame = CGRect(x: lead, y: 0, width: max(0, view.bounds.width - lead), height: view.bounds.height)
        if let indicator {
          if date.kind == .instant {
            indicator.frame = CGRect(x: 2, y: (view.bounds.height - 6) / 2, width: 6, height: 6)
          } else {
            indicator.frame = CGRect(x: 2, y: 4, width: 3, height: max(0, view.bounds.height - 8))
          }
        }
        topHandle?.frame = CGRect(x: (view.bounds.width - 44) / 2, y: 0, width: 44, height: 10)
        bottomHandle?.frame = CGRect(x: (view.bounds.width - 44) / 2, y: max(0, view.bounds.height - 10), width: 44, height: 10)
        previewTimeLbl?.frame = CGRect(x: max(0, view.bounds.width - 96), y: 4, width: 56, height: 16)
        landing?.frame = view.bounds
      }

      grid.addSubview(block)
      columnItems.append(HourColumns.Item(
        view: block,
        y: top,
        height: h,
        key: 0,
        id: "task:" + task.id.uuidString,
        hidden: liftedIDs.contains(task.id) && snapStart == nil
      ))
    }

    // Timed Apple Calendar events
    for event in timedEvents {
      let accent = eventColor(event)
      let proposed = movingEvent == event.identifier ? snapStart : nil
      let displayedStart = proposed ?? event.start
      let topY = max(0, yForDate(displayedStart))
      let baseMinutes = max(15, Int(event.end.timeIntervalSince(event.start) / 60))
      let displayMinutes = liveResizeMinutes[event.id] ?? baseMinutes
      let blockHeight = max(22, CGFloat(displayMinutes) / 60.0 * hourHeight)
      let stamp = accessory
        ? accessoryTimeRange(displayedStart, minutes: displayMinutes)
        : "\(displayedStart.formatted(date: .omitted, time: .shortened)) · \(displayMinutes)m"

      let drawing = ScheduleDrawing.event(event.title, detail: stamp, tint: accent, outlined: !accessory)
      let dragWrap = CalendarDragItemView(
        content: drawing,
        payload: { [weak self] in self?.eventDragPayload(event) ?? "" },
        onBegin: { [weak self] _ in
          guard let self else { return }
          self.dragCoordinator.beginEventDrag(payload: event.identifier, durationMinutes: displayMinutes, sourceScope: self.dragScope)
        },
        onEnd: { [weak self] ok in
          guard let self else { return }
          if self.dragCoordinator.activeEventPayload == event.identifier {
            self.dragCoordinator.endDrag(committed: ok)
          }
        }
      )

      let block = CalendarFlippedSurface(frame: .zero)
      block.addSubview(dragWrap)

      var resizeGrip: ScheduleTracking.Surface?
      if let taskID = event.task, let task = w.item(taskID) {
        let grip = ScheduleTracking.Surface(frame: .zero)
        ScheduleTracking(mode: .vertical) { [weak self] value, ended in
          guard let self else { return }
          let delta = Int((value.dy / hourHeight) * 60)
          let snap = DragDropTuning.calendarSnapMinutes
          let minutes = max(15, ((baseMinutes + delta) / snap) * snap)
          self.liveResizeMinutes[event.id] = ended ? nil : minutes
          if ended, !value.cancelled, minutes != baseMinutes {
            self.calendar.resize(event, task: task, minutes: minutes)
          }
          self.scheduleRender()
        }.mount(grip)
        block.addSubview(grip)
        resizeGrip = grip
      }

      let landing: MarkerView? = proposed != nil ? {
        let l = Landing.make()
        block.addSubview(l)
        return l
      }() : nil

      block.layoutHandler = { view in
        dragWrap.frame = view.bounds
        resizeGrip?.frame = CGRect(x: 0, y: max(0, view.bounds.height - 8), width: view.bounds.width, height: 8)
        landing?.frame = view.bounds
      }

      grid.addSubview(block)
      columnItems.append(HourColumns.Item(
        view: block,
        y: topY,
        height: blockHeight,
        key: 1,
        id: "event:" + event.identifier,
        hidden: false
      ))
    }

    // Timed habits
    for habit in habits {
      guard let originalTime = habit.plannedTime else { continue }
      let habitPayload = "haru-habit|" + habit.record.id + "|" + HabitGoal.dayKey(day)
      let proposed = movingHabit != nil && dragCoordinator.localPayload == habitPayload ? snapStart : nil
      let time = proposed ?? originalTime
      let durationMinutes = max(15, habit.record.habit?.duration ?? 30)
      let h = max(30, CGFloat(durationMinutes) * hourHeight / 60)

      let habitView = TimedHabitRow(w: w, progress: habit, time: time)
      applyRoundedStyle(habitView, fill: Kind.tasks.tint.withAlphaComponent(0.12), stroke: nil, lineWidth: 0, radius: 6)
      let dragWrap = CalendarDragItemView(
        content: habitView,
        payload: { habitPayload },
        onBegin: { [weak self] _ in
          guard let self else { return }
          self.dragCoordinator.beginHabitDrag(
            id: UUID(uuidString: habit.record.id) ?? UUID(),
            durationMinutes: durationMinutes,
            sourceScope: self.dragScope
          )
        },
        onEnd: { [weak self] ok in self?.dragCoordinator.endDrag(committed: ok) }
      )
      if proposed != nil {
        let l = Landing.make()
        l.frame = dragWrap.bounds
        dragWrap.addSubview(l)
      }
      grid.addSubview(dragWrap)
      columnItems.append(HourColumns.Item(
        view: dragWrap,
        y: max(0, yForDate(time)),
        height: h,
        key: 2,
        id: habitPayload,
        hidden: false
      ))
    }

    #if os(macOS)
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    #else
    let rtl = view.effectiveUserInterfaceLayoutDirection == .rightToLeft
    #endif
    HourColumns.layout(items: columnItems, in: grid.bounds, history: hourColumns, rtl: rtl)

    // Hourly drop target
    func updatePreview(_ loc: CGPoint) {
      let minutes = dragCoordinator.activeEventDurationMinutes ?? previewMinutes
      let start = dateForY(loc.y)
      let end = start.addingTimeInterval(TimeInterval(minutes * 60))
      DragCard.shared.inHours = true
      let movingID = dragCoordinator.activeEventPayload
      let conflict = tasks.contains { row in
        guard !timedTaskIDs.contains(row.id), let date = row.taskDate, date.kind == .timeRange else { return false }
        return date.start < end && date.due > start
      } || timedEvents.contains {
        $0.identifier != movingID && $0.start < end && $0.end > start
      }
      dragCoordinator.updateProposal(
        .timeBlockPreview(day: day, start: start, durationMinutes: minutes, hasConflict: conflict),
        from: dragScope
      )
    }

    let dropMarker = Region(handler: SpatialStringDropDelegate(
      onEntered: updatePreview,
      onUpdated: { loc in
        updatePreview(loc)
        return .move
      },
      onExited: { [weak self] in
        guard let self else { return }
        self.dragCoordinator.clearProposalIfMatching(from: self.dragScope) { proposal in
          if case .timeBlockPreview(let d, _, _, _) = proposal {
            return cal.isDate(d, inSameDayAs: day)
          }
          return false
        }
      },
      onPerform: { [weak self] values, loc in
        guard let self else { return false }
        let start = dateForY(loc.y)
        let local = self.dragCoordinator.localPayload != nil
        if local { self.dragCoordinator.beginSettlement() }
        let ok: Bool
        if let result = self.w.dropHabit(values, on: start, timed: true) {
          ok = result
        } else if let eventID = self.dragCoordinator.activeEventPayload {
          ok = self.calendar.moveEvent(identifier: eventID, to: start)
        } else {
          let dropped = self.w.droppedTasks(from: values, expandSelection: self.dragCoordinator.localPayload != nil)
          if dropped.isEmpty {
            ok = false
          } else {
            let dates = TaskDate.hourlyDrops(dropped, at: start)
            var changes = [String: TaskDate]()
            for (task, date) in zip(dropped, dates) { changes[task.id.uuidString] = date }
            ok = self.w.change(dropped, "schedule", .taskDates(changes), fromDrop: true)
          }
        }
        self.dragCoordinator.clearProposalIfMatching(from: self.dragScope) { _ in true }
        self.timePreview = .none
        self.timedTaskIDs = []
        if !local { self.dragCoordinator.endDrag(committed: ok) }
        self.scheduleRender()
        return ok
      }
    )).make()
    dropMarker.frame = grid.bounds
    grid.addSubview(dropMarker)

    container.addSubview(grid)
    return y + gridHeight
  }

  private func makeResizeHandle(task: Todo, leading: Bool, hourHeight: CGFloat) -> ScheduleSurface {
    func adjusted(_ offset: CGFloat) -> TaskDate? {
      guard let original = task.taskDate, original.kind == .timeRange else { return nil }
      let step = Double(DragDropTuning.calendarSnapMinutes)
      let seconds = (Double(offset / hourHeight) * 60 / step).rounded() * step * 60
      let start = leading ? original.start.addingTimeInterval(seconds) : original.start
      let end = leading ? original.due : original.due.addingTimeInterval(seconds)
      return start < end ? TaskDate(start, end: end, timed: true) : nil
    }
    let handle = CalendarFlippedSurface(frame: CGRect(x: 0, y: 0, width: 44, height: 10))
    let pill = CalendarFlippedSurface(frame: CGRect(x: 10, y: 3.5, width: 24, height: 3))
    applyRoundedStyle(pill, fill: Kind.tasks.tint.withAlphaComponent(0.6), stroke: nil, lineWidth: 0, radius: 1.5)
    let surface = ScheduleTracking.Surface(frame: handle.bounds)
    ScheduleTracking(mode: .vertical) { [weak self] drag, ended in
      guard let self else { return }
      let next = adjusted(drag.dy)
      self.taskResize = ended ? nil : next.map { (task.id, $0) }
      if ended, !drag.cancelled, let next, next != task.taskDate {
        _ = self.w.change([task], "schedule", .taskDate(next))
      }
      self.scheduleRender()
    }.mount(surface)
    handle.addSubview(pill)
    handle.addSubview(surface)
    return handle
  }

  // MARK: - iOS Unscheduled Tray

  #if os(iOS)
  private func buildUnscheduledSection(_ tasks: [Todo], width: CGFloat) -> ScheduleSurface {
    let container = CalendarFlippedSurface(frame: .zero)
    var y: CGFloat = 6

    let unscheduledTitle = String(localized: "Unscheduled tasks · \(tasks.count)")
    let toggle = CalendarCommandButton(
      unscheduledTitle,
      symbol: unscheduledExpanded ? "chevron.down" : "chevron.right"
    ) { [weak self] in
      self?.unscheduledExpanded.toggle()
      self?.scheduleRender()
    }
    toggle.label(unscheduledTitle, tint: unscheduledDropTargeted ? Kind.tasks.tint : HaruColors.textSecondary)
    toggle.accessibilityHint = unscheduledExpanded
      ? String(localized: "Hide unscheduled tasks")
      : String(localized: "Show unscheduled tasks")
    toggle.contentHorizontalAlignment = .leading
    toggle.frame = CGRect(x: 6, y: y, width: max(0, width - 12), height: 28)
    container.addSubview(toggle)
    y += 34

    if unscheduledExpanded {
      if tasks.isEmpty && !unscheduledDropTargeted {
        let hint = makeLabel(String(localized: "Drop a scheduled task here to unschedule it"), font: .systemFont(ofSize: 11.5), color: HaruColors.textTertiary)
        hint.frame = CGRect(x: 10, y: y, width: max(0, width - 20), height: 18)
        container.addSubview(hint)
        y += 22
      } else {
        for row in tasks {
          let line = CalendarLine(
            style: .tray,
            name: row.name,
            block: calendar.connected ? { [weak self] in
              guard let self else { return }
              self.calendar.prepare(row, day: self.calendar.date)
            } : nil
          )
          let rowView = CalendarLine.Row(frame: .zero)
          rowView.apply(line, enabled: !Privacy.shared.locked)
          applyRoundedStyle(rowView, fill: HaruColors.primaryTone(opacity: 0.035), stroke: nil, lineWidth: 0, radius: 6)

          let dragWrap = CalendarDragItemView(
            content: rowView,
            payload: { row.referenceText },
            onBegin: { [weak self] size in
              guard let self else { return }
              self.dragCoordinator.beginTaskDrag(ids: [row.id], itemHeight: size.height, itemWidth: size.width, sourceKind: .other, sourceScope: self.dragScope)
            },
            onEnd: { [weak self] ok in self?.dragCoordinator.endDrag(committed: ok) }
          )
          let landing = CalendarLandingRow(id: row.id, content: dragWrap, height: line.height, spacing: 3)
          landing.update(enabled: unscheduledDropTargeted && timedTaskIDs.contains(row.id), moving: liftedIDs.contains(row.id))
          let lh = landing.effectiveHeight
          landing.frame = CGRect(x: 6, y: y, width: max(0, width - 12), height: lh)
          container.addSubview(landing)
          y += lh
        }
      }
    }

    let drop = Region(handler: SpatialStringDropDelegate(
      onEntered: { [weak self] _ in self?.unscheduledDropTargeted = true; self?.scheduleRender() },
      onUpdated: { _ in .move },
      onExited: { [weak self] in self?.unscheduledDropTargeted = false; self?.scheduleRender() },
      onPerform: { [weak self] values, _ in
        guard let self else { return false }
        let dropped = self.w.droppedTasks(from: values, expandSelection: self.dragCoordinator.localPayload != nil)
        let scheduled = dropped.filter { $0.scheduledStart != nil }
        guard !scheduled.isEmpty else { return false }
        var spec = TaskMoveSpec()
        spec.schedule = .clear
        let ids = scheduled.map(\.id)
        let ok = self.w.commitTaskDrop(scheduled, spec: spec, actionLabel: "schedule") { [weak self] success in
          guard let self else { return }
          if success { self.trayOrder = ids + self.trayOrder.filter { !ids.contains($0) } }
          self.returning.removeAll { ids.contains($0.id) }
          self.scheduleRender()
        }
        if ok { self.returning.append(contentsOf: scheduled) }
        return ok
      }
    )).make()
    container.addSubview(drop)
    container.frame = CGRect(x: 0, y: 0, width: width, height: y + 6)
    drop.frame = CGRect(x: 0, y: 0, width: width, height: y + 50)
    return container
  }
  #endif

  // MARK: - Pending Calendar Reviews

  private func changeSummary(_ fields: TaskAccess.CalendarFields) -> String {
    "\(fields.title) · \(fields.start.formatted()) · \(fields.minutes) min"
  }

  private func buildCalendarChanges(width: CGFloat) -> ScheduleSurface {
    let card = CalendarFlippedSurface(frame: .zero)
    applyRoundedStyle(card, fill: HaruColors.statusWaiting.withAlphaComponent(0.07), stroke: nil, lineWidth: 0, radius: 8)
    let innerW = max(1, width - 20)
    var y: CGFloat = 10

    let changes = pendingReviews
    if !changes.isEmpty {
      let heading = makeLabel(String(localized: "Review changes"), font: .systemFont(ofSize: 12.5, weight: .semibold), color: HaruColors.textPrimary)
      heading.frame = CGRect(x: 10, y: y, width: innerW, height: 18)
      card.addSubview(heading)
      y += 24

      for review in changes {
        let name = w.item(review.link.id)?.name ?? String(localized: "Unavailable task")
        let titleLbl = makeLabel(name, font: .systemFont(ofSize: 12, weight: .semibold), color: HaruColors.textPrimary)
        titleLbl.frame = CGRect(x: 10, y: y, width: innerW, height: 16)
        card.addSubview(titleLbl)
        y += 20

        if let row = w.item(review.link.id), let fields = review.event, review.decision.status != "inactive" {
          if review.decision.status == "conflict" {
            let warn = makeWrappingLabel(String(localized: "Both changed. Choose which version to keep."), font: HaruTypography.supporting, color: HaruColors.statusWaiting)
            let wh = measureHeight(warn, width: innerW)
            warn.frame = CGRect(x: 10, y: y, width: innerW, height: wh)
            card.addSubview(warn)
            y += wh + 4
          }
          if let proposed = review.decision.proposed, review.writable, review.decision.status != "event" {
            let summary = String(localized: "From Tasks · \(changeSummary(proposed))")
            let lbl = makeWrappingLabel(summary, font: HaruTypography.supporting, color: HaruColors.textSecondary)
            let lh = measureHeight(lbl, width: innerW)
            lbl.frame = CGRect(x: 10, y: y, width: innerW, height: lh)
            card.addSubview(lbl)
            y += lh + 4

            let btn = CalendarCommandButton(String(localized: "Update calendar event")) { [weak self] in
              self?.calendar.resolve(review, task: row, useCalendar: false) { _ in nil }
            }
            btn.label(String(localized: "Update calendar event"), tint: Kind.tasks.tint)
            btn.isEnabled = !w.hasDrafts
            btn.frame = CGRect(x: 10, y: y, width: innerW, height: 24)
            card.addSubview(btn)
            y += 28
          }
          if review.decision.status != "task" {
            let summary = String(localized: "From Calendar · \(changeSummary(fields))")
            let lbl = makeWrappingLabel(summary, font: HaruTypography.supporting, color: HaruColors.textSecondary)
            let lh = measureHeight(lbl, width: innerW)
            lbl.frame = CGRect(x: 10, y: y, width: innerW, height: lh)
            card.addSubview(lbl)
            y += lh + 4

            let btn = CalendarCommandButton(String(localized: "Use event title, time and duration")) { [weak self] in
              guard let self else { return }
              self.calendar.resolve(review, task: row, useCalendar: true) { event in
                guard self.w.change([row], "importBlock", .block(event)) else { return nil }
                return self.w.item(row.id)
              }
            }
            btn.label(String(localized: "Use event title, time and duration"), tint: Kind.tasks.tint)
            btn.isEnabled = !w.hasDrafts
            btn.frame = CGRect(x: 10, y: y, width: innerW, height: 24)
            card.addSubview(btn)
            y += 28
          } else if !review.writable || review.decision.proposed == nil {
            let msg = makeWrappingLabel(String(localized: "This block can’t be updated. Unlink it to keep the event unchanged."), font: HaruTypography.supporting, color: HaruColors.textSecondary)
            let mh = measureHeight(msg, width: innerW)
            msg.frame = CGRect(x: 10, y: y, width: innerW, height: mh)
            card.addSubview(msg)
            y += mh + 4
          }
        } else {
          let msgText = review.decision.status == "inactive"
            ? String(localized: "Task closed or occurrence ended. The event is unchanged.")
            : String(localized: "Event removed, unavailable or no longer a supported time block. The task is unchanged.")
          let msg = makeWrappingLabel(msgText, font: HaruTypography.supporting, color: HaruColors.textSecondary)
          let mh = measureHeight(msg, width: innerW)
          msg.frame = CGRect(x: 10, y: y, width: innerW, height: mh)
          card.addSubview(msg)
          y += mh + 4

          let unlinkBtn = CalendarCommandButton(String(localized: "Unlink block")) { [weak self] in
            self?.calendar.unlink(review)
          }
          unlinkBtn.label(String(localized: "Unlink block"), tint: Kind.tasks.tint)
          unlinkBtn.frame = CGRect(x: 10, y: y, width: innerW, height: 24)
          card.addSubview(unlinkBtn)
          y += 28
        }

        let div = makeDivider(width: innerW)
        div.frame = CGRect(x: 10, y: y, width: innerW, height: 1)
        card.addSubview(div)
        y += 8
      }
    }

    let trackedTitle = String(localized: "Tracked blocks (\(calendar.reviews.count))")
    let trackedBtn = CalendarCommandButton(
      trackedTitle,
      symbol: trackedBlocksExpanded ? "chevron.down" : "chevron.right"
    ) { [weak self] in
      self?.trackedBlocksExpanded.toggle()
      self?.scheduleRender()
    }
    trackedBtn.label(trackedTitle, tint: HaruColors.textSecondary)
    trackedBtn.frame = CGRect(x: 10, y: y, width: innerW, height: 22)
    card.addSubview(trackedBtn)
    y += 26

    if trackedBlocksExpanded {
      for review in calendar.reviews {
        let rowName = w.item(review.link.id)?.name ?? String(localized: "Unavailable task")
        let lbl = makeLabel(rowName, font: HaruTypography.supporting, color: HaruColors.textPrimary)
        lbl.frame = CGRect(x: 10, y: y, width: max(0, innerW - 64), height: 18)
        let unlink = CalendarCommandButton(String(localized: "Unlink")) { [weak self] in
          self?.calendar.unlink(review)
        }
        unlink.label(String(localized: "Unlink"), tint: Kind.tasks.tint)
        unlink.frame = CGRect(x: 10 + innerW - 58, y: y - 2, width: 58, height: 22)
        card.addSubview(lbl)
        card.addSubview(unlink)
        y += 22
        if let fields = review.event {
          let dateLbl = makeLabel(fields.start.formatted(), font: .systemFont(ofSize: 10.5), color: HaruColors.textTertiary)
          dateLbl.frame = CGRect(x: 10, y: y, width: innerW, height: 14)
          card.addSubview(dateLbl)
          y += 18
        }
      }
      let note = makeWrappingLabel(String(localized: "Unlinking stops tracking edits and keeps both items."), font: .systemFont(ofSize: 10.5), color: HaruColors.textTertiary)
      let nh = measureHeight(note, width: innerW)
      note.frame = CGRect(x: 10, y: y, width: innerW, height: nh)
      card.addSubview(note)
      y += nh + 4
    }

    card.frame = CGRect(x: 0, y: 0, width: width, height: y + 6)
    return card
  }

  // MARK: - Block Editor Sheet

  private func syncDraftSheet() {
    guard let draft = calendar.draft else {
      if presentedDraftID != nil {
        presentedDraftID = nil
        #if os(macOS)
        if let sheet = presentedDraftSheet, let host = sheet.sheetParent { host.endSheet(sheet) }
        presentedDraftSheet = nil
        #else
        presentedDraftController?.dismiss(animated: true)
        presentedDraftController = nil
        #endif
      }
      return
    }
    guard presentedDraftID != draft.id else { return }
    presentedDraftID = draft.id

    var working = draft
    let controller = TaskFormController()
    controller.form.label(draft.task.name, heading: true)

    let calendars = calendar.calendars
    if !calendars.isEmpty {
      let names = calendars.map { "\($0.title) (\($0.source.title))" }
      let idx = calendars.firstIndex { $0.calendarIdentifier == working.destination } ?? 0
      controller.form.choice(String(localized: "Calendar"), names, index: idx) { chosen in
        if calendars.indices.contains(chosen) {
          working.destination = calendars[chosen].calendarIdentifier
        }
      }
    }

    controller.form.label(String(localized: "Start"))
    let startPicker = HaruDatePicker(
      label: String(localized: "Start"),
      date: working.start,
      includeTime: true,
      variant: .subtle,
      scale: .compact,
      calendar: .current
    ) { working.start = $0 }
    startPicker.translatesAutoresizingMaskIntoConstraints = false
    controller.form.append(startPicker)

    controller.form.label(String(localized: "Duration (minutes)"))
    controller.form.text(String(localized: "Minutes"), value: String(working.minutes)) { text in
      if let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), (1...1440).contains(value) {
        working.minutes = value
      }
    }

    controller.form.label(String(localized: "The event shares the task title and link. Review later edits here before applying them to either app."))

    if let error = calendar.error {
      controller.form.label(error)
    }

    controller.form.button(String(localized: "Add event"), primary: true) { [weak self] in
      self?.calendar.save(working)
    }
    controller.form.button(String(localized: "Cancel")) { [weak self] in
      self?.calendar.draft = nil
      self?.calendar.error = nil
    }
    controller.closeAction = { [weak self] in
      self?.calendar.draft = nil
      self?.calendar.error = nil
    }

    #if os(macOS)
    controller.preferredContentSize = CGSize(width: 420, height: 390)
    if let hostWindow = window {
      let sheet = NSWindow(contentViewController: controller)
      presentedDraftSheet = sheet
      hostWindow.beginSheet(sheet) { [weak self] _ in
        self?.presentedDraftSheet = nil
        self?.presentedDraftID = nil
      }
    }
    #else
    let nav = UINavigationController(rootViewController: controller)
    controller.title = String(localized: "Time block")
    controller.navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel,
      primaryAction: UIAction { [weak self] _ in
        self?.calendar.draft = nil
        self?.calendar.error = nil
      }
    )
    controller.navigationItem.rightBarButtonItem = UIBarButtonItem(
      title: String(localized: "Add event"),
      style: .done,
      target: nil,
      action: nil
    )
    controller.navigationItem.rightBarButtonItem?.primaryAction = UIAction { [weak self] _ in
      self?.calendar.save(working)
    }
    presentedDraftController = nav
    present(nav, animated: true)
    #endif
  }

  // MARK: - Native Style Helpers

  private func makeLabel(_ text: String, font: PanelFont, color: HaruColors.Native, align: NSTextAlignment = .natural) -> PanelLabel {
    let label = PanelLabel()
    #if os(macOS)
    label.stringValue = text
    label.isEditable = false
    label.isSelectable = false
    label.isBordered = false
    label.drawsBackground = false
    label.maximumNumberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.alignment = align
    #else
    label.text = text
    label.numberOfLines = 1
    label.lineBreakMode = .byTruncatingTail
    label.textAlignment = align
    #endif
    label.font = font
    label.textColor = color
    return label
  }

  private func makeWrappingLabel(_ text: String, font: PanelFont, color: HaruColors.Native) -> PanelLabel {
    let label = PanelLabel()
    #if os(macOS)
    label.stringValue = text
    label.isEditable = false
    label.isSelectable = false
    label.isBordered = false
    label.drawsBackground = false
    label.maximumNumberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    #else
    label.text = text
    label.numberOfLines = 0
    label.lineBreakMode = .byWordWrapping
    #endif
    label.font = font
    label.textColor = color
    return label
  }

  private func measureHeight(_ label: PanelLabel, width: CGFloat) -> CGFloat {
    guard width > 0 else { return 16 }
    #if os(macOS)
    let rect = (label.stringValue as NSString).boundingRect(
      with: CGSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: label.font ?? NSFont.systemFont(ofSize: 12)]
    )
    return max(16, ceil(rect.height))
    #else
    return max(16, ceil(label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
    #endif
  }

  private func makeDivider(width: CGFloat) -> ScheduleSurface {
    let line = CalendarFlippedSurface(frame: CGRect(x: 0, y: 0, width: width, height: 1))
    applyRoundedStyle(line, fill: HaruColors.borderSubtle.withAlphaComponent(0.6), stroke: nil, lineWidth: 0, radius: 0)
    return line
  }

  private func applyRoundedStyle(
    _ view: ScheduleSurface,
    fill: HaruColors.Native,
    stroke: HaruColors.Native?,
    lineWidth: CGFloat,
    radius: CGFloat
  ) {
    #if os(macOS)
    view.wantsLayer = true
    view.layer?.backgroundColor = fill.cgColor
    view.layer?.cornerRadius = radius
    view.layer?.borderColor = stroke?.cgColor
    view.layer?.borderWidth = stroke == nil ? 0 : lineWidth
    #else
    view.backgroundColor = fill
    view.layer.cornerRadius = radius
    view.layer.borderColor = stroke?.cgColor
    view.layer.borderWidth = stroke == nil ? 0 : lineWidth
    #endif
  }

  private func applyPillBackground(_ view: ScheduleSurface, color: HaruColors.Native, radius: CGFloat) {
    applyRoundedStyle(view, fill: color, stroke: nil, lineWidth: 0, radius: radius)
  }

  private func makeAllDayScrollHost(content: ScheduleSurface, width: CGFloat, height: CGFloat) -> ScheduleSurface {
    let host = CalendarFlippedSurface(frame: CGRect(x: 0, y: 0, width: width, height: height))
    #if os(macOS)
    let scroll = NSScrollView(frame: host.bounds)
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    scroll.borderType = .noBorder
    scroll.documentView = content
    host.addSubview(scroll)
    #else
    let scroll = UIScrollView(frame: host.bounds)
    scroll.backgroundColor = .clear
    scroll.showsVerticalScrollIndicator = false
    scroll.alwaysBounceVertical = content.bounds.height > height + 0.5
    scroll.delaysContentTouches = false
    scroll.contentSize = CGSize(width: width, height: content.bounds.height)
    scroll.addSubview(content)
    host.addSubview(scroll)
    #endif
    return host
  }
}

// MARK: - Private Native Helpers

#if os(macOS)
private final class CalendarMinuteField: NSTextField, NSTextFieldDelegate {
  var onValue: ((String) -> Void)?
  var onCommit: (() -> Void)?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isEditable = true
    isSelectable = true
    isBordered = true
    bezelStyle = .roundedBezel
    drawsBackground = true
    font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
    alignment = .right
    textColor = HaruColors.textPrimary
    setAccessibilityLabel(String(localized: "Duration"))
    delegate = self
  }

  required init?(coder: NSCoder) { nil }

  func configure(minutes: Int) { stringValue = String(minutes) }
  func setMinutes(_ minutes: Int) { stringValue = String(minutes) }

  func controlTextDidChange(_ obj: Notification) {
    guard (currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
    onValue?(stringValue)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    if commandSelector == #selector(NSResponder.insertNewline(_:)) {
      onCommit?()
      return true
    }
    return false
  }
}
#else
private final class CalendarMinuteField: UITextField, UITextFieldDelegate {
  var onValue: ((String) -> Void)?
  var onCommit: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    borderStyle = .roundedRect
    font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
    textAlignment = .right
    textColor = HaruColors.textPrimary
    keyboardType = .numberPad
    returnKeyType = .done
    accessibilityLabel = String(localized: "Duration")
    delegate = self
    addTarget(self, action: #selector(changed), for: .editingChanged)
  }

  required init?(coder: NSCoder) { nil }

  func configure(minutes: Int) { text = String(minutes) }
  func setMinutes(_ minutes: Int) { text = String(minutes) }

  @objc private func changed() {
    guard markedTextRange == nil else { return }
    onValue?(text ?? "")
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    guard markedTextRange == nil else { return false }
    onCommit?()
    return true
  }
}
#endif

@MainActor private final class CalendarFlippedSurface: ScheduleSurface {
  var layoutHandler: ((CalendarFlippedSurface) -> Void)?
  #if os(macOS)
  override var isFlipped: Bool { true }
  override func layout() { super.layout(); layoutHandler?(self) }
  #else
  override func layoutSubviews() { super.layoutSubviews(); layoutHandler?(self) }
  #endif
}

@MainActor private final class CalendarTapSurface: ScheduleSurface {
  var layoutHandler: ((CalendarTapSurface) -> Void)?
  private let onTap: () -> Void

  init(onTap: @escaping () -> Void) {
    self.onTap = onTap
    super.init(frame: .zero)
    #if os(iOS)
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
    addGestureRecognizer(tap)
    #endif
  }
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
  override var isFlipped: Bool { true }
  override func layout() { super.layout(); layoutHandler?(self) }
  override func mouseUp(with event: NSEvent) {
    let p = convert(event.locationInWindow, from: nil)
    if bounds.contains(p) { onTap() }
  }
  #else
  override func layoutSubviews() { super.layoutSubviews(); layoutHandler?(self) }
  @objc private func handleTap() { onTap() }
  #endif
}

#if os(macOS)
private final class CalendarMenuItem: NSMenuItem {
  private let performAction: () -> Void
  init(title: String, symbol: String? = nil, destructive: Bool = false, action: @escaping () -> Void) {
    self.performAction = action
    super.init(title: title, action: #selector(invoke), keyEquivalent: "")
    self.target = self
    if let symbol {
      self.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    }
    if destructive {
      self.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.systemRed])
    }
  }
  required init(coder: NSCoder) { fatalError("Programmatic menu item") }
  @objc private func invoke() { performAction() }
}
#endif
#endif
