#if TASKS
import Combine
#if os(macOS)
import AppKit
typealias ScheduleGridBase = NSView
#else
import UIKit
typealias ScheduleGridBase = UIViewController
#endif

/// Keep the document viewport-sized, even for a timeline spanning decades.
final class ScheduleGrid: ScheduleGridBase {
  private let w: TaskList
  private var marks: [ScheduleMark]
  private var unscheduled: Int
  private let open: (Todo) -> Void
  private let openProject: ((CollectionRecord) -> Void)?
  private let initialZoom: ScheduleZoom?
  private let calendar = Calendar.current
  private var zoom: CGFloat?
  private let positionKey: String
  private var anchor = Date()
  private var fraction: CGFloat = 0.5
  private let proxy = ScheduleScrollProxy()
  private var live = CGPoint.zero
  private var horizontal: CGFloat { live.x }
  private var lanes: ScheduleLayout?
  private var collapsed = Set<String>()
  private var settling: ScheduleDrag? { didSet { schedule() } }
  private var drag: ScheduleDrag? {
    didSet {
      if drag == nil { edgeTimer?.cancel(); edgeTimer = nil }
      else if edgeTimer == nil { startEdgeScroll() }
      schedule()
    }
  }
  private var edgeTimer: Task<Void, Never>?
  private var cancelled = false
  private var magnification: CGFloat = 1
  private let radius: CGFloat = 100_000
  #if os(macOS)
    private let pitch: CGFloat = 34
    private var root: NSView { self }
    private var picker: NSPopover?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func layout() { super.layout(); render() }
  #else
    private let pitch: CGFloat = 44
    private var root: UIView { view }
    override func viewDidLoad() { super.viewDidLoad(); install() }
    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); render() }
    override var canBecomeFirstResponder: Bool { true }
  #endif

  private let viewport = TaskViewportController()
  private let receiver = CalendarDragSurface(frame: .zero)
  private let insertion = ScheduleTracking.Surface(frame: .zero)
  private var blocks = [String: ScheduleBlockView]()
  private var groups = [String: CalendarCommandButton]()
  private var axisView: NativeDrawing?
  private var headerView: NativeDrawing?
  private var previewView: NativeDrawing?
  private var lastAxis: ScheduleAxis?
  private var lastStrip: ScheduleAxisView?
  private var boundsRect = CGRect.zero
  private var currentAxis: ScheduleAxis?
  private var scaleDays: CGFloat = 31
  private var modelChanged = false
  private var subscription: AnyCancellable?
  private var queued = false
  private var rendering = false
  private lazy var dateButton = CalendarCommandButton("") { [weak self] in self?.chooseDate() }
  private lazy var previous = CalendarCommandButton(String(localized: "Previous"), symbol: "chevron.left") { [weak self] in self?.page(-1) }
  private lazy var today = CalendarCommandButton(String(localized: "Today")) { [weak self] in self?.jumpTo(.now) }
  private lazy var nextButton = CalendarCommandButton(String(localized: "Next"), symbol: "chevron.right") { [weak self] in self?.page(1) }
  private lazy var zoomButton = CalendarCommandButton("") { [weak self] in self?.chooseZoom() }
  private lazy var arrangeButton = CalendarCommandButton("") { [weak self] in self?.arrangeTasks() }

  init(w: TaskList, marks: [ScheduleMark], unscheduled: Int, open: @escaping (Todo) -> Void,
       openProject: ((CollectionRecord) -> Void)? = nil, initialZoom: ScheduleZoom? = nil) {
    self.w = w
    self.marks = marks
    self.unscheduled = unscheduled
    self.open = open
    self.openProject = openProject
    self.initialZoom = initialZoom
    positionKey = openProject == nil ? w.viewPlaceKey : "portfolio"
    if let saved = w.timelinePositions[positionKey] {
      anchor = saved.date
      collapsed = saved.collapsed
    }
    #if os(macOS)
      super.init(frame: .zero)
      install()
    #else
      super.init(nibName: nil, bundle: nil)
    #endif
  }
  required init?(coder: NSCoder) { nil }

  /// Replaces externally owned marks (project roadmaps) without recreating the
  /// grid, so zoom, anchor and scroll position survive project changes.
  func updateMarks(_ marks: [ScheduleMark], unscheduled: Int = 0) {
    guard self.marks != marks || self.unscheduled != unscheduled else { return }
    self.marks = marks
    self.unscheduled = unscheduled
    modelChanged = false
    lastAxis = nil
    schedule()
  }

  private func install() {
    #if os(iOS)
      addChild(viewport)
      view.backgroundColor = HaruColors.surfaceBase
    #endif
    root.addSubview(viewport.view)
    #if os(iOS)
      viewport.didMove(toParent: self)
    #endif
    viewport.canvas.addSubview(receiver)
    receiver.addSubview(insertion)
    let drop = Region(handler: SpatialStringDropDelegate(onEntered: { _ in }, onUpdated: { _ in .move },
      onExited: {}, onPerform: { [weak self] strings, point in self?.drop(strings, at: point) == true })).make()
    #if os(macOS)
      drop.autoresizingMask = [.width, .height]
    #else
      drop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    #endif
    receiver.addSubview(drop)
    for item in [dateButton, previous, today, nextButton, zoomButton, arrangeButton] {
      root.addSubview(item)
      #if os(macOS)
        item.font = .systemFont(ofSize: 12, weight: .medium)
      #else
        item.titleLabel?.font = .preferredFont(forTextStyle: .callout)
        item.titleLabel?.adjustsFontSizeToFitWidth = true
      #endif
    }
    subscription = w.objectWillChange.sink { [weak self] _ in self?.modelChanged = true; self?.schedule() }
  }

  private func schedule() {
    guard !queued else { return }
    queued = true
    DispatchQueue.main.async { [weak self] in self?.queued = false; self?.render() }
  }

  private func startEdgeScroll() {
    edgeTimer = Task { [weak self] in
      while !Task.isCancelled {
        do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
        guard let self, let drag else { return }
        let step = drag.direction(width: boundsRect.width)
        if step != 0 { scrollTo(horizontal + step * 9, live.y, boundsRect, proxy) }
      }
    }
  }

  private func render() {
    guard !rendering, root.bounds.width > 0, root.bounds.height > 82 else { return }
    rendering = true
    defer { rendering = false }
    let size = CGSize(width: root.bounds.width, height: root.bounds.height - 82)
    let preset = initialZoom ?? (size.width < 560 ? ScheduleZoom.week : .month)
    let saved = openProject == nil ? w.timelineScale : nil
    let baseDays = ScheduleZoom.visibleDays(zoom ?? CGFloat(saved ?? Double(preset.rawValue)), magnification: 1)
    let days = ScheduleZoom.visibleDays(baseDays, magnification: magnification)
    let level = ScheduleZoom.ticks(for: days)
    let base = ScheduleAxis(calendar: calendar, origin: anchor, unit: size.width / baseDays)
    let unit = size.width / days
    let axis = ScheduleAxis(calendar: calendar, origin: anchor, unit: unit)
    if boundsRect.width > 0, size.width != boundsRect.width {
      live.x *= size.width / boundsRect.width
      proxy.move?(CGPoint(x: radius + live.x, y: live.y))
    }
    let left = (horizontal / base.unit + fraction) * unit - size.width / 2
    let rect = CGRect(origin: CGPoint(x: left, y: live.y), size: size)
    boundsRect = rect
    currentAxis = axis
    scaleDays = days
    if modelChanged && drag == nil {
      modelChanged = false
      if openProject == nil {
        let next = w.timelineMarks()
        if next != marks { marks = next; lastAxis = nil }
        unscheduled = w.scheduleRows.filter { $0.scheduledStart == nil }.count
      }
    }
    if lastAxis != base || lanes == nil {
      rebuild(base, reuse: lastAxis != nil)
      lastAxis = base
    }
    guard let lanes else { return }
    w.timelinePositions[positionKey] = (axis.date(rect.midX), collapsed)
    let strip = ScheduleAxisView(axis: axis, left: left, zoom: level, weekends: w.timelineWeekends)
    let frame = CGRect(origin: CGPoint(x: 0, y: 82), size: size)
    if strip != lastStrip || axisView?.frame != frame {
      axisView?.removeFromSuperview()
      headerView?.removeFromSuperview()
      let paper = strip.drawing()
      paper.frame = frame
      let title = ScheduleAxisView(axis: axis, left: left, zoom: level, weekends: false, header: true).drawing()
      title.frame = CGRect(x: 0, y: 39, width: size.width, height: 42)
      root.addSubview(title)
      #if os(macOS)
        root.addSubview(paper, positioned: .below, relativeTo: viewport.view)
      #else
        root.insertSubview(paper, belowSubview: viewport.view)
      #endif
      lastStrip = strip
      axisView = paper
      headerView = title
    }
    toolbar(axis, rect, days)
    viewport.view.frame = frame
    let extent = TimelineExtent(size: CGSize(width: 2 * radius + size.width, height: max(lanes.height, size.height)),
      slice: CGRect(origin: CGPoint(x: radius + live.x, y: live.y), size: size), proxy: proxy, dragging: drag != nil,
      zoom: { [weak self] scale, ended in
        guard let self else { return }
        magnification = ended ? 1 : scale
        if ended && drag == nil {
          let final = ScheduleZoom.visibleDays(baseDays, magnification: scale)
          if final != baseDays { changeZoom(final, base, size.width) }
        }
        schedule()
      }, changed: { [weak self] point in
        guard let self else { return }
        let next = CGPoint(x: point.x - radius, y: point.y)
        guard next != live else { return }
        live = next
        if abs(horizontal) > radius * 0.8 && drag == nil && magnification == 1 {
          let center = horizontal / unit + fraction
          anchor = axis.day(Int(floor(center)))
          fraction = center - floor(center)
          scrollTo(0, live.y, rect, proxy)
        }
        schedule()
      })
    viewport.update(timeline: extent)
    receiver.frame = CGRect(origin: .zero, size: size)
    insertion.frame = receiver.bounds
    ScheduleTracking(enabled: openProject == nil && magnification == 1,
      insertionTint: drag == nil && openProject == nil && magnification == 1 ? Kind.tasks.tint : nil,
      tap: { [weak self] point in
        guard let self else { return }
        focus()
        if w.selecting || w.highlighted != nil { clearSelection(); return }
        #if os(macOS)
          create(axis.date(point.x + rect.minX), nil, point.y + live.y)
        #endif
      }, drag: { [weak self] in self?.update(nil, .move, $0, $1, axis, rect) }).mount(insertion)
    renderRows(lanes, axis, rect)
  }

  private func rebuild(_ axis: ScheduleAxis, reuse: Bool = false) {
    let prepared: ScheduleLayout.Prepared
    if reuse, let cached = lanes?.prepared, cached.calendar == axis.calendar {
      prepared = cached
    } else {
      prepared = ScheduleLayout.Prepared(marks, axis: axis, collapsed: collapsed)
    }
    lanes = ScheduleLayout(prepared, axis: axis, pitch: pitch, previous: lanes?.assignments ?? [:])
  }

  private func toolbar(_ axis: ScheduleAxis, _ rect: CGRect, _ days: CGFloat) {
    let page = Int(days.rounded())
    let preset = ScheduleZoom.allCases.first { CGFloat($0.rawValue) == days }
    let compact = rect.width < 580
    let center = axis.date(rect.midX)
    let dateTitle = compact
      ? center.formatted(.dateTime.month(.abbreviated).year())
      : (axis.date(rect.minX)..<axis.date(rect.maxX - 0.01)).formatted(.interval.month(.abbreviated).day().year())
    dateButton.label(dateTitle, tint: HaruColors.textPrimary)
    previous.color(HaruColors.textSecondary)
    today.label(String(localized: "Today"), tint: HaruColors.textPrimary)
    nextButton.color(HaruColors.textSecondary)
    let zoomTitle = preset?.title ?? Duration.seconds(page * 86400).formatted(.units(allowed: [.days], width: .abbreviated))
    zoomButton.label(zoomTitle + " ⌄", tint: HaruColors.textPrimary)
    arrangeButton.isHidden = unscheduled <= 0
    if unscheduled > 0 {
      let arrangeTitle = compact ? "\(unscheduled)" : "\(String(localized: "Unscheduled")) \(unscheduled)"
      arrangeButton.label(arrangeTitle, tint: HaruColors.textSecondary)
    }
    let gap: CGFloat = compact ? 6 : 10
    let pad: CGFloat = 12
    let controlHeight: CGFloat = 28
    let y: CGFloat = 5
    var right = rect.width - pad
    if !arrangeButton.isHidden {
      let width = max(36, ceil(arrangeButton.intrinsicContentSize.width) + 12)
      arrangeButton.frame = CGRect(x: right - width, y: y, width: width, height: controlHeight)
      right -= width + gap
    }
    let zoomWidth = max(58, ceil(zoomButton.intrinsicContentSize.width) + 14)
    zoomButton.frame = CGRect(x: right - zoomWidth, y: y, width: zoomWidth, height: controlHeight)
    right -= zoomWidth + gap
    nextButton.frame = CGRect(x: right - 28, y: y, width: 28, height: controlHeight)
    right -= 30
    let todayWidth = max(48, ceil(today.intrinsicContentSize.width) + 12)
    today.frame = CGRect(x: right - todayWidth, y: y, width: todayWidth, height: controlHeight)
    right -= todayWidth + 2
    previous.frame = CGRect(x: right - 28, y: y, width: 28, height: controlHeight)
    right -= 28 + gap
    dateButton.frame = CGRect(x: pad, y: y, width: max(0, right - pad), height: controlHeight)
  }

  private func chooseDate() {
    guard let axis = currentAxis else { return }
    let center = axis.date(boundsRect.midX)
    let calendarView = HaruEmbeddedCalendar(selection: center) { [weak self] day in
      self?.jumpTo(day)
      #if os(macOS)
        self?.picker?.close()
        self?.picker = nil
      #else
        self?.presentedViewController?.dismiss(animated: true)
      #endif
    }
    #if os(macOS)
      if let picker, picker.isShown {
        picker.close()
        self.picker = nil
        return
      }
      let controller = NSViewController()
      let size = calendarView.intrinsicContentSize
      calendarView.frame = CGRect(x: 10, y: 10, width: size.width, height: size.height)
      let host = FlippedDocument(frame: CGRect(x: 0, y: 0, width: size.width + 20, height: size.height + 20))
      host.addSubview(calendarView)
      controller.view = host
      controller.preferredContentSize = host.frame.size
      let popover = NSPopover()
      popover.behavior = .transient
      popover.contentViewController = controller
      popover.show(relativeTo: dateButton.bounds, of: dateButton, preferredEdge: .maxY)
      picker = popover
    #else
      let controller = UIViewController()
      let size = calendarView.intrinsicContentSize
      controller.view.backgroundColor = HaruColors.surfacePopover
      calendarView.frame = CGRect(x: 12, y: 12, width: size.width, height: size.height)
      controller.view.addSubview(calendarView)
      controller.preferredContentSize = CGSize(width: size.width + 24, height: size.height + 24)
      controller.modalPresentationStyle = .popover
      controller.popoverPresentationController?.sourceView = dateButton
      controller.popoverPresentationController?.sourceRect = dateButton.bounds
      present(controller, animated: true)
    #endif
  }

  private func page(_ direction: Int) {
    guard let axis = currentAxis else { return }
    let step = max(1, Int(scaleDays.rounded())) * direction
    anchor = axis.day(step)
    lastAxis = nil
    schedule()
  }

  private func jumpTo(_ date: Date) {
    guard let axis = currentAxis else { return }
    let day = CGFloat(axis.index(date)) + 0.5 - horizontal / axis.unit
    anchor = axis.day(Int(floor(day)))
    fraction = day - floor(day)
    lastAxis = nil
    schedule()
  }

  private func chooseZoom() {
    guard let axis = currentAxis else { return }
    let preset = ScheduleZoom.allCases.first { CGFloat($0.rawValue) == scaleDays }
    let width = boundsRect.width
    #if os(macOS)
      let actions = ScheduleZoom.allCases.map { level in
        BoardAction(level.title, selected: preset == level) { [weak self] in
          self?.changeZoom(CGFloat(level.rawValue), axis, width)
        }
      }
      let menu = TaskMenuItem.menu(actions) { _ in }
      menu.popUp(positioning: nil, at: CGPoint(x: 0, y: zoomButton.bounds.maxY), in: zoomButton)
    #else
      let sheet = UIAlertController(title: String(localized: "Zoom"), message: nil, preferredStyle: .actionSheet)
      for level in ScheduleZoom.allCases {
        sheet.addAction(UIAlertAction(title: level.title, style: .default) { [weak self] _ in
          self?.changeZoom(CGFloat(level.rawValue), axis, width)
        })
      }
      sheet.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      sheet.popoverPresentationController?.sourceView = zoomButton
      sheet.popoverPresentationController?.sourceRect = zoomButton.bounds
      present(sheet, animated: true)
    #endif
  }

  private func arrangeTasks() {
    #if os(macOS)
      let session = w.accessory.session(in: w)
      session.filterUnset("date")
      w.accessory.select(.tasks, in: w)
      w.accessoryVisible = true
    #else
      w.arrangingTasks = true
    #endif
  }

  private func changeZoom(_ days: CGFloat, _ axis: ScheduleAxis, _ width: CGFloat) {
    let center = horizontal + fraction * axis.unit
    (anchor, fraction) = axis.anchored(center: center, scroll: horizontal, newUnit: width / days)
    if openProject == nil { w.timelineScale = Double(days) } else { zoom = days }
    lastAxis = nil
    schedule()
  }

  private func scrollTo(_ x: CGFloat, _ y: CGFloat, _ rect: CGRect, _ proxy: ScheduleScrollProxy) {
    let range = max(0, (lanes?.height ?? 0) - rect.height)
    proxy.move?(CGPoint(x: radius + min(radius, max(-radius, x)), y: min(range, max(0, y))))
  }

  private func renderRows(_ layout: ScheduleLayout, _ axis: ScheduleAxis, _ rect: CGRect) {
    let zero = -rect.minX
    let visible = rect.insetBy(dx: -240, dy: -pitch * 4)
    let motion = drag ?? settling
    let shift = motion.map { CGFloat($0.delta(rect.minX, axis.unit)) * axis.unit } ?? 0

    let visibleHeaders = layout.headers.filter { visible.minY...visible.maxY ~= $0.y }
    let activeGroupIDs = Set(visibleHeaders.map(\.id))
    for (id, button) in groups where !activeGroupIDs.contains(id) {
      button.removeFromSuperview()
      groups.removeValue(forKey: id)
    }
    for header in visibleHeaders {
      let button: CalendarCommandButton
      if let existing = groups[header.id] {
        button = existing
      } else {
        let id = header.id
        let created = CalendarCommandButton("") { [weak self] in
          guard let self else { return }
          if !self.collapsed.insert(id).inserted { self.collapsed.remove(id) }
          self.lastAxis = nil
          self.schedule()
        }
        #if os(macOS)
          created.font = .systemFont(ofSize: 12, weight: .medium)
          created.alignment = .left
        #else
          created.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
          created.contentHorizontalAlignment = .leading
        #endif
        receiver.addSubview(created)
        groups[id] = created
        button = created
      }
      let chevron = collapsed.contains(header.id) ? "▸ " : "▾ "
      button.label(chevron + header.title, tint: HaruColors.textSecondary)
      button.frame = CGRect(x: 8, y: header.y - rect.minY, width: max(0, rect.width - 16), height: 30)
    }

    var visibleBlocks = layout.visible(in: visible, projectedTo: axis)
    if let source = drag?.source, !visibleBlocks.contains(where: { $0.id == source.id }) {
      visibleBlocks.append(source)
    }
    let activeBlockIDs = Set(visibleBlocks.map(\.id))
    for (id, view) in blocks where !activeBlockIDs.contains(id) {
      view.removeFromSuperview()
      blocks.removeValue(forKey: id)
    }
    for block in visibleBlocks {
      let mark = block.mark
      let moving = motion?.edge == .move && motion?.source?.id == block.id
      let selected = mark.task.map { w.highlighted == $0.id || w.selection.contains($0.id) } ?? false
      let origin = rect.minX - horizontal
      let model = ScheduleBlock(
        axis: axis,
        w: w,
        block: block,
        viewport: rect,
        origin: origin,
        pitch: pitch,
        selected: selected,
        select: { [weak self] in self?.select(mark) },
        open: { [weak self] in self?.edit(mark) },
        drag: { [weak self] edge, value, ended in
          guard let self else { return }
          var current = rect
          current.origin.x = self.live.x + origin
          self.update(block, edge, value, ended, axis, current)
        }
      )
      let view: ScheduleBlockView
      if let existing = blocks[block.id] {
        view = existing
      } else {
        let created = ScheduleBlockView(frame: .zero)
        receiver.addSubview(created)
        blocks[block.id] = created
        view = created
      }
      view.apply(model, offset: CGPoint(x: zero + block.x + (moving ? shift : 0), y: block.y - rect.minY))
    }

    previewView?.removeFromSuperview()
    previewView = nil
    if let current = motion {
      let drawing = preview(current, axis, rect)
      drawing.frame = CGRect(origin: CGPoint(x: 0, y: 82), size: rect.size)
      root.addSubview(drawing)
      previewView = drawing
    }
  }

  private func focus() {
    #if os(macOS)
      window?.makeFirstResponder(self)
    #else
      becomeFirstResponder()
    #endif
  }

  private func select(_ mark: ScheduleMark) {
    focus()
    guard let task = mark.task else { edit(mark); return }
    #if os(macOS)
      if !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
        if !w.selecting, let id = w.highlighted, let first = w.item(id) { w.selectAll([first]) }
        w.highlighted = nil
        w.toggleSelection(task.id, in: lanes?.order ?? [])
        return
      }
    #else
      if w.selecting { w.toggleSelection(task.id); return }
    #endif
    w.endSelection()
    w.highlighted = task.id
    if w.arrangingTasks { w.arrangingTasks = false }
  }

  private func edit(_ mark: ScheduleMark) {
    if let id = mark.habitID, let habit = w.catalog.activeGroup(id) { w.openHabit(habit); return }
    if let task = mark.task { w.endSelection(); open(task) }
    if let project = mark.project { openProject?(project) }
  }

  private func clearSelection() {
    w.endSelection()
    w.highlighted = nil
  }

  private func create(_ start: Date, _ end: Date?, _ y: CGFloat) {
    guard openProject == nil, w.canCapture, !Privacy.shared.locked else { return }
    let group = lanes?.headers.last(where: { $0.y <= y })?.id
    let list = w.scheduleGrouping == "List" ? group : nil
    let destination = list == "inbox" ? nil : list ?? (w.group.isEmpty ? nil : w.group)
    w.composer.open(in: w, context: TaskCreationContext(origin: .calendar, projectId: destination,
      taskDate: TaskDate(start, end: end, calendar: calendar)))
  }

  private func drop(_ values: [String], at point: CGPoint) -> Bool {
    guard let axis = currentAxis else { return false }
    let ids = values.flatMap { $0.split(whereSeparator: \.isNewline) }.compactMap { EntityRef.taskID(String($0)) }
    let eligible = Dictionary(uniqueKeysWithValues: w.scheduleRows.filter { $0.scheduledStart == nil && $0.completed == nil }.map { ($0.id, $0) })
    let rows = Set(ids).compactMap { eligible[$0] }
    guard rows.count == ids.count else { return false }
    guard point.x <= boundsRect.width, openProject == nil, !rows.isEmpty, rows.allSatisfy({ $0.scheduledStart == nil }),
      !Privacy.shared.locked else { return false }
    var spec = TaskMoveSpec()
    spec.schedule = .set(axis.date(point.x + boundsRect.minX))
    return w.commitTaskDrop(rows, spec: spec, actionLabel: "schedule")
  }

  private func update(_ block: ScheduleLayout.Block?, _ edge: ScheduleEdit.Edge, _ value: SchedulePointer,
                      _ ended: Bool, _ axis: ScheduleAxis, _ rect: CGRect) {
    if value.cancelled || magnification != 1 { drag = nil; cancelled = false; return }
    if cancelled { if ended { cancelled = false }; return }
    if drag == nil {
      focus()
      let rows: [Todo]
      if let task = block?.mark.task {
        if w.selection.contains(task.id) && edge == .move {
          rows = lanes?.order.filter { w.selection.contains($0.id) } ?? []
          guard rows.count == w.selection.count && rows.allSatisfy({ $0.scheduledStart != nil }) else { return }
        } else { rows = [task]; w.endSelection(); w.highlighted = task.id }
      } else { rows = [] }
      drag = ScheduleDrag(source: block, edge: edge, rows: rows, first: rect.minX + value.startLocation.x,
        y: value.startLocation.y + live.y, pointer: value.location.x)
    }
    guard var current = drag, current.edge == edge else { return }
    current.pointer = value.location.x
    if !ended { drag = current; return }
    drag = nil
    let days = current.delta(rect.minX, axis.unit)
    guard !Privacy.shared.locked else { return }
    guard let source = current.source else {
      let a = axis.date(current.first), b = axis.date(rect.minX + current.pointer)
      create(min(a, b), a == b ? nil : max(a, b), current.y)
      return
    }
    guard days != 0 else { return }
    if let project = source.mark.project, var plan = project.planning {
      guard w.catalog.activeGroup(project.id) == project else { return }
      if edge != .trailing { plan.start = plan.start.flatMap { calendar.date(byAdding: .day, value: days, to: $0) } }
      if edge != .leading { plan.target = plan.target.flatMap { calendar.date(byAdding: .day, value: days, to: $0) } }
      if let start = plan.start, let end = plan.target, start > end { return }
      var next = project
      next.planning = plan
      next.revision += 1
      let snapshot = next
      _ = w.submitDrop(action: "schedule", preview: { self.settling = current }, write: {
        _ = try Storage.write(snapshot, in: .tasks)
        return nil
      }, finish: { _ in self.settling = nil })
    } else {
      let rows = current.rows
      guard rows.allSatisfy({ w.item($0.id)?.revision == $0.revision && !$0.trashed }) else {
        w.error = String(localized: "A task changed during the drag. Please try again.")
        return
      }
      _ = w.submitDrop(action: "schedule", preview: { self.settling = current }, write: {
        try TaskAccess.change(rows, "schedule", .interval(.init(edge: edge, days: days)))
      }, finish: { _ in self.settling = nil })
    }
  }

  private func preview(_ current: ScheduleDrag, _ axis: ScheduleAxis, _ rect: CGRect) -> NativeDrawing {
    let delta = CGFloat(current.delta(rect.minX, axis.unit)) * axis.unit
    let first = current.source?.x ?? floor(current.first / axis.unit) * axis.unit
    let last = first + (current.source?.span ?? axis.unit)
    let destination = floor((rect.minX + current.pointer) / axis.unit) * axis.unit
    let left = current.source == nil ? min(first, destination) : first + (current.edge == .trailing ? 0 : delta)
    let right = current.source == nil ? max(last, destination + axis.unit) : last + (current.edge == .leading ? 0 : delta)
    let y = (current.source?.y ?? current.y) - live.y
    #if os(iOS)
      // Leave room for the fingertip, including when moving the first row.
      let labelY = y < 64 ? y + pitch + 36 : y - 64
    #else
      let labelY = y < 30 ? y + pitch : y - 26
    #endif
    let start = axis.date(left + 0.001)
    let end = axis.date(max(left + 0.001, right - 0.01))
    let title = start == end ? start.formatted(.dateTime.month(.abbreviated).day())
      : (start..<end).formatted(.interval.month(.abbreviated).day())
    let span = CGRect(x: left - rect.minX, y: y + 3, width: max(4, right - left), height: 28)
    return ScheduleDrawing.dragPreview(title, at: CGPoint(x: current.pointer, y: labelY),
      span: current.source == nil || current.edge != .move ? span : nil, tint: Kind.tasks.tint)
  }

  private func stepSelection(backwards: Bool, extend: Bool) {
    guard drag == nil, let layout = lanes, !layout.order.isEmpty else { return }
    let index = layout.order.firstIndex { $0.id == w.highlighted } ?? (backwards ? layout.order.count : -1)
    let task = layout.order[min(layout.order.count - 1, max(0, index + (backwards ? -1 : 1)))]
    if extend {
      if !w.selecting, let first = w.item(w.highlighted) { w.selectAll([first]) }
      w.selectRange(to: task.id, in: layout.order)
    } else {
      w.endSelection()
    }
    w.highlighted = task.id
    if let p = layout.positions[task.id],
       !CGRect(x: boundsRect.minX, y: live.y, width: boundsRect.width, height: boundsRect.height).contains(p) {
      scrollTo(horizontal + p.x - boundsRect.midX, p.y - boundsRect.height / 2, boundsRect, proxy)
    }
  }

  #if os(macOS)
    override func keyDown(with event: NSEvent) {
      let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      switch event.keyCode {
      case 53: // Escape
        if drag != nil { cancelled = true; drag = nil } else { clearSelection() }
      case 36, 76: // Return / Enter
        if drag == nil, let task = w.item(w.highlighted) { open(task) }
        else { super.keyDown(with: event) }
      case 49: // Space
        if drag == nil, let task = w.item(w.highlighted) { w.toggle(task) }
        else { super.keyDown(with: event) }
      case 123, 126: // Left / Up
        stepSelection(backwards: true, extend: flags.contains(.shift))
      case 124, 125: // Right / Down
        stepSelection(backwards: false, extend: flags.contains(.shift))
      default:
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "a",
           drag == nil, let layout = lanes, !layout.order.isEmpty {
          w.selectAll(layout.order)
        } else {
          super.keyDown(with: event)
        }
      }
    }
  #else
    override var keyCommands: [UIKeyCommand]? {
      [
        UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(handleEscape)),
        UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(handleReturn)),
        UIKeyCommand(input: " ", modifierFlags: [], action: #selector(handleSpace)),
        UIKeyCommand(input: "a", modifierFlags: .command, action: #selector(handleSelectAll)),
        UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: [], action: #selector(handlePrev)),
        UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(handlePrev)),
        UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: [], action: #selector(handleNext)),
        UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(handleNext)),
        UIKeyCommand(input: UIKeyCommand.inputLeftArrow, modifierFlags: .shift, action: #selector(handleExtendPrev)),
        UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: .shift, action: #selector(handleExtendPrev)),
        UIKeyCommand(input: UIKeyCommand.inputRightArrow, modifierFlags: .shift, action: #selector(handleExtendNext)),
        UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: .shift, action: #selector(handleExtendNext)),
      ]
    }

    @objc private func handleEscape() {
      if drag != nil { cancelled = true; drag = nil } else { clearSelection() }
    }
    @objc private func handleReturn() {
      if drag == nil, let task = w.item(w.highlighted) { open(task) }
    }
    @objc private func handleSpace() {
      if drag == nil, let task = w.item(w.highlighted) { w.toggle(task) }
    }
    @objc private func handleSelectAll() {
      if drag == nil, let layout = lanes, !layout.order.isEmpty { w.selectAll(layout.order) }
    }
    @objc private func handlePrev() { stepSelection(backwards: true, extend: false) }
    @objc private func handleNext() { stepSelection(backwards: false, extend: false) }
    @objc private func handleExtendPrev() { stepSelection(backwards: true, extend: true) }
    @objc private func handleExtendNext() { stepSelection(backwards: false, extend: true) }
  #endif
}
#endif

