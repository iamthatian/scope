import AppKit
#if SIDEBAR_MODULE
@testable import HaruBench
#endif

@MainActor private final class SidebarFrames: NSObject {
  // Display-link callbacks and presentation-layer positions, not GPU present times.
  var samples: [(Double, CGFloat)] = []
  weak var testedPanel: TaskSidebarHost?
  @objc func tick(_ link: CADisplayLink) {
    samples.append((CACurrentMediaTime(), testedPanel?.host.layer?.presentation()?.transform.m41 ?? 0))
  }

  func exercise(_ window: NSWindow, model: AppModel, detail: Bool, hz: Int) {
    func hosts(_ view: NSView) -> [TaskSidebarHost] {
      if let host = view as? TaskSidebarHost { return [host] }
      return view.subviews.flatMap(hosts)
    }
    let all = hosts(window.contentView!).sorted { $0.frame.width < $1.frame.width }
    // Full task detail replaces the collection inspector, keeping navigation.
    precondition(all.count == (detail ? 1 : 2), "Unexpected sidebar count")
    precondition(model.showsTaskDetail == detail)
    let link = window.displayLink(target: self, selector: #selector(tick))
    let rate = Float(hz)
    link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
    link.add(to: .main, forMode: .common)
    defer { link.invalidate() }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.18))
    for (index, panel) in all.enumerated() {
      testedPanel = panel
      let left = index == 0
      for show in [left, !left] {
        samples.removeAll(keepingCapacity: true)
        let start = CACurrentMediaTime()
        if left { UserDefaults.standard.set(show, forKey: "TaskSidebarVisible") }
        else { model.rightSidebarVisible = show }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.42))
        let distance = panel.frame.width
        let moving = samples.filter { abs($0.1) > 0.1 && abs($0.1) < distance - 0.1 }
        let gaps = zip(samples, samples.dropFirst()).map { ($1.0 - $0.0) * 1000 }.sorted()
        precondition(!gaps.isEmpty, "No display callbacks")
        let median = gaps[gaps.count / 2]
        let delay = ((moving.first?.0 ?? start) - start) * 1000
        print(detail ? "editor" : "list", left ? "left" : "right", show ? "open" : "close",
          "requested", hz, "observed", Int((1000 / median).rounded()), "moving", moving.count,
          "first ms", Int(delay), "p95 gap", gaps[gaps.count * 95 / 100], "max", gaps.last!,
          "late", gaps.filter { $0 > 1500 / Double(hz) }.count)
        fflush(stdout)
        guard panel.shown == show && panel.host.isHidden != show else {
          fatalError("Expected shown=\(show), got \(String(describing: panel.shown)), hidden=\(panel.host.isHidden)")
        }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
          let positions = moving.map { abs($0.1) }
          guard Set(positions).count >= hz / 10 else { fatalError("Too few intermediate positions \(positions)") }
          guard zip(positions, positions.dropFirst()).allSatisfy({
            show ? $1 <= $0 + 1 : $1 >= $0 - 1
          }) else { fatalError("Panel reversed direction \(positions)") }
        }
      }
    }
  }
}

// Compile with the Tasks HARU_BENCH sources and run with an isolated test library.
@main @MainActor struct TaskSidebarSmoke {
  static func checkLayout(_ window: NSWindow, model: AppModel, panel: TaskSidebarHost) {
    let calendar = model.accessory.session(in: model).calendar
    let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
    model.create("Second all-day task")
    model.selected = nil
    model.highlighted = nil
    let rows = Array(model.visible.prefix(2))
    precondition(rows.count == 2)
    let dates = Dictionary(uniqueKeysWithValues: rows.map { ($0.id.uuidString, TaskDate(tomorrow)) })
    precondition(model.change(rows, "schedule", .taskDates(dates)), model.error ?? "Failed to schedule fixture")
    func settle() {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
      window.contentView?.layoutSubtreeIfNeeded()
    }
    func frame(_ key: String) -> CGRect {
      guard let frame = SidebarLayoutProbe.frames[key] else { fatalError("Missing layout for \(key)") }
      return frame
    }
    let limits = HaruMetrics.inspectorLimits
    let root = window.contentView!
    let chrome = WindowChromeGeometry.measure(window: window, root: root)
    let axisTolerance = 0.5 / max(1, window.backingScaleFactor) + 0.001
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      window.appearance = NSAppearance(named: appearance)
      for width in [limits.lowerBound, HaruMetrics.inspectorWidth, limits.upperBound] {
        UserDefaults.standard.set(width, forKey: "TaskAccessoryWidth")
        calendar.date = tomorrow
        for page in SidebarPage.allCases {
          model.accessory.select(page, in: model)
          settle()
          let track = frame("switcher")
          let header = frame(String(describing: page))
          let bounds = panel.convert(panel.bounds, to: window.contentView!)
          precondition(panel.bounds.width == width)
          precondition(track.size == CGSize(width: 120, height: 30) && abs(track.midX - bounds.midX) < 1)
          let axis = chrome.centerY(in: panel)
          precondition(
            abs(track.midY - axis) <= axisTolerance
              && header.minX == bounds.minX + 16 && header.width == width - 32,
            "page=\(page) width=\(width) bounds=\(bounds) track=\(track) axis=\(axis) header=\(header)")
          precondition(header.minY == 56 && header.height == 28,
            "page=\(page) width=\(width) header=\(header)")
        }
        let today = frame("today")
        precondition(today.height == 24 && today.midY == frame("schedule").midY)
        precondition(frame("allDay").height == 60, "Unexpected all-day height \(frame("allDay"))")
        calendar.date = Date()
        settle()
        precondition(frame("today") == today, "Disabling Today moved date navigation")
      }
    }
    model.create("Third all-day task")
    model.create("Fourth all-day task")
    model.selected = nil
    model.highlighted = nil
    let extra = model.items.filter { dates[$0.id.uuidString] == nil }
    precondition(extra.count == 2)
    let more = Dictionary(uniqueKeysWithValues: extra.map { ($0.id.uuidString, TaskDate(tomorrow)) })
    precondition(model.change(extra, "schedule", .taskDates(more)))
    calendar.date = tomorrow
    settle()
    precondition(frame("allDay").height == 108, "Long all-day list should scroll")
    print("PASS sidebar spacing and calendar layout in Aqua and Dark Aqua")
  }

  static func main() {
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-interactions.") == true)
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    UserDefaults.standard.set(false, forKey: "TaskSidebarVisible")
    // Seed the editor content durably. A live body binding can leave a draft
    // that blocks the schedule commands later in this fixture.
    let body = String(repeating: "Planning and interaction design for the document editor. ", count: 18)
    try! TaskAccess.create([Todo(title: "Consolidated planning and interaction design", body: body, revision: 1)])
    let model = AppModel()
    precondition(model.ready)
    model.browse(.inbox)
    model.layout = .list
    model.selected = nil
    model.highlighted = nil
    precondition(model.accessory.page(in: model) == .tasks)
    model.highlighted = model.visible.first!.id
    precondition(model.accessory.page(in: model) == .tasks, "Highlight changed Inbox page")
    model.highlighted = nil
    let inbox = model.accessory.session(in: model)
    precondition(inbox.source == "scope.Today")
    let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
    let position = inbox.schedulePosition(on: tomorrow)
    precondition(position.offset.y == 8 * CalendarPanel.hourHeight - 8)
    position.offset.y = 0
    precondition(inbox.schedulePosition(on: tomorrow).offset.y == 0)
    position.offset.y = 8 * CalendarPanel.hourHeight - 8
    model.rightSidebarVisible = true
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1440, height: 800),
      styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    let desktop = taskDesktop(model)
    window.contentView = desktop
    window.alphaValue = 0.01
    window.orderBack(nil)
    defer { window.orderOut(nil) }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    let bar = descendants(desktop).compactMap { $0 as? PaneNavigationBar }.first!
    let canvas = descendants(desktop).compactMap { $0 as? TaskListTable }.first!
    let frame = canvas.frame
    let viewport = canvas.tableViewForTesting!.visibleRect
    precondition(
      desktop.convert(canvas.bounds, from: canvas).minY
        == TaskHeaderMetrics.navigation + TaskHeaderMetrics.strip)
    precondition(canvas.tableViewForTesting!.enclosingScrollView?.frame.minY == 0)
    for label in ["Filter", "Display", "Display"] {
      let button = descendants(bar).compactMap { $0 as? BoardButton }.first { $0.accessibilityLabel() == label }!
      button.click()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.1))
      precondition(canvas.frame == frame && canvas.tableViewForTesting!.visibleRect == viewport)
    }
    bar.dismissConfiguration()
    print("PASS collection header and stable filter/display viewport")
    let title = descendants(bar).first { $0.accessibilityLabel() == Scope.inbox.label }!
    for show in [true, false] {
      UserDefaults.standard.set(show, forKey: "TaskSidebarVisible")
      let end = Date().addingTimeInterval(0.5)
      var previous = desktop.convert(title.bounds, from: title).minX
      repeat {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.008))
        desktop.layoutSubtreeIfNeeded()
        let x = desktop.convert(title.bounds, from: title).minX
        precondition(x >= 199, "Title overlapped navigation at \(x)")
        precondition(show ? x >= previous - 1 : x <= previous + 1, "Title reversed direction")
        let leadingHit = desktop.hitTest(bar.convert(CGPoint(x: 90, y: 22), to: nil))
        precondition(
          !(leadingHit is HeaderPillButton || leadingHit is TaskBreadcrumbTitleControl),
          "Leading content overlapped window controls")
        previous = x
      } while Date() < end
      let paneX = desktop.convert(bar.bounds, from: bar).minX
      precondition(show ? paneX >= 210 : paneX < 1)
    }
    let frames = SidebarFrames()
    let maximum = window.screen?.maximumFramesPerSecond ?? 60
    print("Display maximum", maximum)
    func editor(in view: NSView) -> ListTextView? {
      if let text = view as? ListTextView, text.string.contains("Planning and interaction") { return text }
      return view.subviews.lazy.compactMap { editor(in: $0) }.first
    }
    let selection = NSRange(location: 23, length: 140)
    for detail in [false, true] {
      if detail {
        let row = model.visible.first!
        model.selected = row.id
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
        guard let text = editor(in: desktop) else { fatalError("Missing task editor") }
        text.setSelectedRange(selection)
      }
      for hz in [60, 120] where hz <= maximum {
        frames.exercise(window, model: model, detail: detail, hz: hz)
        if detail { precondition(editor(in: desktop)?.selectedRange() == selection) }
      }
    }
    model.selected = nil
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.5))
    frames.exercise(window, model: model, detail: false, hz: 60)
    for _ in 0..<4 {
      model.rightSidebarVisible.toggle()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.045))
    }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.28))
    guard let panel = frames.testedPanel else { fatalError("Inspector was remounted") }
    precondition(model.rightSidebarVisible && panel.shown == true && !panel.host.isHidden, "Inspector disappeared")
    let finalX = panel.host.layer?.presentation()?.transform.m41 ?? 0
    precondition(abs(finalX) < 0.1, "Inspector stopped offscreen at \(finalX)")
    let sidebarRect = panel.convert(panel.bounds, to: desktop)
    precondition(abs(sidebarRect.maxX - desktop.bounds.maxX) < 1 && sidebarRect.minY == 0)
    let list = descendants(desktop).compactMap { $0 as? TaskListTable }.first!
    func desktopRect(_ view: NSView) -> CGRect { view.convert(view.bounds, to: desktop) }
    precondition(abs(sidebarRect.minX - desktopRect(list).maxX) < 1, "Single allocation for native list and sidebar")
    for page in SidebarPage.allCases {
      model.accessory.select(page, in: model)
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
      precondition(desktopRect(list).maxX == sidebarRect.minX, "Paging changed list geometry")
    }
    checkLayout(window, model: model, panel: panel)
    precondition(model.openBeside(.collection(.all)))
    model.secondPane?.layout = .list
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.6))
    let panes = descendants(desktop).compactMap { $0 as? TaskListTable }
      .sorted { desktopRect($0).minX < desktopRect($1).minX }
    precondition(panes.count == 2 && desktopRect(panes[0]).maxX <= desktopRect(panes[1]).minX, "Native panes overlap")
    precondition(abs(desktopRect(panes[0]).width - desktopRect(panes[1]).width) < 3, "Initial split is not balanced")
    for (index, pane) in panes.enumerated() {
      desktop.activatePane(at: pane.convert(CGPoint(x: 40, y: 80), to: nil))
      precondition(model.secondaryActive == (index == 1))
    }
    model.closePane(model.secondPane!)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.4))
    precondition(model.accessoryVisible && model.accessory.page(in: model) == .schedule)
    print("PASS native pane geometry, focus and page restoration")
    print("PASS sidebar motion, title clearance, hit testing, text selection and rapid reversals")
  }
}
