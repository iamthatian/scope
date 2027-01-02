import AppKit
import QuartzCore

private final class ArchitectureKeyWindow: HaruPointerWindow {
  override var isKeyWindow: Bool { true }
}

private final class DisclosureDraggingInfo: NSObject, NSDraggingInfo {
  var mockWindow: NSWindow?
  var animatesToDestination: Bool = false
  var draggingDestinationWindow: NSWindow? { mockWindow }
  var draggingSourceOperationMask: NSDragOperation { .move }
  var draggingLocation: NSPoint { .zero }
  var draggedImageLocation: NSPoint { .zero }
  var draggedImage: NSImage? { nil }
  var draggingPasteboard: NSPasteboard { .general }
  var draggingSource: Any? { nil }
  var draggingSequenceNumber: Int { 1 }
  var draggingFormation: NSDraggingFormation = .default
  var numberOfValidItemsForDrop: Int = 1
  var springLoadingHighlight: NSSpringLoadingHighlight { .none }
  func slideDraggedImage(to screenPoint: NSPoint) {}
  func resetSpringLoading() {}
  func enumerateDraggingItems(
    options enumOpts: NSDraggingItemEnumerationOptions = [],
    for view: NSView?,
    classes classArray: [AnyClass],
    searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
  ) {}
}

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
  static func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants)
  }

  static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let index = min(
      sorted.count - 1,
      max(0, Int((fraction * Double(sorted.count)).rounded(.up)) - 1))
    return sorted[index]
  }

  static func isVisible(_ view: NSView, in window: NSWindow) -> Bool {
    view.window === window && !view.isHiddenOrHasHiddenAncestor
      && view.visibleRect.width > 0 && view.visibleRect.height > 0
  }

  /// Drain queued main-queue commits and Observation follow-ups without adding
  /// fixed sleeps to the measured interval. An async marker stops the run loop
  /// immediately after the work that queued ahead of it has run.
  static func drainMainQueue() {
    for _ in 0..<3 {
      var finished = false
      DispatchQueue.main.async {
        finished = true
        CFRunLoopStop(CFRunLoopGetMain())
      }
      let deadline = Date(timeIntervalSinceNow: 2)
      while !finished && Date() < deadline {
        _ = CFRunLoopRunInMode(.defaultMode, 0.05, false)
      }
      precondition(finished, "Main queue did not drain")
    }
  }

  /// Complete a model commit through the queued workspace transaction and
  /// layout pass before stopping latency. AppKit defers rasterization of the
  /// offscreen gate window, so drawing is measured separately by hover tests.
  static func finishModelWork(desktop: NSView, window: NSWindow, trace: Bool = false) {
    let t0 = CACurrentMediaTime()
    drainMainQueue()
    let t1 = CACurrentMediaTime()
    desktop.layoutSubtreeIfNeeded()
    let t2 = CACurrentMediaTime()
    CATransaction.flush()
    if trace {
      let t3 = CACurrentMediaTime()
      print(String(format: "TRACE   phases drain=%.2fms layout=%.2fms flush=%.2fms",
        (t1 - t0) * 1000, (t2 - t1) * 1000, (t3 - t2) * 1000))
    }
  }

  /// Section disclosure is renderer-local: a single click toggles the section
  /// through the typed invalidation path without storage queries, full table
  /// reloads, toolbar reconciliation or renderer replacement.
  static func runSectionDisclosureGate(
    model: TaskList, desktop: TaskWindowContent, window: NSWindow, listRendererID: ObjectIdentifier
  ) {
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
    guard let project = model.createProject(named: "Disclosure Gate") else {
      preconditionFailure("Could not create section disclosure fixture project")
    }
    let highParent = Todo(title: "Disclosure Parent", priority: 3, revision: 1, collectionID: project.id)
    let highChild = Todo(title: "Disclosure Child", priority: 3, parentID: highParent.id.uuidString,
      revision: 1, collectionID: project.id)
    let mediumA = Todo(title: "Disclosure Medium A", priority: 2, revision: 1, collectionID: project.id)
    let mediumB = Todo(title: "Disclosure Medium B", priority: 2, revision: 1, collectionID: project.id)
    let lowTask = Todo(title: "Disclosure Low", priority: 1, revision: 1, collectionID: project.id)
    for task in [highParent, highChild, mediumA, mediumB, lowTask] {
      try! TaskAccess.create([task])
    }
    model.refresh()
    model.selected = nil
    model.browse(group: project.id)
    model.setGrouping("Priority")
    ArchitectureBench.finishModelWork(desktop: desktop, window: window)
    settle(0.2)
    let disclosureRenderer = descendants(desktop).compactMap { $0 as? TaskListTable }.first!
    precondition(ObjectIdentifier(disclosureRenderer) == listRendererID,
      "Section disclosure test lost the retained TaskListTable renderer")
    guard let disclosureTable = disclosureRenderer.tableViewForTesting else {
      preconditionFailure("List renderer is not mounted in a table")
    }
    guard let highSection = model.sections.first(where: { $0.label == "High" }),
      let mediumSection = model.sections.first(where: { $0.label == "Medium" }),
      let lowSection = model.sections.first(where: { $0.label == "Low" })
    else { preconditionFailure("Priority grouping did not build High/Medium/Low sections") }
    let highIDs = Set([highParent.id, highChild.id])
    precondition(highSection.rows.contains(where: { $0.id == highParent.id })
      && highSection.rows.contains(where: { $0.id == highChild.id }))

    func sectionHeader(_ title: String) -> NSView? {
      descendants(disclosureRenderer).first {
        String(describing: type(of: $0)) == "DisclosureHeaderView" && $0.accessibilityLabel() == title
      }
    }
    func clickSectionHeader(_ title: String) -> NSView {
      guard let header = sectionHeader(title) else {
        preconditionFailure("Missing disclosure header \(title)")
      }
      header.layoutSubtreeIfNeeded()
      let point = header.convert(CGPoint(x: 6, y: header.bounds.midY), to: nil)
      func event(_ type: NSEvent.EventType) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      }
      header.mouseDown(with: event(.leftMouseDown))
      header.mouseUp(with: event(.leftMouseUp))
      ArchitectureBench.finishModelWork(desktop: desktop, window: window)
      return header
    }
    func arrowAnimationKeys(_ header: NSView) -> [String] {
      header.layer?.sublayers?.flatMap { $0.animationKeys() ?? [] } ?? []
    }

    let baselineRows = disclosureTable.numberOfRows
    let highRowCount = highSection.rows.count
    precondition(highRowCount == 2 && baselineRows >= highRowCount + 4,
      "Unexpected disclosure fixture rows: baseline=\(baselineRows) high=\(highRowCount)")
    precondition(sectionHeader("High")?.superview != nil, "Section header was not realized")

    let queriesBefore = Storage.queryCount
    let reloadsBefore = TaskTableSurface.Coordinator.fullReloadCount
    let foldsBefore = TaskTableSurface.Coordinator.foldDeltaCount

    // Collapse with one click. Every nested row disappears while the other
    // sections remain visible, with no storage work or full table reload.
    _ = clickSectionHeader("High")
    precondition(model.foldedSections.contains(highSection.id), "Single click did not collapse section")
    precondition(disclosureTable.numberOfRows == baselineRows - highRowCount,
      "Collapsed section left \(disclosureTable.numberOfRows) rows, expected \(baselineRows - highRowCount)")
    let collapsedIDs = Set(model.displayedRows.map(\.id))
    precondition(collapsedIDs.isDisjoint(with: highIDs), "Collapsed section still contributed rows")
    precondition(collapsedIDs.contains(mediumA.id) && collapsedIDs.contains(mediumB.id)
      && collapsedIDs.contains(lowTask.id), "Collapsing High changed another section")
    precondition(!model.foldedSections.contains(mediumSection.id)
      && !model.foldedSections.contains(lowSection.id), "Other section folds changed")
    precondition(Storage.queryCount == queriesBefore, "Section disclosure issued storage queries")
    precondition(TaskTableSurface.Coordinator.fullReloadCount == reloadsBefore,
      "Section disclosure reloaded the full table")
    precondition(TaskTableSurface.Coordinator.foldDeltaCount > foldsBefore,
      "Section disclosure did not use the incremental fold delta")

    // Expand with one click, restoring every nested row.
    _ = clickSectionHeader("High")
    precondition(!model.foldedSections.contains(highSection.id), "Single click did not expand section")
    precondition(disclosureTable.numberOfRows == baselineRows, "Expanded section did not restore rows")
    precondition(Set(model.displayedRows.map(\.id)).isSuperset(of: highIDs),
      "Expanded section did not restore nested task visibility")
    precondition(Storage.queryCount == queriesBefore, "Section expansion issued storage queries")
    precondition(TaskTableSurface.Coordinator.fullReloadCount == reloadsBefore,
      "Section expansion reloaded the full table")

    // A nested task fold survives collapsing and reopening its section.
    model.setFold(highParent.id, collapsed: true)
    ArchitectureBench.finishModelWork(desktop: desktop, window: window)
    precondition(model.folded.contains(highParent.id) && !model.displayedRows.contains(where: { $0.id == highChild.id }))
    let nestedFoldedRows = disclosureTable.numberOfRows
    _ = clickSectionHeader("High")
    precondition(model.foldedSections.contains(highSection.id) && disclosureTable.numberOfRows == nestedFoldedRows - 1,
      "Collapsing a section with a folded subtree did not remove its remaining parent row")
    _ = clickSectionHeader("High")
    precondition(!model.foldedSections.contains(highSection.id)
      && model.folded.contains(highParent.id)
      && disclosureTable.numberOfRows == nestedFoldedRows
      && !model.displayedRows.contains(where: { $0.id == highChild.id }),
      "Reopening a section lost its nested task fold state")
    model.setFold(highParent.id, collapsed: false)
    ArchitectureBench.finishModelWork(desktop: desktop, window: window)
    precondition(Set(model.displayedRows.map(\.id)).isSuperset(of: highIDs),
      "Restoring the nested fold did not restore child visibility")

    // Section disclosure survives leaving the destination and returning.
    _ = clickSectionHeader("High")
    precondition(model.foldedSections.contains(highSection.id))
    let collapsedRows = disclosureTable.numberOfRows
    model.browse(.today)
    ArchitectureBench.finishModelWork(desktop: desktop, window: window)
    settle(0.05)
    model.browse(group: project.id)
    ArchitectureBench.finishModelWork(desktop: desktop, window: window)
    if model.filter.grouping != "Priority" {
      model.setGrouping("Priority")
      ArchitectureBench.finishModelWork(desktop: desktop, window: window)
    }
    settle(0.1)
    precondition(model.foldedSections.contains(highSection.id),
      "Section fold state was lost after switching views and returning")
    precondition(disclosureTable.numberOfRows == collapsedRows,
      "Restored section fold did not match its collapsed rows")

    // Reduced Motion removes both the row and arrow disclosure animations.
    settle(0.2)
    TaskListMotion.benchOverride = true
    defer { TaskListMotion.benchOverride = nil }
    TaskTableSurface.Coordinator.lastFoldDuration = -1
    let reducedHeader = clickSectionHeader("High")
    precondition(!model.foldedSections.contains(highSection.id))
    precondition(TaskTableSurface.Coordinator.lastFoldDuration == 0,
      "Reduced Motion still animated disclosure rows for \(TaskTableSurface.Coordinator.lastFoldDuration)s")
    precondition(!arrowAnimationKeys(reducedHeader).contains("disclosure-rotation"),
      "Reduced Motion still added a disclosure arrow animation")
    TaskListMotion.benchOverride = nil

    // Spring-loaded expansion while dragging over a collapsed section works,
    // and cancelling the drag restores the collapsed state.
    _ = clickSectionHeader("High")
    precondition(model.foldedSections.contains(highSection.id))
    settle(0.05)
    DragSessionCoordinator.shared.cancelDrag()
    DragSessionCoordinator.shared.beginTaskDrag(ids: [mediumA.id], itemHeight: 34, itemWidth: 600,
      sourceKind: .listRow)
    let dragInfo = DisclosureDraggingInfo()
    dragInfo.mockWindow = window
    guard let collapsedAccessory = sectionHeader("High")?.superview else {
      preconditionFailure("Collapsed section header has no drop accessory")
    }
    precondition(collapsedAccessory.draggingUpdated(dragInfo).contains(.move),
      "Collapsed section did not accept the drag hover")
    until("spring-loaded section expansion") { !model.foldedSections.contains(highSection.id) }
    DragSessionCoordinator.shared.endDrag(committed: true)
    ArchitectureBench.finishModelWork(desktop: desktop, window: window)
    precondition(!model.foldedSections.contains(highSection.id)
      && disclosureTable.numberOfRows == baselineRows,
      "Spring-loaded section expansion did not reveal its rows")

    _ = clickSectionHeader("High")
    precondition(model.foldedSections.contains(highSection.id))
    DragSessionCoordinator.shared.beginTaskDrag(ids: [mediumA.id], itemHeight: 34, itemWidth: 600,
      sourceKind: .listRow)
    guard let cancelAccessory = sectionHeader("High")?.superview else {
      preconditionFailure("Collapsed section header has no drop accessory")
    }
    precondition(cancelAccessory.draggingUpdated(dragInfo).contains(.move))
    until("spring-loaded section expansion before cancel") { !model.foldedSections.contains(highSection.id) }
    DragSessionCoordinator.shared.cancelDrag()
    ArchitectureBench.finishModelWork(desktop: desktop, window: window)
    precondition(model.foldedSections.contains(highSection.id)
      && disclosureTable.numberOfRows == collapsedRows,
      "Cancelled spring-loaded section hover did not restore the collapsed state")
    print("PASS section disclosure (single click, nested folds, restore, reduced motion, spring-load, zero storage/reloads)")
  }

  static func main() {
    setbuf(stdout, nil)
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

    // Seed a large enough library that list layout, scrolling, selection and
    // destination switching exercise real viewport work rather than a toy set.
    let today = Calendar.current.startOfDay(for: Date())
    let seededCount = Int(ProcessInfo.processInfo.environment["HARU_ARCH_TASKS"] ?? "") ?? 160
    let seeded = (0..<seededCount).map { i in Todo(title: "Architecture Gate Task \(i)", revision: 1) }
    try! TaskAccess.create(seeded)
    model.refresh()
    model.browse(.all)
    let scheduleCount = max(1, Int(Double(seededCount) * 0.75))
    let toSchedule = Array(model.visible.prefix(scheduleCount))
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

    // 2. Measure warm destination switching (Inbox <-> Today) through completed
    //    layout/display work and assert renderer identity + zero sidebar reload.
    let traceTiming = ProcessInfo.processInfo.environment["HARU_ARCH_TRACE"] != nil
    WorkspaceTransitionMetrics.reset()
    var switchTimesMs: [Double] = []
    for step in 0..<40 {
      let target: Scope = step % 2 == 0 ? .today : .inbox
      let t0 = CACurrentMediaTime()
      model.browse(target)
      let tBrowse = CACurrentMediaTime()
      ArchitectureBench.finishModelWork(desktop: desktop, window: window, trace: traceTiming && step < 4)
      let tEnd = CACurrentMediaTime()
      let elapsedMs = (tEnd - t0) * 1000.0
      switchTimesMs.append(elapsedMs)
      if traceTiming, step < 4 {
        print(String(format: "TRACE switch %d browse=%.2fms complete=%.2fms total=%.2fms",
          step, (tBrowse - t0) * 1000, (tEnd - tBrowse) * 1000, elapsedMs))
      }
    }
    if traceTiming {
      let prep = WorkspaceTransitionMetrics.preparationTimes.sorted()
      print(String(format: "TRACE prepare commits=%d p50=%.2fms p95=%.2fms listUpdates=%d ops=%d/%d/%d",
        prep.count, WorkspaceTransitionMetrics.percentile(prep, 0.5),
        WorkspaceTransitionMetrics.percentile(prep, 0.95),
        WorkspaceTransitionMetrics.listUpdates, WorkspaceTransitionMetrics.paneLayouts,
        WorkspaceTransitionMetrics.rendererActivations, WorkspaceTransitionMetrics.rendererPreparations))
    }
    switchTimesMs.sort()
    let switchMedian = ArchitectureBench.percentile(switchTimesMs, 0.5)
    let switchP95 = ArchitectureBench.percentile(switchTimesMs, 0.95)
    let currentListRenderer = descendants(desktop).compactMap { $0 as? TaskListTable }.first!
    precondition(ObjectIdentifier(currentListRenderer) == listRendererID,
      "Retained TaskListTable renderer was recreated on warm destination switch")
    precondition(outline.reloadCount == 0,
      "Destination switch triggered \(outline.reloadCount) full sidebar reloads (expected 0)")
    precondition(switchMedian < 50.0 && switchP95 < 50.0,
      "Warm destination switching median \(switchMedian)ms / p95 \(switchP95)ms exceeded 50 ms budget")
    print(String(format: "PASS warm destination switch median=%.2fms p95=%.2fms (budget <50ms), reloads=0, renderer retained, tasks=%d",
      switchMedian, switchP95, seededCount))

    // 3. Verify scroll-position retention when leaving Inbox and returning.
    model.browse(.inbox)
    settle(0.15)
    guard let table = currentListRenderer.tableViewForTesting, let scroll = table.enclosingScrollView else {
      preconditionFailure("List renderer is not mounted in a scroll view")
    }
    let targetY: CGFloat = 180
    scroll.contentView.scroll(to: NSPoint(x: 0, y: targetY))
    scroll.reflectScrolledClipView(scroll.contentView)
    settle(0.1)
    let savedY = scroll.contentView.bounds.origin.y
    precondition(savedY > 10, "Large fixture did not establish a scrollable Inbox (y=\(savedY))")
    model.browse(.today)
    settle(0.15)
    model.browse(.inbox)
    settle(0.15)
    let restoredY = scroll.contentView.bounds.origin.y
    precondition(abs(restoredY - savedY) < 40,
      "Scroll position lost on returning to Inbox: saved=\(savedY), restored=\(restoredY)")
    print(String(format: "PASS scroll retention saved=%.1f restored=%.1f", savedY, restoredY))

    // 4. Verify selection update latency (< 8 ms), including the queued
    //    workspace commit and renderer update, AND inspector identity reuse.
    model.browse(.all)
    model.accessory.select(.properties, in: model)
    settle(0.2)
    let visible = model.visible
    precondition(visible.count >= 20, "Need at least 20 visible tasks")
    // Keep the measured selection inside the mounted viewport; selecting an
    // offscreen row also scrolls and reconfigures rows, which belongs to a
    // separate scroll/reveal budget.
    let selectable = Array(visible.prefix(8))
    precondition(selectable.count == 8, "Need at least 8 on-screen selectable tasks")
    model.highlighted = selectable[0].id
    settle(0.15)
    let initialEditor = descendants(desktop).compactMap { $0 as? AccessorySidebarTaskEditor }.first!
    let initialInspectorID = ObjectIdentifier(initialEditor.inspector)

    var selectionTimesMs: [Double] = []
    for i in 0..<40 {
      let target = selectable[(i + 1) % selectable.count].id
      let t0 = CACurrentMediaTime()
      model.highlighted = target
      ArchitectureBench.finishModelWork(desktop: desktop, window: window)
      let elapsedMs = (CACurrentMediaTime() - t0) * 1000.0
      selectionTimesMs.append(elapsedMs)
    }
    selectionTimesMs.sort()
    let selectionMedian = ArchitectureBench.percentile(selectionTimesMs, 0.5)
    let selectionP95 = ArchitectureBench.percentile(selectionTimesMs, 0.95)
    let afterEditor = descendants(desktop).compactMap { $0 as? AccessorySidebarTaskEditor }.first!
    precondition(ObjectIdentifier(afterEditor.inspector) == initialInspectorID,
      "TaskPropertiesInspector was recreated when switching selected task")
    precondition(selectionMedian < 8.0 && selectionP95 < 8.0,
      "Selection update median \(selectionMedian)ms / p95 \(selectionP95)ms exceeded 8 ms budget")
    print(String(format: "PASS selection update median=%.2fms p95=%.2fms (budget <8ms), inspector reused in-place",
      selectionMedian, selectionP95))

    // 5. Verify the complete hover path: WindowPointerRouter resolves the
    //    pointer target, transitions the row region and redraws it.
    let hoverWindow = ArchitectureKeyWindow(
      contentRect: CGRect(x: -3000, y: 20, width: 480, height: 260),
      styleMask: [.borderless], backing: .buffered, defer: false)
    hoverWindow.isReleasedWhenClosed = false
    hoverWindow.alphaValue = 0.01
    let hoverRoot = NSView(frame: CGRect(x: 0, y: 0, width: 480, height: 260))
    let leftRegion = HoverRegion(frame: CGRect(x: 40, y: 60, width: 160, height: 120))
    let rightRegion = HoverRegion(frame: CGRect(x: 260, y: 60, width: 160, height: 120))
    var hoverRedraws = 0
    for region in [leftRegion, rightRegion] {
      region.changed = { _ in
        region.needsDisplay = true
        hoverRedraws &+= 1
      }
      hoverRoot.addSubview(region)
    }
    hoverWindow.contentView = hoverRoot
    hoverWindow.orderBack(nil)
    defer { hoverWindow.close() }
    hoverRoot.layoutSubtreeIfNeeded()
    let leftPoint = CGPoint(x: leftRegion.frame.midX, y: leftRegion.frame.midY)
    let rightPoint = CGPoint(x: rightRegion.frame.midX, y: rightRegion.frame.midY)
    func hoverEvent(_ point: CGPoint, _ index: Int) -> NSEvent {
      NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [],
        timestamp: CACurrentMediaTime(), windowNumber: hoverWindow.windowNumber,
        context: nil, eventNumber: index, clickCount: 0, pressure: 0)!
    }
    hoverWindow.sendEvent(hoverEvent(leftPoint, 0))
    hoverWindow.contentView?.displayIfNeeded()
    var hoverTimesMs: [Double] = []
    for i in 0..<80 {
      let point = i % 2 == 0 ? rightPoint : leftPoint
      let t0 = CACurrentMediaTime()
      hoverWindow.sendEvent(hoverEvent(point, i + 1))
      hoverWindow.contentView?.displayIfNeeded()
      CATransaction.flush()
      let elapsedMs = (CACurrentMediaTime() - t0) * 1000.0
      hoverTimesMs.append(elapsedMs)
    }
    hoverTimesMs.sort()
    let hoverMedian = ArchitectureBench.percentile(hoverTimesMs, 0.5)
    let hoverP95 = ArchitectureBench.percentile(hoverTimesMs, 0.95)
    precondition(hoverRedraws >= 80, "Hover routing did not redraw regions (redraws=\(hoverRedraws))")
    precondition(hoverMedian < 1.0 && hoverP95 < 1.0,
      "Hover routing median \(hoverMedian)ms / p95 \(hoverP95)ms exceeded 1 ms budget")
    print(String(format: "PASS hover routing+redraw median=%.4fms p95=%.4fms (budget <1ms), redraws=%d",
      hoverMedian, hoverP95, hoverRedraws))

    // 5b. Drag projection update budget: repeated insertion-target changes must
    //     not recompute the full model or stall the drag session.
    let drag = DragSessionCoordinator()
    let dragTargetA = visible[0]
    let dragTargetB = visible[1]
    drag.beginTaskDrag(ids: [visible[2].id], itemHeight: 34, itemWidth: 600, sourceKind: .listRow)
    var dragTimesMs: [Double] = []
    for i in 0..<100 {
      let target = i % 2 == 0 ? dragTargetA : dragTargetB
      let t0 = CACurrentMediaTime()
      let decision = TaskListDropResolver.resolve(
        draggedIDs: drag.activeTaskIDSet, targetRow: target, targetDepth: 0,
        rowHeight: 34, location: CGPoint(x: 80, y: i % 2 == 0 ? 12 : 22),
        allByID: [:], isManuallySorted: true, isGrouped: false, sectionID: nil,
        previousProposal: drag.proposal)
      drag.updateProposal(decision.proposal)
      dragTimesMs.append((CACurrentMediaTime() - t0) * 1000.0)
    }
    drag.cancelDrag()
    precondition(drag.activeTaskIDSet.isEmpty && drag.proposal == .none,
      "Drag projection fixture did not reset")
    dragTimesMs.sort()
    let dragMedian = ArchitectureBench.percentile(dragTimesMs, 0.5)
    let dragP95 = ArchitectureBench.percentile(dragTimesMs, 0.95)
    precondition(dragMedian < 1.0 && dragP95 < 1.0,
      "Drag projection median \(dragMedian)ms / p95 \(dragP95)ms exceeded 1 ms budget")
    print(String(format: "PASS drag projection median=%.4fms p95=%.4fms (budget <1ms)",
      dragMedian, dragP95))

    // 6. Verify tooltip display triggers ZERO sidebar reloads and actually becomes
    //    visible after the configured delay; then verify peer dismissal on navigation.
    outline.resetBenchCounters()
    let tipCoordinator = HaruWindowTooltips.coordinator(for: window)!
    tipCoordinator.request(id: "gate-tip", content: HaruTooltipContent(title: "Gate"), anchorRect: CGRect(x: 40, y: 40, width: 24, height: 24))
    until("tooltip visible") { tipCoordinator.phase.isVisible }
    precondition(tipCoordinator.phase.isVisible, "Tooltip did not become visible")
    precondition(outline.reloadCount == 0 && outline.reconfiguredRowCount == 0,
      "Tooltip display invalidated sidebar outline")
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

    // 6b. Sheet lifecycle: model-driven dismissal and user-driven ending both
    //     complete once and invoke the onDismiss callback exactly once.
    let sheetWindow = ArchitectureKeyWindow(
      contentRect: CGRect(x: -3000, y: 20, width: 420, height: 280),
      styleMask: [.titled], backing: .buffered, defer: false)
    sheetWindow.isReleasedWhenClosed = false
    sheetWindow.contentView = NSView(frame: CGRect(x: 0, y: 0, width: 420, height: 280))
    sheetWindow.orderBack(nil)
    defer { sheetWindow.close() }
    let sheetPresenter = WindowSheetPresenter(sheetWindow)
    func sheetController() -> NSViewController {
      let controller = NSViewController()
      controller.view = NSView(frame: CGRect(x: 0, y: 0, width: 220, height: 120))
      controller.preferredContentSize = CGSize(width: 220, height: 120)
      return controller
    }
    var modelDismissals = 0
    precondition(sheetPresenter.present(sheetController(), key: "model") { modelDismissals += 1 },
      "Model sheet failed to present")
    sheetPresenter.dismissAll(reason: .model)
    until("model-driven sheet dismissal") { modelDismissals == 1 && !sheetPresenter.isPresenting }
    precondition(sheetPresenter.presented == nil && sheetPresenter.presentedKey == nil,
      "Model sheet state was not cleared after dismissal")
    var userDismissals = 0
    precondition(sheetPresenter.present(sheetController(), key: "user") { userDismissals += 1 },
      "User sheet failed to present")
    guard let userSheet = sheetPresenter.presented else {
      preconditionFailure("Sheet presenter lost its presented sheet")
    }
    sheetWindow.endSheet(userSheet)
    until("user-driven sheet dismissal") { userDismissals == 1 && !sheetPresenter.isPresenting }
    precondition(userDismissals == 1, "User sheet dismissal callback fired \(userDismissals) times")
    print("PASS sheet dismissal lifecycle (model + user callbacks exactly once)")

    // 7. Verify one persistent PaneNavigationBar per pane across collection,
    //    detail and utility pages. Geometry, clipping, hit-testing and route
    //    ownership are checked on the real mounted surface.
    let primaryPane = descendants(desktop).compactMap { $0 as? TaskPane }.first { $0.w === model }!
    let header = descendants(primaryPane).compactMap { $0 as? PaneNavigationBar }.first!
    precondition(primaryPane.navigationBar === header, "Pane does not own its navigation bar")

    func assertPersistentHeader(_ label: String) {
      let visibleBars = descendants(desktop).compactMap { $0 as? PaneNavigationBar }
        .filter { ArchitectureBench.isVisible($0, in: window) }
      precondition(visibleBars.count == 1 && visibleBars[0] === header,
        "[\(label)] Expected the same persistent navigation bar, got \(visibleBars.count) visible")
      precondition(primaryPane.navigationBar === header, "[\(label)] Navigation bar was replaced")
      let paneRect = primaryPane.convert(primaryPane.bounds, to: desktop)
      let barRect = header.convert(header.bounds, to: desktop)
      precondition(abs(barRect.minX - paneRect.minX) < 1 && abs(barRect.minY - paneRect.minY) < 1,
        "[\(label)] Navigation bar detached from its pane: \(barRect) vs \(paneRect)")
      precondition(abs(barRect.width - paneRect.width) < 1
        && header.bounds.height == TaskHeaderMetrics.navigation,
        "[\(label)] Navigation bar has invalid geometry: \(barRect)")
      precondition(primaryPane.pageHost.frame.minY >= header.frame.maxY - 1,
        "[\(label)] Page content intersects navigation bar: page=\(primaryPane.pageHost.frame) bar=\(header.frame)")
      let leadingRects = descendants(header).filter {
        !$0.isHiddenOrHasHiddenAncestor && ($0 is HeaderPillButton || $0 is TaskBreadcrumbTitleControl)
      }.map { header.convert($0.bounds, from: $0) }
      precondition(leadingRects.allSatisfy { $0.minX >= header.leadingInset - 1.5 },
        "[\(label)] Header content overlaps window controls: inset=\(header.leadingInset) rects=\(leadingRects)")
      let probe = header.convert(
        CGPoint(x: max(20, header.bounds.width - 4), y: header.bounds.midY), to: nil)
      guard let hit = desktop.hitTest(probe) else {
        preconditionFailure("[\(label)] Navigation bar hit test returned nil")
      }
      precondition(hit === header || hit.isDescendant(of: header),
        "[\(label)] Navigation bar is not hit-testable: \(type(of: hit))")
      precondition(primaryPane.currentRoute == model.resolvedPageRoute,
        "[\(label)] Pane route \(String(describing: primaryPane.currentRoute)) != resolved \(model.resolvedPageRoute)")
      precondition(primaryPane.pageHost.activeRoute == model.resolvedPageRoute,
        "[\(label)] Page host route disagrees with resolved route")
    }

    let sidebarTour: [(String, () -> Void)] = [
      ("Inbox", { model.browse(.inbox) }),
      ("Today", { model.browse(.today) }),
      ("Upcoming", { model.browse(.upcoming) }),
      ("All", { model.browse(.all) }),
      ("Projects", { model.openPortfolio() }),
      ("Habits", { model.browse(.habits) }),
      ("History", { model.browse(.done) }),
      ("Trash", { model.browse(.trash) }),
      ("InboxReturn", { model.browse(.inbox) }),
    ]
    outline.resetBenchCounters()
    for (name, navigate) in sidebarTour {
      navigate()
      settle(0.06)
      assertPersistentHeader(name)
    }
    let afterTourRenderer = descendants(desktop).compactMap { $0 as? TaskListTable }.first!
    precondition(ObjectIdentifier(afterTourRenderer) == listRendererID,
      "TaskListTable was recreated after touring non-native sidebar destinations")
    precondition(outline.reloadCount == 0,
      "Sidebar tour triggered \(outline.reloadCount) full sidebar reloads (expected 0)")
    print("PASS full sidebar destination tour (persistent header, renderer retained, reloads=0)")

    // 7b. Sidebar collapse/expand keeps the navigation bar mounted and computes
    //     the leading inset against the native window controls.
    let sidebarVisibleKey = "TaskSidebarVisible"
    let savedSidebar = UserDefaults.standard.object(forKey: sidebarVisibleKey) as? Bool ?? true
    defer { UserDefaults.standard.set(savedSidebar, forKey: sidebarVisibleKey) }
    for show in [false, true] {
      UserDefaults.standard.set(show, forKey: sidebarVisibleKey)
      model.browse(.inbox)
      settle(0.12)
      assertPersistentHeader("SidebarVisible(\(show))")
      if !show {
        let barRect = header.convert(header.bounds, to: desktop)
        precondition(barRect.minX < 1, "Hidden sidebar still shifts pane: \(barRect)")
        precondition(header.leadingInset >= WindowChrome.trafficLightClearance,
          "Navigation content overlaps traffic lights: inset=\(header.leadingInset)")
      } else {
        precondition(header.leadingInset <= 24,
          "Visible sidebar left unexpected leading inset \(header.leadingInset)")
      }
    }

    // 8. Task detail is a page within the pane: entering and exiting preserves
    //    navigation-bar identity, renderer identity, scroll position and route,
    //    and renders breadcrumbs immediately without ellipsis flicker.
    model.browse(.inbox)
    settle(0.1)
    assertPersistentHeader("CollectionBeforeDetail")
    let collectionRouteBefore = model.resolvedPageRoute
    let targetTask = model.visible[0]
    var savedDetailScrollY: CGFloat = 0
    if let table = afterTourRenderer.tableViewForTesting, let scroll = table.enclosingScrollView {
      scroll.contentView.scroll(to: NSPoint(x: 0, y: 180))
      scroll.reflectScrolledClipView(scroll.contentView)
      settle(0.06)
      savedDetailScrollY = scroll.contentView.bounds.origin.y
    }

    let detailEnterT0 = CACurrentMediaTime()
    model.navigate(.openTask(targetTask.id))
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    desktop.layoutSubtreeIfNeeded()
    let detailEnterMs = (CACurrentMediaTime() - detailEnterT0) * 1000.0
    assertPersistentHeader("TaskDetailEnter")
    guard case .taskDetail(let detailRoute) = model.resolvedPageRoute,
      detailRoute.taskID == targetTask.id
    else { preconditionFailure("Opened task did not resolve to task detail") }
    let detailTitle = descendants(header).compactMap { $0 as? TaskBreadcrumbTitleControl }.first!
    precondition(detailTitle.titleText == targetTask.name && detailTitle.frame.width > 20,
      "TaskDetail breadcrumb title not laid out immediately: text=\(detailTitle.titleText) width=\(detailTitle.frame.width)")
    let inboxCrumb = descendants(header).compactMap { $0 as? HeaderPillButton }
      .first(where: { $0.title == "Inbox" && !$0.isHidden })
    precondition(inboxCrumb != nil && inboxCrumb!.isHidden == false && inboxCrumb!.frame.width > 20,
      "TaskDetail ancestor breadcrumb missing or hidden on entry")
    let ellipsisCrumb = descendants(header).compactMap { $0 as? HeaderPillButton }
      .first(where: { $0.leadingSymbol == "ellipsis" })
    precondition(ellipsisCrumb == nil || ellipsisCrumb!.isHidden,
      "TaskDetail breadcrumb flashed ellipsis at full window width")
    let closeTask = header.subviews.compactMap { $0 as? DesktopButton }
      .first { $0.accessibilityLabel() == "Close task" }
    precondition(closeTask != nil && ArchitectureBench.isVisible(closeTask!, in: window),
      "TaskDetail close-task control missing from persistent bar")
    let closePoint = closeTask!.convert(
      CGPoint(x: closeTask!.bounds.midX, y: closeTask!.bounds.midY), to: nil)
    let closeHit = desktop.hitTest(closePoint)
    precondition(closeHit === closeTask || closeHit?.isDescendant(of: closeTask!) == true,
      "TaskDetail close-task control is not hit-testable")

    let detailExitT0 = CACurrentMediaTime()
    model.navigate(.returnToCollection)
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    desktop.layoutSubtreeIfNeeded()
    let detailExitMs = (CACurrentMediaTime() - detailExitT0) * 1000.0
    assertPersistentHeader("TaskDetailExit")
    precondition(model.resolvedPageRoute == collectionRouteBefore,
      "Returning from detail lost the collection route")
    let afterDetailRenderer = descendants(desktop).compactMap { $0 as? TaskListTable }.first!
    precondition(ObjectIdentifier(afterDetailRenderer) == listRendererID,
      "TaskListTable was destroyed/recreated across Task Detail enter/exit")
    precondition(!afterDetailRenderer.isHiddenOrHasHiddenAncestor,
      "TaskListTable remained hidden after exiting Task Detail")
    if savedDetailScrollY > 10,
      let table = afterDetailRenderer.tableViewForTesting, let scroll = table.enclosingScrollView
    {
      let restoredY = scroll.contentView.bounds.origin.y
      precondition(abs(restoredY - savedDetailScrollY) < 40,
        "Scroll position lost across Task Detail: saved=\(savedDetailScrollY) restored=\(restoredY)")
    }
    let displayButton = header.subviews.compactMap { $0 as? BoardButton }
      .first { $0.accessibilityLabel() == "Display" }
    precondition(displayButton != nil && ArchitectureBench.isVisible(displayButton!, in: window),
      "Collection actions missing from persistent bar after returning from detail")
    precondition(closeTask == nil || !ArchitectureBench.isVisible(closeTask!, in: window),
      "TaskDetail actions leaked into the collection bar")
    print(String(format: "PASS task detail enter=%.2fms exit=%.2fms (persistent bar, renderer & scroll retained, breadcrumbs immediate)",
      detailEnterMs, detailExitMs))

    // 8b. Exact reproduction: nested project -> Tasks tab -> task detail -> back.
    if let parent = model.createList(named: "Chrome Parent"),
      let child = model.createList(named: "Chrome Child", parentID: parent.id)
    {
      let row = Todo(title: "Chrome Nested Task", revision: 1, collectionID: child.id)
      try! TaskAccess.create([row])
      model.reload()
      model.browse(group: child.id)
      settle(0.08)
      assertPersistentHeader("NestedProjectTasksTab")
      guard case .collection(let tasksTab) = model.resolvedPageRoute,
        tasksTab.destination == .list(child.id)
      else { preconditionFailure("Nested project Tasks tab route mismatch") }
      let savedFilter = SearchFilter(text: "Chrome Nested")
      model.applySavedFilter(savedFilter)
      settle(0.05)
      let filteredRoute = model.resolvedPageRoute
      model.navigate(.openTask(row.id))
      settle(0.08)
      assertPersistentHeader("NestedProjectTaskDetail")
      guard case .taskDetail(let nestedDetail) = model.resolvedPageRoute,
        nestedDetail.taskID == row.id
      else { preconditionFailure("Nested project task did not open detail") }
      let crumbTitles = descendants(header).compactMap { $0 as? HeaderPillButton }
        .filter { !$0.isHidden }.map(\.title)
      precondition(crumbTitles.contains("Chrome Parent") || crumbTitles.contains("Chrome Child"),
        "Nested project breadcrumbs missing while in detail: \(crumbTitles)")
      model.navigate(.returnToCollection)
      settle(0.08)
      assertPersistentHeader("NestedProjectBack")
      precondition(model.resolvedPageRoute == filteredRoute,
        "Back from nested task detail did not restore the Tasks tab route")
      precondition(model.group == child.id && model.filter == savedFilter,
        "Back from nested task detail lost working filter/group state")
      precondition(primaryPane.pageHost.hasActiveCollectionRenderer,
        "Collection page did not reactivate after nested detail")
    }

    // 8c. A stale selection id resolves to the owning collection page, never a
    //     blank pane or a dangling detail route.
    model.browse(.inbox)
    settle(0.06)
    let collectionBeforeStale = model.resolvedPageRoute
    model.selected = UUID()
    settle(0.06)
    assertPersistentHeader("StaleSelection")
    precondition(!model.resolvedPageRoute.isDetail
      && model.resolvedPageRoute == collectionBeforeStale,
      "Stale selection produced an invalid route: \(model.resolvedPageRoute)")
    precondition(primaryPane.pageHost.hasActiveCollectionRenderer,
      "Stale selection left no page mounted")
    model.selected = nil
    settle(0.06)

    // 8d. Rapid alternating page transitions keep one navigation bar and one
    //     visible content page.
    let rapidTour: [() -> Void] = [
      { model.browse(.inbox) },
      {
        if let id = model.visible.first?.id { model.navigate(.openTask(id)) }
      },
      { model.navigate(.returnToCollection) },
      { model.openPortfolio() },
      { model.browse(.habits) },
      { model.navigate(.openCollection(.scope(.all))) },
    ]
    for step in 0..<12 { rapidTour[step % rapidTour.count]() }
    settle(0.12)
    assertPersistentHeader("RapidTransitions")
    let visibleRenderers = descendants(desktop).filter {
      ($0 is TaskListTable || $0 is BoardRoot || $0 is PriorityMatrix)
        && ArchitectureBench.isVisible($0, in: window)
    }
    precondition(visibleRenderers.count <= 1,
      "Rapid transitions left multiple renderers visible: \(visibleRenderers.count)")
    model.browse(.inbox)
    settle(0.08)
    assertPersistentHeader("AfterRapidTransitions")

    ArchitectureBench.runSectionDisclosureGate(model: model, desktop: desktop, window: window,
      listRendererID: listRendererID)
    print("PASS ArchitectureBench")
  }
}
