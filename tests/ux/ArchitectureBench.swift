import AppKit

/// Native AppKit architectural & performance regression gate.
/// Verifies Section 12 budgets and invariants without SwiftUI:
/// - Warm destination switching (< 50 ms) & retained renderer identity
/// - Zero full sidebar reload on destination selection
/// - Zero inspector recreation on task selection change
/// - Selection update (< 8 ms)
/// - Hover processing (< 1 ms)
/// - Zero workspace/sidebar invalidation on tooltip display
/// - Scroll-position retention across destination switches
/// - Peer popover dismissal on destination navigation
@main @MainActor struct ArchitectureBench {
  static func main() {
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-arch.") == true)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()

    let model = TaskList()
    let desktop = taskDesktop(model)
    final class Window: TaskWindow {
      override var isKeyWindow: Bool { true }
    }
    let window = Window(
      contentRect: CGRect(x: -3000, y: 20, width: 1280, height: 800),
      styleMask: [.titled, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = desktop
    window.orderBack(nil)
    defer { window.close() }

    func settle(_ seconds: TimeInterval = 0.08) {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
      desktop.layoutSubtreeIfNeeded()
    }
    func until(_ label: String, _ ready: () -> Bool) {
      let deadline = Date(timeIntervalSinceNow: 3)
      while !ready() && Date() < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
      }
      precondition(ready(), "Timed out waiting for \(label)")
    }
    func descendants(_ view: NSView) -> [NSView] {
      [view] + view.subviews.flatMap(descendants)
    }

    until("workspace ready") { model.ready && desktop.bounds.width > 0 }
    until("tooltips registered") { HaruWindowTooltips.coordinator(for: window) != nil }

    // Seed tasks across Inbox and Today so list scrolling, selection, and switching are realistic.
    let today = Calendar.current.startOfDay(for: Date())
    let seeded = (0..<40).map { i in Todo(title: "Architecture Gate Task \(i)", revision: 1) }
    try! TaskAccess.create(seeded)
    model.refresh()
    model.browse(.all)
    let toSchedule = Array(model.visible.prefix(20))
    let dates = Dictionary(uniqueKeysWithValues: toSchedule.map { ($0.id.uuidString, TaskDate(today)) })
    precondition(model.change(toSchedule, "schedule", .taskDates(dates)), "Failed to schedule Today tasks")
    model.browse(.inbox)
    model.layout = .list
    model.rightSidebarVisible = true
    settle(0.25)

    // 1. Verify SidebarOutline zero-reload on destination selection switch.
    let outline = descendants(desktop).compactMap { $0 as? SidebarOutline }.first!
    outline.resetBenchCounters()

    // Capture initial TaskListTable renderer identity.
    let listRenderer = descendants(desktop).compactMap { $0 as? TaskListTable }.first!
    let listRendererID = ObjectIdentifier(listRenderer)

    // Warm up Inbox & Today destinations first.
    model.browse(.today)
    settle(0.15)
    model.browse(.inbox)
    settle(0.15)
    outline.resetBenchCounters()

    // 2. Measure warm destination switching (Inbox <-> Today) & assert renderer identity + zero sidebar reload.
    var switchTimesMs: [Double] = []
    for step in 0..<10 {
      let target: Scope = step % 2 == 0 ? .today : .inbox
      let t0 = CACurrentMediaTime()
      model.browse(target)
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
      desktop.layoutSubtreeIfNeeded()
      let elapsedMs = (CACurrentMediaTime() - t0) * 1000.0
      switchTimesMs.append(elapsedMs)
    }
    switchTimesMs.sort()
    let switchMedian = switchTimesMs[switchTimesMs.count / 2]
    let currentListRenderer = descendants(desktop).compactMap { $0 as? TaskListTable }.first!
    precondition(ObjectIdentifier(currentListRenderer) == listRendererID,
      "Retained TaskListTable renderer was recreated on warm destination switch")
    precondition(outline.reloadCount == 0,
      "Destination switch triggered \(outline.reloadCount) full sidebar reloads (expected 0)")
    precondition(switchMedian < 50.0,
      "Warm destination switching median \(switchMedian) ms exceeded 50 ms budget")
    print(String(format: "PASS warm destination switch median=%.2fms (budget <50ms), reloads=0, renderer retained", switchMedian))

    // 3. Verify scroll-position retention when leaving Inbox and returning.
    model.browse(.inbox)
    settle(0.15)
    if let table = currentListRenderer.tableViewForTesting, let scroll = table.enclosingScrollView {
      let targetY: CGFloat = 180
      scroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
      scroll.reflectScrolledClipView(scroll.contentView)
      settle(0.1)
      let savedY = scroll.contentView.bounds.origin.y
      if savedY > 10 {
        model.browse(.today)
        settle(0.15)
        model.browse(.inbox)
        settle(0.15)
        let restoredY = scroll.contentView.bounds.origin.y
        precondition(abs(restoredY - savedY) < 40,
          "Scroll position lost on returning to Inbox: saved=\(savedY), restored=\(restoredY)")
        print(String(format: "PASS scroll retention saved=%.1f restored=%.1f", savedY, restoredY))
      }
    }

    // 4. Verify selection update latency (< 8 ms) AND TaskPropertiesInspector identity reuse (no rebuild!).
    model.browse(.all)
    model.accessory.select(.properties, in: model)
    settle(0.2)
    let visible = model.visible
    precondition(visible.count >= 4, "Need at least 4 visible tasks")
    model.highlighted = visible[0].id
    settle(0.15)
    let initialEditor = descendants(desktop).compactMap { $0 as? AccessorySidebarTaskEditor }.first!
    let initialInspectorID = ObjectIdentifier(initialEditor.inspector)

    var selectionTimesMs: [Double] = []
    for i in 1..<min(10, visible.count) {
      let t0 = CACurrentMediaTime()
      model.highlighted = visible[i].id
      desktop.layoutSubtreeIfNeeded()
      let elapsedMs = (CACurrentMediaTime() - t0) * 1000.0
      selectionTimesMs.append(elapsedMs)
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.015))
    }
    selectionTimesMs.sort()
    let selectionMedian = selectionTimesMs[selectionTimesMs.count / 2]
    let afterEditor = descendants(desktop).compactMap { $0 as? AccessorySidebarTaskEditor }.first!
    precondition(ObjectIdentifier(afterEditor.inspector) == initialInspectorID,
      "TaskPropertiesInspector was recreated when switching selected task")
    precondition(selectionMedian < 8.0,
      "Selection update median \(selectionMedian) ms exceeded 8 ms budget")
    print(String(format: "PASS selection update median=%.2fms (budget <8ms), inspector reused in-place", selectionMedian))

    // 5. Verify hover processing (< 1 ms) via AppKitTaskCell.
    let cell = AppKitTaskCell(frame: CGRect(x: 0, y: 100, width: 640, height: 40))
    desktop.addSubview(cell)
    cell.configure(model, row: visible[0], section: TaskSection(day: nil, rows: []),
      properties: [], width: 640, artwork: AppKitTaskCell.Artwork(),
      style: TaskCellStyle(BoardStyle(displayScale: 2, dark: false, rtl: false)))
    var hoverTimesMs: [Double] = []
    for i in 0..<40 {
      let x: CGFloat = i % 2 == 0 ? 120 : 280
      let pt = cell.convert(CGPoint(x: x, y: 18), to: nil)
      let t0 = CACurrentMediaTime()
      _ = cell.acceptsPointer(pt)
      let elapsedMs = (CACurrentMediaTime() - t0) * 1000.0
      hoverTimesMs.append(elapsedMs)
    }
    hoverTimesMs.sort()
    let hoverMedian = hoverTimesMs[hoverTimesMs.count / 2]
    precondition(hoverMedian < 1.0, "Hover processing median \(hoverMedian) ms exceeded 1 ms budget")
    print(String(format: "PASS hover processing median=%.4fms (budget <1ms)", hoverMedian))

    // 6. Verify tooltip display triggers ZERO sidebar reloads and peer popovers dismiss on navigation.
    outline.resetBenchCounters()
    let tipCoordinator = HaruWindowTooltips.coordinator(for: window)!
    tipCoordinator.request(id: "gate-tip", content: HaruTooltipContent(title: "Gate"), anchorRect: CGRect(x: 40, y: 40, width: 24, height: 24))
    settle(0.05)
    precondition(outline.reloadCount == 0 && outline.reconfiguredRowCount == 0,
      "Tooltip request invalidated sidebar outline")
    tipCoordinator.dismiss(reason: .pointerExit)

    var peerDismissed = false
    let peer = window.presentations.open(peerID: "gate-popover")
    let obs = window.presentations.observe { active in
      if active != peer { peerDismissed = true }
    }
    model.browse(.today)
    settle(0.1)
    window.presentations.removeObserver(obs)
    precondition(peerDismissed && window.presentations.activePeer == nil,
      "Destination navigation must dismiss active peer presentations")
    print("PASS tooltip isolation & navigation peer dismissal")

    // 7. Verify all sidebar views transition cleanly with mutually exclusive headers
    //    and retained TaskListTable identity when returning from non-native views.
    func assertExclusiveHeader(_ label: String, expectToolbar: Bool) {
      let toolbars = descendants(desktop).compactMap { $0 as? TaskToolbar }.filter { !$0.isHidden }
      let paneHeaders = descendants(desktop).compactMap { $0 as? TaskPaneHeader }.filter { !$0.isHidden }
      if expectToolbar {
        precondition(toolbars.count == 1 && paneHeaders.isEmpty,
          "[\(label)] Expected 1 visible TaskToolbar and 0 TaskPaneHeader, got toolbars=\(toolbars.count) headers=\(paneHeaders.count)")
      } else {
        precondition(toolbars.isEmpty && paneHeaders.count == 1,
          "[\(label)] Expected 0 visible TaskToolbar and 1 TaskPaneHeader, got toolbars=\(toolbars.count) headers=\(paneHeaders.count)")
        precondition(paneHeaders[0].bounds.width > 100,
          "[\(label)] TaskPaneHeader laid out with invalid width \(paneHeaders[0].bounds.width)")
      }
    }

    let sidebarTour: [(String, Bool, () -> Void)] = [
      ("Inbox", true, { model.browse(.inbox) }),
      ("Today", true, { model.browse(.today) }),
      ("Upcoming", true, { model.browse(.upcoming) }),
      ("All", true, { model.browse(.all) }),
      ("Projects", false, { model.openPortfolio() }),
      ("Habits", false, { model.browse(.habits) }),
      ("History", true, { model.browse(.done) }),
      ("Trash", false, { model.browse(.trash) }),
      ("InboxReturn", true, { model.browse(.inbox) }),
    ]
    outline.resetBenchCounters()
    for (name, expectToolbar, navigate) in sidebarTour {
      navigate()
      settle(0.06)
      assertExclusiveHeader(name, expectToolbar: expectToolbar)
    }
    let afterTourRenderer = descendants(desktop).compactMap { $0 as? TaskListTable }.first!
    precondition(ObjectIdentifier(afterTourRenderer) == listRendererID,
      "TaskListTable was recreated after touring non-native sidebar destinations")
    precondition(outline.reloadCount == 0,
      "Sidebar tour triggered \(outline.reloadCount) full sidebar reloads (expected 0)")
    print("PASS full sidebar destination tour (headers exclusive, renderer retained, reloads=0)")

    // 8. Verify entering and exiting Task Detail retains TaskListTable & scroll position,
    //    keeps headers mutually exclusive, and renders breadcrumbs without zero-width/ellipsis flicker.
    model.browse(.inbox)
    settle(0.1)
    let targetTask = model.visible[0]
    var savedDetailScrollY: CGFloat = 0
    if let table = afterTourRenderer.tableViewForTesting, let scroll = table.enclosingScrollView {
      scroll.contentView.scroll(to: NSPoint(x: 0, y: 180))
      scroll.reflectScrolledClipView(scroll.contentView)
      settle(0.06)
      savedDetailScrollY = scroll.contentView.bounds.origin.y
    }

    let detailEnterT0 = CACurrentMediaTime()
    model.selected = targetTask.id
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    desktop.layoutSubtreeIfNeeded()
    let detailEnterMs = (CACurrentMediaTime() - detailEnterT0) * 1000.0
    assertExclusiveHeader("TaskDetailEnter", expectToolbar: false)
    let detailHeader = descendants(desktop).compactMap { $0 as? TaskPaneHeader }.first(where: { !$0.isHidden })!
    let detailTitle = descendants(detailHeader).compactMap { $0 as? TaskBreadcrumbTitleControl }.first!
    precondition(detailTitle.titleText == targetTask.name && detailTitle.frame.width > 20,
      "TaskDetail breadcrumb title not laid out immediately: text=\(detailTitle.titleText) width=\(detailTitle.frame.width)")
    let inboxCrumb = descendants(detailHeader).compactMap { $0 as? HeaderPillButton }
      .first(where: { $0.title == "Inbox" })
    precondition(inboxCrumb != nil && inboxCrumb!.isHidden == false && inboxCrumb!.frame.width > 20,
      "TaskDetail ancestor breadcrumb missing or hidden on entry")
    let ellipsisCrumb = descendants(detailHeader).compactMap { $0 as? HeaderPillButton }
      .first(where: { $0.leadingSymbol == "ellipsis" })
    precondition(ellipsisCrumb == nil || ellipsisCrumb!.isHidden,
      "TaskDetail breadcrumb flashed ellipsis at full window width")

    let detailExitT0 = CACurrentMediaTime()
    model.selected = nil
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    desktop.layoutSubtreeIfNeeded()
    let detailExitMs = (CACurrentMediaTime() - detailExitT0) * 1000.0
    assertExclusiveHeader("TaskDetailExit", expectToolbar: true)
    let afterDetailRenderer = descendants(desktop).compactMap { $0 as? TaskListTable }.first!
    precondition(ObjectIdentifier(afterDetailRenderer) == listRendererID,
      "TaskListTable was destroyed/recreated across Task Detail enter/exit")
    precondition(!afterDetailRenderer.isHidden,
      "TaskListTable remained hidden after exiting Task Detail")
    if savedDetailScrollY > 10,
      let table = afterDetailRenderer.tableViewForTesting, let scroll = table.enclosingScrollView
    {
      let restoredY = scroll.contentView.bounds.origin.y
      precondition(abs(restoredY - savedDetailScrollY) < 40,
        "Scroll position lost across Task Detail: saved=\(savedDetailScrollY) restored=\(restoredY)")
    }
    print(String(format: "PASS task detail enter=%.2fms exit=%.2fms (renderer & scroll retained, breadcrumbs immediate)",
      detailEnterMs, detailExitMs))
    print("PASS ArchitectureBench")
  }
}
