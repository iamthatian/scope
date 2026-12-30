import AppKit
import SwiftUI

struct PlacementProbe: NSViewRepresentable {
  let id: String
  @MainActor static let views = NSHashTable<NSView>.weakObjects()
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    Self.views.add(view)
    return view
  }
  func updateNSView(_ view: NSView, context: Context) {
    view.identifier = NSUserInterfaceItemIdentifier(id)
  }
}

private struct ObservedChoices: View {
  @ObservedObject var w: TaskList
  var body: some View { TaskViewSelector(w: w).choices }
}

private struct GapRows: View {
  @ObservedObject var drag = DragSessionCoordinator.shared
  let first: UUID
  let second: UUID
  var body: some View {
    VStack(spacing: 0) {
      Text("Ship").frame(height: 13)
        .calendarLanding(false, id: first, moving: drag.activeTaskIDs.contains(first), spacing: 3)
      Text("Review").frame(height: 13).background(Landing())
        .calendarLanding(false, id: second, spacing: 3)
      Spacer()
    }.coordinateSpace(name: "calendarRows")
  }
}

/// Mount the actual receiver offscreen. No system mouse events or desktop capture.
@main struct MacRegions {
  @MainActor static func main() async throws {
    _ = NSApplication.shared
    let path = URL.temporaryDirectory.appending(path: "haru-check-" + UUID().uuidString).path
    precondition(setenv("HARU_TEST_DIR", path, 1) == 0)
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == path)
    LabMode.native = true
    setbuf(stdout, nil)
    let timeline = ScheduleTracking.Surface(frame: CGRect(x: 0, y: 0, width: 300, height: 80))
    timeline.model = ScheduleTracking(insertionTint: .blue) { _, _ in }
    timeline.indicate(CGPoint(x: 51, y: 29))
    let hint = timeline.indicator!
    precondition(!hint.isHidden && hint.frame.midX == 51 && hint.frame.midY == 29)
    precondition(hint.hitTest(CGPoint(x: 51, y: 29)) == nil)
    timeline.indicate(CGPoint(x: 301, y: 50))
    precondition(hint.isHidden)
    timeline.indicate(CGPoint(x: 50, y: 30))
    timeline.model = ScheduleTracking(enabled: false) { _, _ in }
    precondition(hint.isHidden)
    print("PASS Timeline hover alignment, exit, hit testing and suppression")

    let w = TaskList()
    w.browse(.all)
    let proof = Todo(title: "Proofs", revision: 1)
    _ = try TaskAccess.create([proof])
    w.reload()
    let calendar = AppleCalendar()
    calendar.span = .month
    let window = NSWindow(contentRect: CGRect(x: -3200, y: 100, width: 940, height: 870),
      styleMask: [.borderless], backing: .buffered, defer: false)
    let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    scroll.documentView = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 800))
    window.contentView = scroll
    window.setContentSize(CGSize(width: 320, height: 200))
    scroll.layoutSubtreeIfNeeded()
    func scrollEdge(_ fraction: CGFloat) -> Bool {
      let clip = scroll.contentView
      return scroll.dragAutoscroll(for: clip.convert(CGPoint(x: clip.bounds.midX,
        y: clip.bounds.minY + clip.bounds.height * fraction), to: nil))
    }
    precondition(!scrollEdge(0.5) && !scrollEdge(-0.1) && scrollEdge(0.99) && scrollEdge(0.01))
    print("PASS edge scrolling in both directions with stationary center and exit")
    let regions = Regions.shared
    func mount(_ content: some View, height: CGFloat = 870) async throws -> (NSView, [CGRect]) {
      let host = NSHostingController(rootView: content)
      window.contentViewController = host
      window.setContentSize(CGSize(width: 940, height: height))
      window.orderBack(nil)
      try await Task.sleep(for: .milliseconds(600))
      window.displayIfNeeded()
      let root = host.view
      let frames = regions.markers.allObjects.filter { $0.window === window && $0.isDescendant(of: root) }
        .map { $0.convert($0.bounds, to: root) }
        .sorted { a, b in
          if abs(a.minY - b.minY) < 0.5 { return a.minX < b.minX }
          return root.isFlipped ? a.minY < b.minY : a.maxY > b.maxY
        }
      return (root, frames)
    }
    let (grid, cells) = try await mount(CalendarPanel(w: w, calendar: calendar))
    let days = cells.filter { $0.width > 100 && $0.width < 150 && $0.height >= 73 }
    print("Mounted", days.count, "day targets")
    precondition(days.count >= 17)
    let drag = DragSessionCoordinator.shared
    drag.beginTaskDrag(ids: [proof.id], sourceKind: .other)
    drag.localPayload = proof.referenceText
    drag.beginDragging()
    let target = days[16]
    precondition(regions.track(CGPoint(x: target.minX + 1, y: target.midY), in: grid))
    try await Task.sleep(for: .milliseconds(300))
    window.displayIfNeeded()
    let monthSlot = regions.landing(in: grid)!
    precondition(monthSlot.width > 10 && target.contains(monthSlot))
    precondition(!regions.track(CGPoint(x: target.maxX + 2, y: target.midY), in: grid))
    precondition(w.item(proof.id)?.taskDate == nil)
    precondition(regions.track(CGPoint(x: target.maxX - 1, y: target.midY), in: grid, commit: true))
    try await Task.sleep(for: .milliseconds(600))
    print("Date after release", w.item(proof.id)?.taskDate?.label ?? "none")
    precondition(w.item(proof.id)?.taskDate?.start == calendar.days[16])
    let originalDate = calendar.days[16]
    // The same native surface must still accept non-local task references.
    let imported = Todo(title: "External", revision: 1)
    _ = try TaskAccess.create([imported])
    w.reload()
    try await Task.sleep(for: .milliseconds(300))
    let point = CGPoint(x: days[5].midX, y: days[5].midY)
    precondition(regions.localPayload == nil)
    precondition(!regions.track(point, in: grid, commit: true, external: ["unrelated text"]))
    let pasteboard = NSPasteboard.withUniqueName()
    let item = NSPasteboardItem()
    item.setString("External", forType: .string)
    item.setString(imported.referenceText, forType: .URL)
    precondition(pasteboard.writeObjects([item]))
    let external = CalendarTransfer.read(pasteboard)
    pasteboard.releaseGlobally()
    precondition(external == [imported.referenceText])
    precondition(CalendarTransfer.references([imported.referenceText + "\n" + proof.referenceText,
      imported.referenceText]) == [imported.referenceText, proof.referenceText])
    let slow = NSItemProvider()
    let first = Data(proof.referenceText.utf8)
    slow.registerDataRepresentation(forTypeIdentifier: "public.utf8-plain-text", visibility: .all) { reply in
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { reply(first, nil) }
      return nil
    }
    let fast = NSItemProvider(object: imported.referenceText as NSString)
    let loaded: [String] = await withCheckedContinuation { continuation in
      SpatialStringDropDelegate.load([slow, fast], preferURLs: true) { continuation.resume(returning: $0) }
    }
    precondition(loaded == [proof.referenceText, imported.referenceText], "Provider order: \(loaded)")
    w.selecting = true
    w.selection = [proof.id, imported.id]
    precondition(regions.track(point, in: grid, commit: true, external: external))
    try await Task.sleep(for: .milliseconds(500))
    precondition(w.item(imported.id)?.taskDate?.start == calendar.days[5])
    precondition(w.item(proof.id)?.taskDate?.start == originalDate)
    w.selection = []
    w.selecting = false
    print("PASS external URL, provider order, selection isolation and unrelated text rejection")
    try await checkCrossViewDrops(w, grid: grid, days: days, dates: calendar.days)
    let second = Todo(title: "Print", taskDate: TaskDate(Date()), revision: 1)
    _ = try TaskAccess.create([second])
    w.reload()
    calendar.span = .week
    let (week, targets) = try await mount(CalendarPanel(w: w, calendar: calendar))
    let columns = targets.filter { $0.width < 160 && $0.height >= 275 }.sorted { $0.minX < $1.minX }
    precondition(columns.count == 7)
    func tray() -> CGRect {
      let marker = regions.markers.allObjects.first { $0.isDescendant(of: week) && $0.bounds.width > 600 }!
      return marker.convert(marker.bounds, to: week)
    }
    func position(_ id: UUID, in column: CGRect) -> CGFloat? {
      for view in PlacementProbe.views.allObjects where view.isDescendant(of: week)
        && view.identifier?.rawValue == id.uuidString {
        let rect = view.convert(view.bounds, to: week)
        if column.contains(CGPoint(x: rect.midX, y: rect.midY)) { return rect.midY }
      }
      return nil
    }
    func move(_ row: Todo, to frame: CGRect, watching neighbor: UUID? = nil) async throws {
      drag.beginTaskDrag(ids: [row.id], sourceKind: .other,
        sourceScope: DropPresentationID(paneID: ObjectIdentifier(w), surface: "calendar"))
      drag.localPayload = row.referenceText
      drag.beginDragging()
      let point = CGPoint(x: frame.midX, y: frame.midY)
      let card = DragCard.shared
      let size = CGSize(width: 290, height: 25)
      card.begin(size, content: AnyView(Text(row.name)))
      let origin = CGRect(x: 45, y: 55, width: size.width, height: size.height)
      let canvas = card.canvas!
      card.capture(origin, in: canvas, at: CGPoint(x: origin.midX, y: origin.minY + 6))
      precondition(regions.track(point, in: week))
      card.move(windowPoint: week.convert(point, to: nil))
      let lift = card.frame!
      precondition(lift.height == size.height && lift.width == min(size.width, frame.width - 12))
      precondition(card.canvas!.bounds.contains(lift))
      let cursor = canvas.convert(point, from: week)
      precondition(abs(lift.minY + 6 - cursor.y) < 1 && abs(lift.midX - cursor.x) < 1)
      try await Task.sleep(for: .milliseconds(380))
      window.displayIfNeeded()
      guard let landing = regions.landing(in: week) else { fatalError("missing preview") }
      precondition(landing.height > 12 && landing.width < frame.width && landing.width > frame.width * 0.75)
      precondition(landing.minX >= frame.minX && landing.maxX <= frame.maxX)
      let before = neighbor.map { position($0, in: columns[1])! }
      let destination = week.convert(landing, to: card.canvas!)
      precondition(regions.track(point, in: week, commit: true))
      card.finish()
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        precondition(card.settling && card.frame == destination && lift != destination)
        precondition(LandingVisibility.shared.ids.contains(row.id.uuidString))
      }
      drag.endDrag(committed: true)
      if let neighbor, let before {
        var largestShift: CGFloat = 0
        for _ in 0..<32 {
          try await Task.sleep(for: .milliseconds(9))
          window.displayIfNeeded()
          let y = position(neighbor, in: columns[1])!
          largestShift = max(largestShift, abs(y - before))
        }
        print("Source neighbor shift during settlement", largestShift)
        precondition(largestShift < 1)
      }
      try await Task.sleep(for: .milliseconds(500))
      window.displayIfNeeded()
      precondition(card.frame == nil && !card.settling && LandingVisibility.shared.ids.isEmpty)
      precondition(regions.landing(in: week) == nil)
    }
    let floating = DragCard.shared
    let canvas = floating.canvas!
    let pickup = CGRect(x: 45, y: 55, width: 160, height: 24)
    func liftRow() {
      floating.begin(pickup.size, content: AnyView(Text("Proofs")))
      floating.capture(pickup, in: canvas, at: CGPoint(x: 65, y: 72))
      floating.move(windowPoint: canvas.convert(CGPoint(x: 400, y: 240), to: nil))
      precondition(floating.frame?.origin == CGPoint(x: 380, y: 223))
    }
    liftRow()
    let previous = drag.session
    let destination = CGRect(x: 80, y: 110, width: 190, height: 28)
    precondition(floating.prepareLanding(screen: window.convertToScreen(canvas.convert(destination, to: nil))))
    floating.endSession(previous, committed: true)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      precondition(floating.frame == destination)
    }
    drag.beginTaskDrag(ids: [proof.id], sourceKind: .listRow)
    drag.beginDragging()
    liftRow()
    floating.endSession(previous, committed: false)
    try await Task.sleep(for: .milliseconds(300))
    precondition(floating.isLifting && !floating.settling)
    print("PASS native landing and immediate pickup survive stale completion")
    regions.leave()
    for point in [CGPoint(x: -35, y: 100), CGPoint(x: 100, y: -40),
                  CGPoint(x: canvas.bounds.maxX + 50, y: 100), CGPoint(x: 100, y: canvas.bounds.maxY + 60)] {
      let screen = window.convertPoint(toScreen: canvas.convert(point, to: nil))
      floating.move(screen: screen)
      precondition(floating.frame?.origin == CGPoint(x: point.x - 20, y: point.y - 17))
      precondition(!floating.settling && floating.overflow?.isVisible == true)
      precondition(floating.overflow?.ignoresMouseEvents == true)
      precondition(floating.overflow!.frame.contains(screen))
    }
    floating.move(windowPoint: canvas.convert(CGPoint(x: 420, y: 250), to: nil))
    try await Task.sleep(for: .milliseconds(320))
    precondition(floating.frame?.origin == CGPoint(x: 400, y: 233))
    precondition(floating.overflow == nil)
    floating.end(committed: false)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      precondition(floating.settling && floating.frame == pickup)
    }
    try await Task.sleep(for: .milliseconds(350))
    precondition(floating.frame == nil && !floating.settling)
    drag.beginTaskDrag(ids: [proof.id], sourceKind: .other)
    drag.localPayload = proof.referenceText
    drag.beginDragging()
    liftRow()
    let inside = CGPoint(x: columns[1].midX, y: columns[1].midY)
    let outside = CGPoint(x: -1, y: -1)
    precondition(regions.track(inside, in: week))
    precondition(!regions.track(outside, in: week))
    precondition(regions.track(inside, in: week))
    try await Task.sleep(for: .milliseconds(160))
    precondition(floating.frame?.minX == 380)
    precondition(!regions.track(outside, in: week))
    floating.move(windowPoint: canvas.convert(CGPoint(x: -70, y: 220), to: nil))
    try await Task.sleep(for: .milliseconds(400))
    precondition(floating.frame?.minX == -90 && !floating.settling)
    floating.end(committed: false)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      precondition(floating.frame == pickup && floating.settling)
    }
    drag.endDrag(committed: false)
    try await Task.sleep(for: .milliseconds(350))
    precondition(floating.overflow == nil && floating.frame == nil)
    precondition(w.item(proof.id)?.taskDate?.start == originalDate)
    print("PASS off-center grab, all four edges, re-entry, sustained exit and release to pickup")
    try await move(proof, to: columns[1])
    precondition(w.item(proof.id)?.taskDate?.start == calendar.days[1])
    try await move(second, to: columns[1])
    let firstY = position(proof.id, in: columns[1])!
    let secondY = position(second.id, in: columns[1])!
    let (top, below) = (week.isFlipped ? firstY < secondY : firstY > secondY) ? (proof, second) : (second, proof)
    try await move(top, to: columns[3], watching: below.id)
    precondition(w.item(top.id)?.taskDate?.start == calendar.days[3])
    try await move(top, to: tray())
    let firstHeight = tray().height
    try await move(below, to: tray())
    print("Tray heights", firstHeight, tray().height)
    precondition(tray().height > firstHeight + 15)
    precondition(w.item(proof.id)?.taskDate == nil && w.item(second.id)?.taskDate == nil)
    print("PASS day changes, landing frames and two visible tray returns")
    let lanes = HourColumns.columns([CGRect(x: 0, y: 221, width: 1, height: 52),
      CGRect(x: 1, y: 260, width: 1, height: 39), CGRect(x: 2, y: 299, width: 1, height: 30)])
    precondition(lanes[0].count == 2 && lanes[0].index != lanes[1].index && lanes[2].count == 1)
    let history = HourColumns.History()
    func sides(_ start: CGFloat) -> [Int] {
      HourColumns.columns([CGRect(x: 0, y: start, width: 1, height: 52),
        CGRect(x: 2, y: 100, width: 1, height: 39)], ids: ["Review", "Walk"], history: history).map(\.index)
    }
    precondition(sides(75) == [0, 1] && sides(100) == [0, 1] && sides(125) == [0, 1])
    precondition(sides(139) == [0, 0])
    precondition(sides(125) == [1, 0] && sides(100) == [1, 0] && sides(75) == [1, 0])
    print("PASS overlap entry from above, separation and re-entry from below")
    LabMode.hourly = true
    calendar.span = .day
    let day = Calendar.current.startOfDay(for: calendar.date)
    let walk = CollectionRecord(habit: HabitDefinition(goals: [HabitGoal(from: HabitGoal.dayKey(day))],
      plannedMinute: 180, duration: 45), kind: .habit, name: "Walk")
    precondition(w.saveGroup(walk))
    calendar.seed(day.addingTimeInterval(5 * 3600), task: proof.id)
    let (hours, _) = try await mount(CalendarPanel(w: w, calendar: calendar), height: 1700)
    let ruler = regions.markers.allObjects.first { $0.isDescendant(of: hours) && $0.bounds.height > 1200 }!
    drag.beginTaskDrag(ids: [proof.id], sourceKind: .other)
    drag.localPayload = proof.referenceText
    drag.beginDragging()
    // Reproduce both reported positions without changing scroll offsets.
    for y: CGFloat in [104, 1170] {
      let point = ruler.convert(CGPoint(x: 160, y: y + 3), to: hours)
      precondition(regions.track(point, in: hours))
      try await Task.sleep(for: .milliseconds(350))
      window.displayIfNeeded()
      let taskSlot = regions.landing(in: hours)!
      precondition(abs(ruler.convert(taskSlot, from: hours).minY - y) < 1)
      precondition(abs(taskSlot.width - (ruler.bounds.width - 46)) < 1)
      precondition(regions.landings.allObjects.filter { $0.isDescendant(of: hours) }.count == 1)
    }
    regions.leave()
    drag.endDrag(committed: false)
    try await Task.sleep(for: .milliseconds(300))
    print("PASS 02:00 and 22:30 task moves alone, Walk stays at 03:00")
    for commit in [false, true] {
      drag.beginEventDrag(payload: "proof", durationMinutes: 45)
      drag.localPayload = "proof"
      drag.beginDragging()
      let point = ruler.convert(CGPoint(x: 160, y: 120), to: hours)
      let card = DragCard.shared
      card.begin(CGSize(width: 230, height: 39), content: AnyView(Text("Studio visit")))
      card.move(windowPoint: hours.convert(point, to: nil))
      precondition(card.frame != nil)
      precondition(regions.track(point, in: hours))
      card.move(windowPoint: hours.convert(point, to: nil))
      precondition(card.frame == nil)
      try await Task.sleep(for: .milliseconds(350))
      window.displayIfNeeded()
      let slot = regions.landing(in: hours)!
      print("Hourly slot", slot, "in", ruler.bounds)
      precondition(abs(slot.height - 39) < 1 && abs(slot.width - (ruler.bounds.width - 46)) < 1)
      let step = ruler.convert(CGPoint(x: 160, y: 133), to: hours)
      precondition(regions.track(step, in: hours))
      try await Task.sleep(for: .milliseconds(180))
      window.displayIfNeeded()
      let moved = regions.landing(in: hours)!
      precondition(abs(abs(moved.minY - slot.minY) - 13) < 1 && moved.height == slot.height)
      // At 02:15 we end exactly at Walk. One step later we share its lane.
      // If Walk follows the dragged event, both positions would be half width.
      precondition(abs(moved.width - (slot.width - 4) / 2) < 1)
      let crossing = ruler.convert(CGPoint(x: 160, y: 172), to: hours)
      precondition(regions.track(crossing, in: hours))
      try await Task.sleep(for: .milliseconds(250))
      window.displayIfNeeded()
      let crossed = regions.landing(in: hours)!
      precondition(abs(crossed.minX - moved.minX) < 1 && abs(crossed.width - moved.width) < 1)
      precondition(regions.track(point, in: hours))
      if commit { precondition(regions.track(point, in: hours, commit: true)) }
      else {
        regions.leave()
        card.move(windowPoint: hours.convert(point, to: nil))
        precondition(card.frame?.size == card.sourceSize)
        card.finish()
      }
      drag.endDrag(committed: commit)
      try await Task.sleep(for: .milliseconds(400))
      window.displayIfNeeded()
      precondition(!regions.landings.allObjects.contains { $0.isDescendant(of: hours) })
      precondition(calendar.events.first?.start == day.addingTimeInterval(commit ? 8100 : 18000))
    }
    print("PASS Studio visit, 02:15 placeholder dimensions and cleanup after cancellation and release")
    // Cross Walk's start and release while the two blocks still overlap.
    drag.beginEventDrag(payload: "proof", durationMinutes: 45)
    drag.localPayload = "proof"
    drag.beginDragging()
    let later = ruler.convert(CGPoint(x: 160, y: 172), to: hours)
    for point in [ruler.convert(CGPoint(x: 160, y: 133), to: hours), later] {
      precondition(regions.track(point, in: hours))
      try await Task.sleep(for: .milliseconds(240))
      window.displayIfNeeded()
    }
    let preview = regions.landing(in: hours)!
    precondition(regions.track(later, in: hours, commit: true))
    drag.endDrag(committed: true)
    try await Task.sleep(for: .milliseconds(360))
    window.displayIfNeeded()
    let placed = PlacementProbe.views.allObjects.first {
      $0.isDescendant(of: hours) && $0.identifier?.rawValue == "proof"
    }!
    let finalFrame = placed.convert(placed.bounds, to: hours)
    print("Release frames", preview, finalFrame)
    precondition(abs(finalFrame.minX - preview.minX) < 1 && abs(finalFrame.width - preview.width) < 1)
    precondition(calendar.events.first?.start == day.addingTimeInterval(11700))
    print("PASS overlap release at 03:15", preview, finalFrame)
    for name in ["Focus", "Today", "Studio"] { precondition(w.saveView(named: name)) }
    let (list, rows) = try await mount(ObservedChoices(w: w))
    precondition(rows.count == 3)
    let session = regions.markers.allObjects.compactMap { $0 as? Region.Marker }
      .first { $0.isDescendant(of: list) && $0.savedMove != nil }!.savedMove!
    let order = w.savedViews.map(\.id)
    let other = SavedMove()
    other.begin(order[0], order: order)
    precondition(!regions.track(CGPoint(x: rows[2].midX, y: rows[2].midY), in: list))
    session.begin(order[0], order: order)
    precondition(other.source == nil)
    func drop(_ index: Int) -> Bool {
      regions.track(CGPoint(x: rows[index].midX, y: rows[index].midY), in: list, commit: true)
    }
    let hover = CGPoint(x: rows[2].midX, y: rows[2].midY)
    precondition(regions.track(hover, in: list))
    precondition(session.target == order[2] && session.shift(order[1]) == -1)
    regions.leave()
    precondition(session.target == nil)
    precondition(!drop(0))
    session.begin(order[0], order: order)
    precondition(drop(2) && w.savedViews.map(\.name) == ["Today", "Studio", "Focus"])
    try await Task.sleep(for: .milliseconds(600))
    session.begin(order[0], order: w.savedViews.map(\.id))
    precondition(drop(0) && w.savedViews.map(\.name) == ["Focus", "Today", "Studio"])
    print("PASS month edge, gap, cancel, saved view self-drop and both directions")
    precondition(regions.savedMove == nil)
    let (stack, _) = try await mount(CalendarDragSurface { GapRows(first: proof.id, second: second.id) })
    func rowY() -> CGFloat {
      window.displayIfNeeded()
      let view = regions.landings.allObjects.first { $0.isDescendant(of: stack) }!
      return view.convert(view.bounds, to: DragCard.shared.canvas!).minY
    }
    let start = rowY()
    drag.beginTaskDrag(ids: [proof.id], sourceKind: .other)
    try await Task.sleep(for: .milliseconds(80))
    let middle = rowY()
    try await Task.sleep(for: .milliseconds(300))
    let closed = rowY()
    precondition(abs(start - closed - 16) < 1)
    drag.endDrag(committed: false)
    try await Task.sleep(for: .milliseconds(80))
    let returning = rowY()
    try await Task.sleep(for: .milliseconds(300))
    precondition(abs(rowY() - start) < 1)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      precondition(middle > closed && middle < start && returning > closed && returning < start)
    }
    print("PASS measured row positions", start, middle, closed, returning, rowY())
  }
}
