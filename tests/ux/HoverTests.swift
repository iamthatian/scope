import AppKit
import SwiftUI

// swiftc -O apple/Packages/HaruInteraction/{Ownership/InteractionContext,Pointer/HaruHover}.swift tests/ux/HoverTests.swift -o build/HoverTests
@main @MainActor struct HoverTests {
  final class Window: HaruPointerWindow {
    override var isKeyWindow: Bool { true }
  }

  final class Table: NSTableView, HoverTarget, NSTableViewDelegate, NSTableViewDataSource {
    let count: Int
    let variable: Bool
    var clicked: Int?
    override func mouseDown(with event: NSEvent) { clicked = row(at: convert(event.locationInWindow, from: nil)) }
    override func rightMouseDown(with event: NSEvent) { mouseDown(with: event) }
    var calls = 0
    var mutations = 0
    var state = HoverState<Int>()

    init(count: Int, variable: Bool) {
      self.count = count
      self.variable = variable
      super.init(frame: .zero)
      headerView = nil
      addTableColumn(NSTableColumn(identifier: .init("row")))
      rowHeight = 28
      intercellSpacing = .zero
      delegate = self
      dataSource = self
    }

    required init?(coder: NSCoder) { fatalError() }
    func numberOfRows(in tableView: NSTableView) -> Int { count }
    func tableView(_ tableView: NSTableView, objectValueFor tableColumn: NSTableColumn?, row: Int) -> Any? { row }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
      variable ? CGFloat(26 + row % 19) : 28
    }
    func movePointer(to point: CGPoint) {
      calls += 1
      let index = row(at: convert(point, from: nil))
      if state.move(to: index < 0 ? nil : index) { mutations += 1 }
    }
    func clearHover() { state.move(to: nil) }
  }

  static func main() {
    var state = HoverState<String>()
    precondition(state.move(to: "a") && !state.move(to: "a"))
    state.invalidate("b")
    precondition(state.hoveredID == "a")
    state.invalidate("a")
    precondition(state.hoveredID == nil)
    _ = NSApplication.shared
    let window = Window(contentRect: .init(x: 0, y: 0, width: 600, height: 600),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = window.contentView!
    window.orderBack(nil)
    func move(_ x: CGFloat, _ y: CGFloat, type: NSEvent.EventType = .mouseMoved, direct: Bool = false) {
      let event = NSEvent.mouseEvent(with: type, location: .init(x: x, y: y), modifierFlags: [],
        timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
      if direct { window.sendEvent(event) } else { NSApp.sendEvent(event) }
    }

    let scroll = NSScrollView(frame: host.bounds)
    host.addSubview(scroll)
    for variable in [false, true] {
      for count in [100, 1000, 10000, 100000] {
        let table = Table(count: count, variable: variable)
        scroll.documentView = table
        table.reloadData()
        scroll.layoutSubtreeIfNeeded()
        WindowPointerRouter.attach(table, to: window)
        move(40, 400)
        precondition(table.calls == 1 && table.state.hoveredID != nil, "missing movement")
        move(41, 400)
        precondition(table.mutations == 1)
        let retained = table.state.hoveredID
        for y in 1...400 {
          scroll.contentView.scroll(to: .init(x: 0, y: CGFloat(y)))
          move(41, 400)
        }
        precondition(table.calls == 2 && table.state.hoveredID == nil)
        let physical = table.row(at: table.convert(CGPoint(x: 41, y: 400), from: nil))
        precondition(physical != retained)
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
          table.clicked = nil
          move(41, 400, type: type)
          precondition(table.clicked == physical && table.state.hoveredID == nil)
        }
        move(42, 400)
        precondition(table.mutations == 2 && table.state.hoveredID != retained)
        // Bypass the NSApp monitor, then repeat through normal dispatch.
        let directRow = table.row(at: table.convert(CGPoint(x: 42, y: 300), from: nil))
        move(42, 300, direct: true)
        precondition(table.state.hoveredID == directRow && directRow != physical)
        move(42, 300)
        precondition(table.calls == 4)
        // Entry can change hover independently of the last monitored move.
        let router = host.trackingAreas.compactMap { $0.owner as? WindowPointerRouter }.first!
        let entry = NSEvent.enterExitEvent(with: .mouseEntered, location: CGPoint(x: 42, y: 400),
          modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
          eventNumber: 2, trackingNumber: 0, userData: nil)!
        router.mouseEntered(with: entry)
        precondition(table.state.hoveredID == physical)
        move(42, 300)
        precondition(table.state.hoveredID == directRow)
        var samples: [Double] = []
        for i in 0..<1500 {
          let start = CACurrentMediaTime()
          move(42, CGFloat(5 + (i * 29) % 580))
          samples.append((CACurrentMediaTime() - start) * 1000)
        }
        print(count, variable ? "variable" : "fixed", "p50 p95 p99", [750,1425,1485].map { samples.sorted()[$0] })
        move(42, 399, type: .leftMouseDragged)
        precondition(table.state.hoveredID == nil)
        WindowPointerRouter.detach(table, from: window)
      }
    }
    // A single motion must suffice even if SwiftUI mounts the tooltip
    // marker only after it observes the hovered table row.
    let deferred = Table(count: 100, variable: false)
    scroll.contentView.postsBoundsChangedNotifications = true
    scroll.documentView = deferred
    deferred.reloadData()
    scroll.layoutSubtreeIfNeeded()
    WindowPointerRouter.attach(deferred, to: window)
    move(25, 400)
    let late = HoverRegion(frame: deferred.visibleRect)
    late.tooltip = true
    late.replayEntry = true
    var lateEntered = false
    late.changed = { lateEntered = $0 }
    late.cancel = { lateEntered = false }
    deferred.addSubview(late)
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    precondition(lateEntered, "Late tooltip missed the stationary pointer")
    late.removeFromSuperview()
    precondition(!lateEntered)
    move(26, 400)
    deferred.addSubview(late)
    move(26, 400, type: .rightMouseDown)
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    precondition(!lateEntered, "A pending tooltip reopened after a click")
    late.removeFromSuperview()
    move(27, 400)
    deferred.addSubview(late)
    scroll.contentView.scroll(to: CGPoint(x: 0, y: 20))
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    precondition(!lateEntered, "A pending tooltip reopened after scrolling")
    late.removeFromSuperview()
    WindowPointerRouter.detach(deferred, from: window)
    let document = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 1500))
    scroll.documentView = document
    scroll.contentView.postsBoundsChangedNotifications = true
    let trigger = HoverRegion(frame: document.bounds)
    trigger.tooltip = true
    var scheduled = false
    trigger.changed = { scheduled = $0 }
    trigger.cancel = { scheduled = false }
    document.addSubview(trigger)
    move(25, 150)
    precondition(scheduled)
    scroll.contentView.scroll(to: CGPoint(x: 0, y: 100))
    move(25, 150)
    precondition(!scheduled)
    move(26, 150)
    precondition(scheduled)
    // The first move can mount a more specific tooltip after event dispatch.
    let nested = HoverRegion(frame: NSRect(x: 0, y: 220, width: 100, height: 80))
    nested.tooltip = true
    nested.replayEntry = true
    var entered = false
    nested.changed = { entered = $0 }
    nested.cancel = { entered = false }
    document.addSubview(nested)
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    precondition(entered && !scheduled)
    scroll.contentView.scroll(to: CGPoint(x: 0, y: 110))
    precondition(!entered)
    nested.removeFromSuperview()
    document.addSubview(nested)
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    precondition(!entered)
    move(29, 150)
    precondition(entered)
    scroll.removeFromSuperview()
    let scope = HoverScope()
    var updates: [Int] = []
    for index in 0..<40 {
      let region = HoverRegion(frame: .init(x: 0, y: index * 15, width: 600, height: 15))
      region.scope = scope
      region.itemID = index
      region.changed = { updates.append($0 ? index : -index) }
      host.addSubview(region)
    }
    move(10, 20)
    move(11, 21)
    move(10, 35)
    precondition(updates == [1, -1, 2])
    let removed = host.subviews[2]
    removed.removeFromSuperview()
    precondition(scope.state.hoveredID == nil)
    let replacement = HoverRegion(frame: removed.frame)
    replacement.scope = scope
    replacement.itemID = 2
    replacement.changed = { updates.append($0 ? 2 : -2) }
    host.addSubview(replacement)
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    precondition(updates == [1, -1, 2, -2, 2])
    updates.removeAll()
    let tip = HoverRegion(frame: host.bounds)
    tip.tooltip = true
    var pending = false
    tip.changed = { pending = $0 }
    tip.cancel = { pending = false }
    host.addSubview(tip)
    move(11, 35)
    precondition(pending)
    move(11, 35, type: .rightMouseDown)
    precondition(!pending && updates.isEmpty)
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    precondition(updates == [-2] && scope.state.hoveredID == nil)
    var selection = 0
    replacement.navigation = true
    replacement.changed = { if $0 { selection = 2 } }
    move(10, 35)
    precondition(selection == 2)
    selection = 8
    move(10, 35)
    precondition(selection == 8)
    move(11, 35)
    precondition(selection == 2)
    for child in host.subviews { child.removeFromSuperview() }

    var actual = -1
    let content = ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(0..<1000, id: \.self) { i in
          Text("Item \(i)").frame(maxWidth: .infinity).frame(height: 30)
            .haruHover(id: i) { if $0 { actual = i } }
        }
      }
    }.frame(width: 600, height: 600)
    let view = NSHostingView(rootView: content)
    view.frame = host.bounds
    host.addSubview(view)
    window.orderBack(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    move(30, 585)
    precondition(actual == 0, "SwiftUI first row \(actual)")
    move(40, 555)
    precondition(actual == 1, "SwiftUI second row \(actual)")

    // HoverBarrier blocks targets layered behind it, while preserving
    // targets inside the barrier and overlays layered in front of it.
    final class BarrierView: NSView, HoverBarrier {
      var blocksHover = true
      override func viewWillMove(toWindow next: NSWindow?) {
        if let window, window !== next { WindowPointerRouter.detachBarrier(self, from: window) }
        super.viewWillMove(toWindow: next)
      }
      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let window { WindowPointerRouter.attachBarrier(self, to: window) }
      }
    }
    struct BarrierBox: NSViewRepresentable {
      let active: Bool
      func makeNSView(context: Context) -> BarrierView {
        let v = BarrierView()
        v.blocksHover = active
        return v
      }
      func updateNSView(_ view: BarrierView, context: Context) {
        view.blocksHover = active
        if let window = view.window {
          WindowPointerRouter.attachBarrier(view, to: window)
          WindowPointerRouter.refresh(in: window)
        }
      }
      static func dismantleNSView(_ view: BarrierView, coordinator: ()) {
        if let window = view.window { WindowPointerRouter.detachBarrier(view, from: window) }
      }
    }
    for child in host.subviews { child.removeFromSuperview() }
    let behindTable = Table(count: 20, variable: false)
    let behindScroll = NSScrollView(frame: host.bounds)
    behindScroll.documentView = behindTable
    behindTable.reloadData()
    behindScroll.layoutSubtreeIfNeeded()
    host.addSubview(behindScroll)
    WindowPointerRouter.attach(behindTable, to: window)

    let barrier = BarrierView(frame: NSRect(x: 350, y: 0, width: 250, height: 600))
    host.addSubview(barrier)
    WindowPointerRouter.attachBarrier(barrier, to: window)

    var insideHovered = false
    let insideTarget = HoverRegion(frame: NSRect(x: 20, y: 400, width: 100, height: 40))
    insideTarget.changed = { insideHovered = $0 }
    barrier.addSubview(insideTarget)

    var aboveHovered = false
    let aboveTarget = HoverRegion(frame: NSRect(x: 400, y: 500, width: 100, height: 40))
    aboveTarget.changed = { aboveHovered = $0 }
    host.addSubview(aboveTarget)

    // Left of barrier: table hovers normally.
    move(100, 420)
    precondition(behindTable.state.hoveredID != nil, "Table should hover outside barrier")
    // Over empty area of barrier: table hover is cleared.
    move(500, 420)
    precondition(behindTable.state.hoveredID == nil, "Barrier must block table behind it")
    precondition(!insideHovered && !aboveHovered)
    // Over target inside barrier: descendant target hovers, table stays cleared.
    move(400, 420)
    precondition(insideHovered && behindTable.state.hoveredID == nil, "Descendant of barrier must still hover")
    // Over target in front of barrier: higher overlay hovers, table stays cleared.
    move(450, 520)
    precondition(aboveHovered && !insideHovered && behindTable.state.hoveredID == nil, "Overlay above barrier must still hover")
    // Disabling barrier lets table hover through again.
    move(500, 420)
    precondition(behindTable.state.hoveredID == nil)
    barrier.blocksHover = false
    WindowPointerRouter.refresh(in: window)
    precondition(behindTable.state.hoveredID != nil, "Inactive barrier must not block table")
    // Re-enabling barrier immediately clears table hover on refresh.
    barrier.blocksHover = true
    WindowPointerRouter.refresh(in: window)
    precondition(behindTable.state.hoveredID == nil, "Re-enabled barrier must clear table hover")

    WindowPointerRouter.detachBarrier(barrier, from: window)
    WindowPointerRouter.detach(behindTable, from: window)

    // SwiftUI overlay barrier blocks underlying SwiftUI hover targets.
    for child in host.subviews { child.removeFromSuperview() }
    var swiftRow = -1
    let overlaid = ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(0..<20, id: \.self) { i in
          Text("Row \(i)").frame(maxWidth: .infinity).frame(height: 30)
            .haruHover(id: i) { swiftRow = $0 ? i : (swiftRow == i ? -1 : swiftRow) }
        }
      }
    }
    .frame(width: 600, height: 600)
    .overlay(alignment: .trailing) {
      BarrierBox(active: true).frame(width: 240, height: 600)
    }
    let overlayHost = NSHostingView(rootView: overlaid)
    overlayHost.frame = host.bounds
    host.addSubview(overlayHost)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    move(100, 585)
    precondition(swiftRow == 0, "SwiftUI row outside overlay should hover, got \(swiftRow)")
    move(480, 585)
    precondition(swiftRow == -1, "SwiftUI overlay barrier must block row behind it, got \(swiftRow)")
    // Generate interruptions, out-of-order teardown and repeated teardown
    // against the production window adapter with a deterministic seed.
    var seed: UInt64 = 42
    let policy = window.interaction
    var open: [(NSView, PresentationToken)] = []
    var cancelled = 0
    for _ in 0..<500 {
      seed = seed &* 6364136223846793005 &+ 1
      switch (seed >> 32) % 6 {
      case 0, 1:
        let root = NSView(frame: host.bounds)
        let token = policy.begin(root)
        precondition(!policy.permits(.activate, host))
        host.addSubview(root)
        policy.didPresent(token)
        open.append((root, token))
      case 2, 3:
        if !open.isEmpty {
          let (root, token) = open.remove(at: Int(seed % UInt64(open.count)))
          policy.beginDismissal(token)
          precondition(!policy.permits(.activate, root))
          root.removeFromSuperview()
          policy.didDismiss(token)
          policy.didDismiss(token)
        }
      case 4:
        policy.drag(true)
        precondition(!policy.permits(.hover, open.last?.0 ?? host))
        precondition(policy.permits(.receiveDrop, open.last?.0 ?? host))
        policy.drag(false)
      default:
        let before = cancelled
        policy.capture(open.last?.0 ?? host) { cancelled += 1 }
        policy.interrupt()
        policy.interrupt()
        precondition(cancelled == before + 1)
      }
      precondition(policy.modalRoot === open.last?.0)
      precondition(policy.permits(.activate, host) == open.isEmpty)
      precondition(policy.permits(.activate, open.last?.0 ?? host))
    }
    for (root, token) in open.reversed() {
      policy.beginDismissal(token)
      root.removeFromSuperview()
      policy.didDismiss(token)
    }
    precondition(!policy.blocked)
    window.close()
    print("Hover tests passed")
  }
}
