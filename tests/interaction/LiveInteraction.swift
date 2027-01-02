import AppKit
@testable import HaruBench

@main @MainActor struct LiveInteraction {
  static var failures = 0
  static weak var closedWindow: TaskWindow?
  static weak var closedPanel: ViewerPanel?
  static weak var closedViewer: NSView?
  static var keeper: NSWindow?
  static func check(_ ok: Bool, _ name: String) {
    if !ok { failures += 1 }
    print(ok ? "PASS" : "FAIL", name)
    fflush(stdout)
  }
  static func pause(_ ms: Int = 300) async {
    try? await Task.sleep(for: .milliseconds(ms))
  }
  static func main() {
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-workflows.") == true)
    UserDefaults.standard.removePersistentDomain(forName: "dev.ianpark.HaruInteractionChecks")
    Task { @MainActor in
      for _ in 0..<100 {
        if let win = NSApp.keyWindow as? TaskWindow, let desktop = win.contentView as? TaskWindowContent,
          desktop.workspace.ready {
          await run(win, desktop)
          guard closedWindow != nil else { exit(1) }
          DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            check(closedWindow == nil, "task window deallocated")
            check(closedPanel == nil && closedViewer == nil, "viewer and crop panel deallocated")
            exit(failures == 0 ? 0 : 1)
          }
          return
        }
        await pause(100)
      }
      check(false, "Tasks window readiness \(NSApp.windows)")
      exit(1)
    }
    HaruBench.Application.main()
  }

  static func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap { views($0) } }
  static func key(_ win: NSWindow, _ code: UInt16 = 53, _ chars: String = "\u{1b}",
    _ flags: NSEvent.ModifierFlags = [], repeatKey: Bool = false) {
    for type in [NSEvent.EventType.keyDown, .keyUp] {
      NSApp.sendEvent(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
        context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: repeatKey, keyCode: code)!)
    }
  }

  final class Tag: NSView, NSViewToolTipOwner {
    var calls = [String]()
    var label = "original"
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
      userData: UnsafeMutableRawPointer?) -> String {
      calls.append(label)
      return label
    }
  }

  static func nativeTags(_ win: TaskWindow, _ desktop: TaskWindowContent) async {
    let p = win.mouseLocationOutsideOfEventStream
    let center = desktop.convert(p, from: nil)
    let tag = Tag(frame: CGRect(x: center.x - 60, y: center.y - 20, width: 120, height: 40))
    desktop.addSubview(tag)
    defer { tag.removeAllToolTips(); tag.removeFromSuperview() }
    func enter() {
      win.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      for dx in [100.0, 3.0, 0.0] {
        NSApp.sendEvent(NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: p.x + dx, y: p.y),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: win.windowNumber,
          context: nil, eventNumber: 0, clickCount: 0, pressure: 0)!)
      }
    }
    func report(_ stage: String) {
      print("AppKit", stage, "callbacks", tag.calls, "key", win.isKeyWindow, "under pointer",
        tag.visibleRect.contains(tag.convert(win.mouseLocationOutsideOfEventStream, from: nil)),
        "visible windows", NSApp.windows.filter { $0.isVisible }.map { String(describing: type(of: $0)) })
    }
    let first = tag.addToolTip(tag.bounds, owner: tag, userData: nil)
    enter()
    await pause(2200)
    report("baseline")
    tag.removeToolTip(first)
    tag.label = "replacement"
    let next = tag.addToolTip(tag.bounds, owner: tag, userData: nil)
    enter()
    await pause(180)
    report("reuse")
    desktop.workspace.activePane.paletteMode = .command
    await pause(1700)
    report("modal")
    tag.removeToolTip(next)
    await pause(250)
    report("removed")
    desktop.workspace.activePane.paletteMode = nil
    await pause()
    tag.toolTip = "Plain help"
    enter()
    await pause(2000)
    report("view")
    tag.toolTip = nil
    await pause()
  }

  static func run(_ win: TaskWindow, _ desktop: TaskWindowContent) async {
    let w = desktop.workspace, policy = win.interaction
    check(NSApp.isActive && win.isKeyWindow, "active Tasks window")
    win.setFrame(NSScreen.main!.visibleFrame, display: true)
    w.browse(.inbox)
    check((1...6).allSatisfy { w.createInlineTask("Interaction \($0)") }, "seed inbox")
    await pause(600)
    w.selected = nil
    check(w.secondPane != nil || w.openBeside(.collection(.inbox)), "split inbox")
    await pause(600)
    let cells = views(desktop).compactMap { $0 as? AppKitTaskCell }.filter { !$0.visibleRect.isEmpty }
    func activate() async {
      for _ in 0..<6 where !win.isKeyWindow {
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        await pause(120)
      }
      check(win.isKeyWindow, "key window")
    }
    await activate()
    for _ in 0..<30 where HaruWindowTooltips.coordinator(for: win) == nil { await pause(25) }
    guard let help = HaruWindowTooltips.coordinator(for: win), let cell = cells.first else {
      check(false, "mounted list and tooltip host")
      return
    }
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { cell.convert(CGPoint(x: x, y: y), to: nil) }
    func mouse(_ type: NSEvent.EventType, _ pt: CGPoint) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: win.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!
    }
    func hover() -> Bool { cell.layoutSnapshot().parts.contains { $0.kind == "select" && $0.enabled } }
    let pt = point(55, 17)
    NSApp.sendEvent(mouse(.mouseMoved, pt))
    check(hover(), "row hover")
    for p in [point(2, 17), point(TaskRowMetrics.rowHighlightInset + 1, 1), point(55, cell.bounds.height + 0.5)] {
      NSApp.sendEvent(mouse(.mouseMoved, p))
      check(!cell.acceptsPointer(p) && !hover(), "row exclusion \(p)")
    }
    check(cell.editsTitle([]) && !cell.editsTitle(.command) && !cell.editsTitle(.shift), "title modifiers")
    cell.updateSelection(true, false, above: false, below: false)
    check(!cell.editsTitle([]), "selection mode cursor")
    cell.updateSelection(false, false, above: false, below: false)
    let anchor = CGRect(x: 50, y: 50, width: 30, height: 30)
    func request(_ id: String) {
      help.request(id: id, content: HaruTooltipContent(title: "Test shortcut"), anchorRect: anchor)
    }
    for part in cell.layoutSnapshot().parts where ["complete", "title"].contains(part.kind) {
      NSApp.sendEvent(mouse(.mouseMoved, point(part.frame.midX, part.frame.midY)))
      check(help.phase == .idle, "no redundant help on \(part.kind)")
    }
    NSApp.sendEvent(mouse(.mouseMoved, pt))
    if let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -15, wheel2: 0, wheel3: 0),
       let wheel = NSEvent(cgEvent: cg) {
      win.sendEvent(wheel)
      check(!hover(), "scroll clears hover")
    }
    await pause()
    await activate()
    request("exit")
    help.pointerExited(id: "exit")
    check(help.phase == .idle, "pending exit")
    // Only a continuous key-window interval can measure the deadline.
    for _ in 0..<4 {
      await activate()
      let revision = policy.revision
      for _ in 0..<13 {
        request("unchanged")
        await pause(50)
      }
      if revision == policy.revision { break }
    }
    check(help.phase.isVisible, "unchanged requests retain deadline")
    help.pointerExited(id: "unchanged")
    check(help.phase.isVisible, "exit grace")
    await pause(220)
    check(help.phase == .idle, "visible exit")
    for visible in [false, true] {
      for menu in [true, false] {
        let id = UUID().uuidString
        for _ in 0..<4 {
          await activate()
          let revision = policy.revision
          request(id)
          if visible { await pause(650) }
          if revision == policy.revision { break }
        }
        check(help.phase.activeRequest?.id == AnyHashable(id) && help.phase.isVisible == visible, "help precondition")
        if menu {
          let native = NSMenu()
          native.addItem(withTitle: "Test", action: nil, keyEquivalent: "")
          let finish: @MainActor @Sendable () -> Void = {
            check(policy.nativeTracking && help.phase == .idle, "menu cancels help")
            native.cancelTracking()
          }
          let timer = Timer(timeInterval: 0.15, repeats: false) { _ in MainActor.assumeIsolated { finish() } }
          RunLoop.main.add(timer, forMode: .common)
          native.popUp(positioning: nil, at: CGPoint(x: 200, y: 200), in: desktop)
        } else {
          let pop = NSPopover()
          pop.animates = false
          pop.behavior = .transient
          let vc = NSViewController()
          let label = NSTextField(labelWithString: "Test")
          label.frame = CGRect(x: 12, y: 12, width: 80, height: 20)
          let box = NSView(frame: CGRect(x: 0, y: 0, width: 104, height: 44))
          box.addSubview(label)
          vc.view = box
          vc.preferredContentSize = box.frame.size
          pop.contentViewController = vc
          pop.show(relativeTo: anchor, of: desktop, preferredEdge: .maxY)
          await pause(100)
          check(pop.isShown && help.phase == .idle, "popover cancels help")
          pop.close()
        }
        await pause()
        check(!policy.nativeTracking && help.phase == .idle, "tracking ended")
      }
    }
    await activate()
    if let button = views(desktop).compactMap({ $0 as? BoardButton }).first(where: {
      $0.identifier?.rawValue == "slider.horizontal.3" && !$0.isHiddenOrHasHiddenAncestor
    }) {
      let initial = NSApp.windows.filter { $0.isVisible }
      button.performClick(nil)
      await pause()
      if let outer = NSApp.windows.first(where: { $0.isVisible && !initial.contains($0) && $0.contentView != nil }),
        let content = outer.contentView {
        let anchorView = NativePopoverAnchor(frame: anchor)
        content.addSubview(anchorView)
        let nestedLabel = NSTextField(labelWithString: "Nested")
        nestedLabel.frame = CGRect(x: 12, y: 12, width: 80, height: 20)
        let nestedBox = NSView(frame: CGRect(x: 0, y: 0, width: 104, height: 44))
        nestedBox.addSubview(nestedLabel)
        anchorView.show(view: nestedBox)
        await pause()
        if let nested = anchorView.popup,
          let child = nested.contentViewController?.view.window {
          check(nested.isShown && outer.isVisible, "nested above Display")
          key(NSApp.keyWindow ?? child)
          await pause()
          check(!nested.isShown && outer.isVisible, "Escape only closes nested popover")
          nested.close()
        } else { check(false, "child popover") }
        anchorView.removeFromSuperview()
        if outer.isVisible { key(outer) }
        await pause()
        check(!outer.isVisible, "Escape closes Display")
      } else { check(false, "Display popover") }
      views(desktop).compactMap { $0 as? PaneNavigationBar }.forEach { $0.dismissConfiguration() }
      await pause()
    } else { check(false, "Display button") }
    await activate()
    request("pending")
    check(help.phase.activeRequest != nil, "pending help")
    for (code, chars, flags) in [(UInt16(40), "k", NSEvent.ModifierFlags.command),
      (45, "n", .command), (3, "f", [.command, .shift])] {
      if code == 3 {
        w.activePane.selected = w.items.first?.id
        await pause()
        check(w.activePane.selected != nil, "task detail before search")
      }
      let selection = w.activePane.selected
      NSApp.sendEvent(mouse(.mouseMoved, pt))
      await activate()
      if code == 40 { NSCursor.resizeLeftRight.set() }
      check(!policy.blocked && !policy.nativeTracking, "workspace ready for shortcut")
      key(win, code, chars, flags)
      for _ in 0..<80 where !policy.blocked { await pause(10) }
      if code == 40 { check(NSCursor.current != .resizeLeftRight, "resize interrupted") }
      check(code == 45 ? w.activePane.composer.isPresented :
        w.activePane.paletteMode == (code == 40 ? .command : .search), "active pane owns presentation")
      check(policy.blocked && !hover(), "\(chars) opening owns input")
      await pause(570)
      check(help.phase == .idle, "no stale help")
      await activate()
      NSApp.sendEvent(mouse(.mouseMoved, point(95, 17)))
      check(!hover() && !policy.permits(.activate, cell), "background row remains inactive")
      let oldCount = w.items.count
      key(win, 2, "d", .command)
      key(win, code == 45 ? 40 : 45, code == 45 ? "k" : "n", .command)
      await pause(90)
      check(policy.blocked && w.items.count == oldCount &&
        (code == 45 ? (w.paletteMode == nil && w.activePane.paletteMode == nil) :
          (!w.composer.isPresented && !w.activePane.composer.isPresented)), "background commands")
      let points = cells.map { $0.convert(CGPoint(x: 55, y: 17), to: nil) } +
        [CGPoint(x: 70, y: 260), CGPoint(x: desktop.bounds.width - 40, y: 200),
         CGPoint(x: desktop.bounds.width / 2, y: desktop.bounds.height - 35)]
      check(policy.blocked && points.allSatisfy { p in
        guard let root = policy.modalRoot, let hit = desktop.hitTest(desktop.superview!.convert(p, from: nil)) else { return false }
        return hit === root || hit.isDescendant(of: root)
      }, "modal hit testing across workspace")
      if code == 40 {
        if let field = win.firstResponder as? NSTextView {
          for sample in ["한", "かな", "中文"] {
            field.setMarkedText(sample, selectedRange: NSRange(location: 0, length: 0),
              replacementRange: NSRange(location: NSNotFound, length: 0))
            check(field.hasMarkedText() && policy.blocked, "marked text \(sample)")
            field.unmarkText()
            field.selectAll(nil)
            field.delete(nil)
          }
        } else { check(false, "palette field") }
        NSApp.postEvent(mouse(.leftMouseUp, pt), atStart: true)
        NSApp.sendEvent(mouse(.leftMouseDown, pt))
      } else { key(win) }
      await pause(45)
      check(policy.blocked || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "fade isolation")
      await pause()
      check(!policy.blocked && w.selected == nil && w.activePane.selected == selection, "dismiss \(chars) without activation")
      if policy.blocked {
        w.paletteMode = nil
        w.activePane.paletteMode = nil
        w.composer.isPresented = false
        w.activePane.composer.isPresented = false
        await pause()
      }
    }
    w.activePane.selected = nil
    if let pane = w.secondPane { w.closePane(pane) }
    await pause()
    guard w.items.count >= 2, let row = w.items.first else { check(false, "fixture rows"); return }
    // Keep the physical responder mounted while changing the row identity.
    let recycled = AppKitTaskCell(frame: CGRect(x: 30, y: 120, width: 540, height: 34))
    desktop.addSubview(recycled)
    func bind(_ task: Todo) {
      recycled.configure(w, row: task, section: TaskSection(day: nil, rows: []),
        properties: [], width: 540, artwork: AppKitTaskCell.Artwork(),
        style: TaskCellStyle(BoardStyle(displayScale: win.backingScaleFactor, dark: false, rtl: false)))
    }
    bind(w.items[0])
    let field = NSTextField(string: "Origin")
    field.frame = CGRect(x: 60, y: 4, width: 100, height: 22)
    recycled.addSubview(field)
    let origin = InteractionFocus(field)
    check(origin.restore(in: win), "original responder eligible")
    _ = win.makeFirstResponder(nil)
    let press = recycled.convert(CGPoint(x: 390, y: 17), to: nil)
    recycled.mouseDown(with: mouse(.leftMouseDown, press))
    bind(w.items[1])
    recycled.mouseUp(with: mouse(.leftMouseUp, press))
    check(w.selected == nil && recycled.task == w.items[1].id, "reuse cancels press")
    check(field.window === win && !origin.restore(in: win), "recycled responder rejected")
    let removal = InteractionFocus(field)
    field.removeFromSuperview()
    check(!removal.restore(in: win), "detached responder rejected")
    recycled.removeFromSuperview()

    w.selected = row.id
    await pause()
    let presenter = AttachmentPresenter<Todo>()
    presenter.install(in: desktop, library: w, rowID: row.id)
    let data = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)!.tiffRepresentation!
    let image = ImageViewerRequest(recordID: "fixture", rowID: row.id, key: "photo", name: "Photo.tiff", data: data)
    presenter.lightbox = image
    await pause(500)
    check(policy.modalRoot is ViewerHost, "viewer mounted")
    closedViewer = policy.modalRoot
    presenter.beginCrop(image)
    await pause(500)
    if let panel = policy.modalRoot?.window as? ViewerPanel {
      closedPanel = panel
      key(panel)
      await pause()
      key(win, repeatKey: true)
      await pause()
      check(presenter.cropping == nil && presenter.lightbox != nil && policy.modalRoot is ViewerHost && w.selected == row.id, "crop Escape and repeat")
    } else { check(false, "crop panel mounted") }
    await activate()
    key(win)
    await pause(600)
    key(win, repeatKey: true)
    check(presenter.lightbox == nil && !policy.blocked && w.selected == row.id, "viewer Escape preserves detail")
    host.removeFromSuperview()
    await pause()
    await activate()
    if ProcessInfo.processInfo.environment["HARU_NATIVE_TAGS"] == "1" { await nativeTags(win, desktop) }
    print("registrations", WindowPointerRouter.registrationCounts, MacDragController.shared.registrationCounts)
    closedWindow = win
    keeper = NSWindow(contentRect: CGRect(x: -2000, y: 0, width: 30, height: 30), styleMask: [.titled], backing: .buffered, defer: false)
    keeper?.orderBack(nil)
    win.close()
    await pause(500)
    print("closed", WindowPointerRouter.registrationCounts, MacDragController.shared.registrationCounts)
    check(!policy.blocked, "presentation stack released")
    check(WindowPointerRouter.registrationCounts == [0, 0] && MacDragController.shared.registrationCounts == [0, 0],
      "window registrations released")
  }
}
