#if TASKS
import SwiftUI

// Only this subtree depends on the vertical render window. A vertical
// sweep should not lay out the date header, toolbar or axis again.
private struct ScheduleRows<Content: View>: View {
  @Binding var y: CGFloat
  let content: (CGFloat) -> Content
  var body: some View { content(y) }
}

struct ScheduleGrid: View {
  @Environment(\.taskInspectorInset) private var paneInset
  // The task timeline pans beneath the inspector. The project roadmap keeps its column.
  private var inspectorInset: CGFloat { openProject == nil ? 0 : paneInset }
  @ObservedObject var w: TaskList
  let marks: [ScheduleMark]
  let unscheduled: Int
  let open: (Todo) -> Void
  var openProject: ((CollectionRecord) -> Void)?
  var initialZoom: ScheduleZoom?
  @Environment(\.calendar) private var calendar
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @SwiftUI.State private var zoom: CGFloat?
  @SwiftUI.State private var positionKey: String?
  @SwiftUI.State private var anchor = Date()
  @SwiftUI.State private var fraction: CGFloat = 0.5
  // Vertical scrolling already moves the document. Keep exact coordinates
  // for gestures and keyboard reveal without rebuilding the grid every pixel.
  private final class ScrollPosition {
    var x: CGFloat = 0
    var y: CGFloat = 0
  }
  @SwiftUI.State private var proxy = ScheduleScrollProxy()
  @SwiftUI.State private var live = ScrollPosition()
  @SwiftUI.State private var horizontal: CGFloat = 0
  @SwiftUI.State private var renderedY: CGFloat = 0
  @SwiftUI.State private var hoverScope = HoverScope()
  @SwiftUI.State private var layout: ScheduleLayout?
  @SwiftUI.State private var collapsed = Set<String>()
  @SwiftUI.State private var jumping = false
  @SwiftUI.State private var settling: ScheduleDrag?
  @SwiftUI.State private var drag: ScheduleDrag?
  @SwiftUI.State private var cancelled = false
  @SwiftUI.State private var magnification: CGFloat = 1
  @FocusState private var focused: Bool
  private let radius: CGFloat = 100_000
  #if os(macOS)
  private let pitch: CGFloat = 34
  #else
  private let pitch: CGFloat = 44
  #endif

  var body: some View {
    GeometryReader { geo in
      let size = CGSize(width: max(1, geo.size.width - inspectorInset), height: max(1, geo.size.height - 82))
      let preset = initialZoom ?? (size.width < 560 ? ScheduleZoom.week : .month)
      let saved = openProject == nil ? w.timelineScale : nil
      let baseDays = ScheduleZoom.visibleDays(zoom ?? CGFloat(saved ?? Double(preset.rawValue)), magnification: 1)
      let days = ScheduleZoom.visibleDays(baseDays, magnification: magnification)
      let level = ScheduleZoom.ticks(for: days)
      let base = ScheduleAxis(calendar: calendar, origin: anchor, unit: size.width / baseDays)
      let unit = size.width / days
      let axis = ScheduleAxis(calendar: calendar, origin: anchor, unit: unit)
      let left = (horizontal / base.unit + fraction) * unit - size.width / 2
      let rect = CGRect(origin: CGPoint(x: left, y: 0), size: size)
      Group {
        VStack(alignment: .leading, spacing: 0) {
          toolbar(axis, rect, days)
            #if os(macOS)
            .padding(.trailing, openProject == nil || paneInset > 0 ? 20 : 0)
            #endif
            .anchorPreference(key: TaskControlsBottom.self, value: .bottom) { openProject == nil ? nil : $0 }
          Divider().padding(.trailing, inspectorInset)
          ScheduleAxisView(axis: axis, left: left, zoom: level, weekends: false, header: true)
            .frame(height: 42).padding(.trailing, inspectorInset)
          Divider().padding(.trailing, inspectorInset)
            .anchorPreference(key: TaskControlsBottom.self, value: .bottom) { openProject == nil ? $0 : nil }
          ZStack(alignment: .topLeading) {
            ScheduleAxisView(axis: axis, left: left, zoom: level, weekends: w.timelineWeekends)
              .frame(width: size.width)
            if let layout {
              ScheduleRows(y: $renderedY) { y in
                scroll(layout, axis, rect.offsetBy(dx: 0, dy: y), proxy) { scale, ended in
                  magnification = ended ? 1 : scale
                  if ended && drag == nil {
                    let final = ScheduleZoom.visibleDays(baseDays, magnification: scale)
                    if final != baseDays { changeZoom(final, base, size.width) }
                  }
                }
              }
              if marks.isEmpty {
                VStack(spacing: 5) {
                  Text(openProject == nil ? "Nothing scheduled yet" : "No project dates yet").font(.headline)
                  if openProject == nil { Text("Schedule existing tasks or choose a date to create one.").font(.callout) }
                }.foregroundStyle(.secondary).multilineTextAlignment(.center).padding(8).background(Paper())
                  .frame(width: size.width).padding(.top, 72).allowsHitTesting(false)
              }
              if let drag = drag ?? settling {
                ScheduleRows(y: $renderedY) { _ in preview(drag, axis, rect) }.allowsHitTesting(false)
              }
            }
          }.frame(width: geo.size.width, height: size.height, alignment: .leading).clipped()
            .focusable().focused($focused)
            #if os(macOS)
            .focusEffectDisabled()
            #endif
            .onKeyPress { key in handle(key, rect, proxy) }
            .task(id: edgeDirection(rect)) {
              let step = edgeDirection(rect)
              guard step != 0 else { return }
              while !Task.isCancelled {
                scrollTo(horizontal + step * 9, live.y, rect, proxy)
                try? await Task.sleep(for: .milliseconds(20))
              }
            }
        }
        .onAppear {
          let key = openProject == nil ? w.viewPlaceKey : "portfolio"
          positionKey = key
          if let position = w.timelinePositions[key] {
            anchor = position.date
            collapsed = position.collapsed
          }
        }
        .onDisappear {
          if let positionKey {
            w.timelinePositions[positionKey] = (axis.date(rect.midX), collapsed)
          }
        }
        .onChange(of: base, initial: true) { _, _ in rebuild(base, reuse: true) }
        .environment(\.haruHoverScope, hoverScope)
        .onChange(of: marks) {
          hoverScope.reconcile { id in marks.contains { AnyHashable($0.id) == id } }
          if drag == nil { rebuild(base) }
        }
        .onChange(of: drag == nil) { if drag == nil { rebuild(base) } }
        .onChange(of: collapsed) { rebuild(base) }
        .onChange(of: size.width) { old, new in
          guard old > 0 else { return }
          scrollTo(horizontal * new / old, live.y, rect, proxy)
        }
        .onChange(of: axis.date(rect.midX)) {
          if let positionKey { w.timelinePositions[positionKey] = (axis.date(rect.midX), collapsed) }
        }
        .onChange(of: horizontal) {
          if abs(horizontal) > radius * 0.8 && drag == nil && magnification == 1 {
            let center = rect.midX / unit
            anchor = axis.day(Int(floor(center)))
            fraction = center - floor(center)
            scrollTo(0, live.y, rect, proxy)
          }
        }
      }
    }
  }

  private func rebuild(_ axis: ScheduleAxis, reuse: Bool = false) {
    let prepared: ScheduleLayout.Prepared
    if reuse, let cached = layout?.prepared, cached.calendar == axis.calendar {
      prepared = cached
    } else {
      prepared = ScheduleLayout.Prepared(marks, axis: axis, collapsed: collapsed)
    }
    layout = ScheduleLayout(prepared, axis: axis, pitch: pitch, previous: layout?.assignments ?? [:])
  }

  private func toolbar(_ axis: ScheduleAxis, _ rect: CGRect, _ days: CGFloat) -> some View {
    let page = Int(days.rounded())
    let preset = ScheduleZoom.allCases.first { CGFloat($0.rawValue) == days }
    let compact = rect.width < 580
    let center = axis.date(rect.midX)
    return HStack(spacing: compact ? 7 : 12) {
      Button { jumping.toggle() } label: {
        if compact {
          Text(center, format: .dateTime.month(.abbreviated).year())
        } else {
          Text(axis.date(rect.minX)..<axis.date(rect.maxX - 0.01), format: .interval.month(.abbreviated).day().year())
        }
      }.font(.callout.weight(.medium)).haruTooltip(String(localized: "Jump to date"))
      .haruAnchoredPopover(id: "timeline-jump", isPresented: $jumping) {
        HaruDatePickerContent(selectedDate: center) { day in
          jump(day, axis, rect)
          jumping = false
        }
      }
      Spacer(minLength: 0)
      HaruButton("Previous", systemImage: "chevron.left") { anchor = axis.day(-page) }.labelStyle(.iconOnly)
      Button("Today") { jump(.now, axis, rect) }.haruTooltip(command: .returnToToday)
      HaruButton("Next", systemImage: "chevron.right") { anchor = axis.day(page) }.labelStyle(.iconOnly)
      let title = preset?.title ?? Duration.seconds(page * 86400).formatted(.units(allowed: [.days], width: .abbreviated))
      NativeChoice(label: String(localized: "Zoom"), title: title, symbol: "chevron.up.chevron.down",
        items: ScheduleZoom.allCases.map { level in
          NativeChoice.Item(title: level.title, checked: preset == level) {
            changeZoom(CGFloat(level.rawValue), axis, rect.width)
          }
        })
      if unscheduled > 0 {
        Button {
          #if os(macOS)
          let session = w.accessory.session(in: w)
          session.filterUnset("date")
          w.accessory.select(.tasks, in: w)
          w.accessoryVisible = true
          #else
          w.arrangingTasks = true
          #endif
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "calendar.badge.plus")
            if !compact { Text("Unscheduled") }
            Text(unscheduled, format: .number)
          }
        }.accessibilityLabel("Unscheduled \(unscheduled)")
        .haruTooltip(String(localized: "Unscheduled \(unscheduled)"))
      }
    }.lineLimit(1).buttonStyle(.plain).font(.callout).frame(height: 38)
  }

  private func jump(_ date: Date, _ axis: ScheduleAxis, _ rect: CGRect) {
    let day = CGFloat(axis.index(date)) + 0.5 - horizontal / axis.unit
    anchor = axis.day(Int(floor(day)))
    fraction = day - floor(day)
  }

  private func changeZoom(_ days: CGFloat, _ axis: ScheduleAxis, _ width: CGFloat) {
    let center = horizontal + fraction * axis.unit
    (anchor, fraction) = axis.anchored(center: center, scroll: horizontal, newUnit: width / days)
    if openProject == nil { w.timelineScale = Double(days) } else { zoom = days }
  }

  private func scrollTo(_ x: CGFloat, _ y: CGFloat, _ rect: CGRect, _ proxy: ScheduleScrollProxy) {
    let range = max(0, (layout?.height ?? 0) - rect.height)
    proxy.move?(CGPoint(x: radius + min(radius, max(-radius, x)), y: min(range, max(0, y))))
  }

  private func scroll(_ layout: ScheduleLayout, _ axis: ScheduleAxis, _ rect: CGRect,
    _ proxy: ScheduleScrollProxy, zoom: @escaping (CGFloat, Bool) -> Void) -> some View {
    let zero = -rect.minX
    let height = max(layout.height, rect.height)
    let visible = rect.insetBy(dx: -240, dy: -pitch * 4)
    let motion = drag ?? settling
    let shift = motion.map { CGFloat($0.delta(rect.minX, axis.unit)) * axis.unit } ?? 0
    var blocks = layout.visible(in: visible, projectedTo: axis)
    // The gesture owner must stay mounted while edge scrolling past its old date.
    if let source = drag?.source, !blocks.contains(where: { $0.id == source.id }) { blocks.append(source) }
    let extent = TimelineExtent(
      size: CGSize(width: 2 * radius + rect.width + inspectorInset, height: height),
      slice: CGRect(x: radius + horizontal, y: rect.minY, width: rect.width, height: rect.height),
      proxy: proxy, dragging: drag != nil, zoom: zoom
    ) { offset in
      live.x = offset.x - radius
      live.y = offset.y
      if horizontal != live.x { horizontal = live.x }
      if renderedY != live.y { renderedY = live.y }
    }
    return TaskViewport(timeline: extent) {
      ZStack(alignment: .topLeading) {
        ScheduleTracking(enabled: openProject == nil && magnification == 1,
          insertionTint: drag == nil && openProject == nil && magnification == 1 ? Kind.tasks.tint : nil,
          tap: { point in
            focused = true
            if w.selecting || w.highlighted != nil { clearSelection(); return }
            #if os(macOS)
            create(axis.date(point.x - zero), nil, point.y + rect.minY)
            #endif
        }) { update(nil, .move, $0, $1, axis, rect) }
        ForEach(layout.headers.filter { visible.minY...visible.maxY ~= $0.y }) { header in
          Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
              if !collapsed.insert(header.id).inserted { collapsed.remove(header.id) }
            }
          } label: {
            HStack(spacing: 6) {
              Image(systemName: collapsed.contains(header.id) ? "chevron.right" : "chevron.down").font(.caption2)
              Text(header.title).font(.system(size: 12, weight: .medium))
              Rectangle().fill(HaruColors.borderSubtle).frame(height: 1)
            }.frame(width: rect.width, height: 30).contentShape(Rectangle())
          }.buttonStyle(.plain).offset(y: header.y - rect.minY)
        }
        ForEach(blocks) { block in
          let mark = block.mark
          let moving = motion?.edge == .move && motion?.source?.id == block.id
          let selected = mark.task.map { w.highlighted == $0.id || w.selection.contains($0.id) } ?? false
          let origin = rect.minX - horizontal
          ScheduleBlock(axis: axis, w: w, block: block, viewport: rect, origin: origin,
            pitch: pitch, selected: selected,
            select: { select(mark) }, open: { edit(mark) },
            drag: { edge, value, ended in
              var current = rect
              current.origin.x = live.x + origin
              update(block, edge, value, ended, axis, current)
            })
            .equatable()
            .offset(x: zero + block.x + (moving ? shift : 0), y: block.y - rect.minY)
        }
      }.frame(width: rect.width, height: rect.height, alignment: .topLeading)
        .clipped()
        .contentShape(Rectangle())
        .haruStringDrop { values, point in
          let ids = values.flatMap { $0.split(whereSeparator: \.isNewline) }.compactMap { EntityRef.taskID(String($0)) }
          let eligible = Dictionary(uniqueKeysWithValues: w.scheduleRows.filter { $0.scheduledStart == nil && $0.completed == nil }.map { ($0.id, $0) })
          let rows = Set(ids).compactMap { eligible[$0] }
          guard rows.count == ids.count else { return false }
          guard point.x <= rect.width, openProject == nil, !rows.isEmpty, rows.allSatisfy({ $0.scheduledStart == nil }),
            !Privacy.shared.locked else { return false }
          var spec = TaskMoveSpec()
          spec.schedule = .set(axis.date(point.x - zero))
          return w.commitTaskDrop(rows, spec: spec, actionLabel: "schedule")
        }
    }
  }

  private func select(_ mark: ScheduleMark) {
    focused = true
    guard let task = mark.task else { edit(mark); return }
    #if os(macOS)
    if !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty {
      if !w.selecting, let id = w.highlighted, let first = w.item(id) { w.selectAll([first]) }
      w.highlighted = nil
      w.toggleSelection(task.id, in: layout?.order ?? [])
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

  private func clearSelection() { w.endSelection(); w.highlighted = nil }

  private func create(_ start: Date, _ end: Date?, _ y: CGFloat) {
    guard openProject == nil, w.canCapture, !Privacy.shared.locked else { return }
    let group = layout?.headers.last(where: { $0.y <= y })?.id
    let list = w.scheduleGrouping == "List" ? group : nil
    let destination = list == "inbox" ? nil : list ?? (w.group.isEmpty ? nil : w.group)
    w.composer.open(in: w, context: TaskCreationContext(origin: .calendar, projectId: destination,
      taskDate: TaskDate(start, end: end, calendar: calendar)))
  }

  private func edgeDirection(_ rect: CGRect) -> CGFloat {
    guard let drag else { return 0 }
    return drag.direction(width: rect.width)
  }

  private func update(_ block: ScheduleLayout.Block?, _ edge: ScheduleEdit.Edge, _ value: SchedulePointer,
    _ ended: Bool, _ axis: ScheduleAxis, _ rect: CGRect) {
    if value.cancelled || magnification != 1 { drag = nil; cancelled = false; return }
    if cancelled { if ended { cancelled = false }; return }
    if drag == nil {
      focused = true
      let rows: [Todo]
      if let task = block?.mark.task {
        if w.selection.contains(task.id) && edge == .move {
          rows = layout?.order.filter { w.selection.contains($0.id) } ?? []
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
      create(min(a,b), a == b ? nil : max(a,b), current.y)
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
      _ = w.submitDrop(action: "schedule", preview: { settling = current }, write: {
        _ = try Storage.write(snapshot, in: .tasks)
        return nil
      }, finish: { _ in settling = nil })
    } else {
      let rows = current.rows
      guard rows.allSatisfy({ w.item($0.id)?.revision == $0.revision && !$0.trashed }) else {
        w.error = String(localized: "A task changed during the drag. Please try again.")
        return
      }
      _ = w.submitDrop(action: "schedule", preview: { settling = current }, write: {
        try TaskAccess.change(rows, "schedule", .interval(.init(edge: edge, days: days)))
      }, finish: { _ in settling = nil })
    }
  }

  private func preview(_ current: ScheduleDrag, _ axis: ScheduleAxis, _ rect: CGRect) -> some View {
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
      .frame(width: rect.width, height: rect.height)
  }

  private func handle(_ key: KeyPress, _ rect: CGRect, _ proxy: ScheduleScrollProxy) -> KeyPress.Result {
    if key.key == .escape {
      if drag != nil { cancelled = true; drag = nil } else { clearSelection() }
      return .handled
    }
    guard drag == nil, let layout, !layout.order.isEmpty else { return .ignored }
    if key.modifiers == .command && key.characters.lowercased() == "a" {
      w.selectAll(layout.order)
      return .handled
    }
    if key.key == .return, let task = w.item(w.highlighted) { open(task); return .handled }
    if key.key == .space, let task = w.item(w.highlighted) { w.toggle(task); return .handled }
    let backwards = key.key == .leftArrow || key.key == .upArrow
    guard backwards || key.key == .rightArrow || key.key == .downArrow else { return .ignored }
    let index = layout.order.firstIndex { $0.id == w.highlighted } ?? (backwards ? layout.order.count : -1)
    let task = layout.order[min(layout.order.count - 1, max(0, index + (backwards ? -1 : 1)))]
    if key.modifiers.contains(.shift) {
      if !w.selecting, let first = w.item(w.highlighted) { w.selectAll([first]) }
      w.selectRange(to: task.id, in: layout.order)
    } else { w.endSelection() }
    w.highlighted = task.id
    if let p = layout.positions[task.id], !CGRect(x: rect.minX, y: live.y, width: rect.width, height: rect.height).contains(p) {
      scrollTo(horizontal + p.x - rect.midX, p.y - rect.height / 2, rect, proxy)
    }
    return .handled
  }
}
#endif
