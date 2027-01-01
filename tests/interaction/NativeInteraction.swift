import SwiftUI

@main @MainActor struct NativeInteraction {
  static func main() {
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-workflows.") == true)
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let model = TaskList()
    let desktop = taskDesktop(model)
    // Match HoverTests. An offscreen test should not take key status from
    // the user's active app. AppKit still owns the real field editor.
    final class Window: TaskWindow {
      override var isKeyWindow: Bool { true }
    }
    let window = Window(contentRect: CGRect(x: -3000, y: 20, width: 960, height: 730),
      styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = desktop
    window.orderBack(nil)
    defer { window.close() }

    func until(_ label: String, _ ready: () -> Bool) {
      let deadline = Date(timeIntervalSinceNow: 3)
      while !ready() && Date() < deadline {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
      }
      precondition(ready(), "\(label) (key=\(window.isKeyWindow), help=\(window.interaction.help != nil), responder=\(String(describing: window.firstResponder)))")
    }
    until("workspace") { model.ready && desktop.bounds.width > 0 }
    let policy = window.interaction
    let cell = AppKitTaskCell(frame: CGRect(x: 0, y: 100, width: 640, height: 40))
    desktop.addSubview(cell)
    func configure(_ title: String) {
      cell.configure(model, row: Todo(title: title), section: TaskSection(day: nil, rows: []),
        properties: [], width: 640, artwork: AppKitTaskCell.Artwork(),
        style: TaskCellStyle(BoardStyle(displayScale: 2, dark: false, rtl: false)))
    }
    configure("First")
    precondition(cell.editsTitle([]) && !cell.editsTitle(.command) && !cell.editsTitle(.shift))
    cell.updateSelection(true, false, above: false, below: false)
    precondition(!cell.editsTitle([]))
    cell.updateSelection(false, false, above: false, below: false)
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { cell.convert(CGPoint(x: x, y: y), to: nil) }
    precondition(!cell.acceptsPointer(point(0, 17)))
    precondition(!cell.acceptsPointer(point(TaskRowMetrics.rowHighlightInset + 1, 1)))
    precondition(!cell.acceptsPointer(point(300, 37)))
    precondition(cell.acceptsPointer(point(300, 17)))
    func mouse(_ type: NSEvent.EventType) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: point(300, 17), modifierFlags: [], timestamp: 1,
        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 0)!
    }
    cell.mouseDown(with: mouse(.leftMouseDown))
    configure("Recycled")
    cell.mouseUp(with: mouse(.leftMouseUp))
    precondition(model.selected == nil)
    func isolated() {
      for capability in [InteractionCapability.activate, .beginDrag, .receiveDrop, .hover, .tooltip,
        .keyboardCommand, .keyboardFocus, .cursor] {
        precondition(!policy.permits(capability, cell))
      }
      let hit = desktop.hitTest(desktop.superview!.convert(point(300, 17), from: nil))
      precondition(hit === policy.modalRoot || hit?.isDescendant(of: policy.modalRoot!) == true)
      precondition(!window.makeFirstResponder(cell))
    }
    let other = NSWindow(contentRect: desktop.bounds, styleMask: .borderless, backing: .buffered, defer: false)
    precondition(!other.interaction.blocked)
    let old = NSTextField(string: "Origin")
    old.frame = CGRect(x: 50, y: 100, width: 100, height: 30)
    desktop.addSubview(old)
    let anchor = CGRect(x: 50, y: 50, width: 30, height: 30)
    for mode in [PaletteMode.command, .search] {
      cell.mouseDown(with: mouse(.leftMouseDown))
      precondition(window.makeFirstResponder(old))
      until("workspace help registered") { HaruWindowTooltips.coordinator(for: window) != nil }
      let existing = HaruWindowTooltips.coordinator(for: window)!
      existing.request(id: "anchor", content: HaruTooltipContent(title: "Shortcut"), anchorRect: anchor)
      precondition(existing.phase.activeRequest != nil)
      model.paletteMode = mode
      until("palette") { policy.blocked }
      isolated()
      precondition(other.interaction.permits(.activate, other.contentView))
      precondition(existing.phase == .idle)
      until("palette field editor") { (window.firstResponder as? NSTextView)?.isFieldEditor == true }
      precondition(old.currentEditor() == nil)
      cell.mouseUp(with: mouse(.leftMouseUp))
      precondition(model.selected == nil)
      if mode == .search { old.removeFromSuperview() }
      model.paletteMode = nil
      until("palette unmounted") { !policy.blocked }
      if mode == .search { precondition(window.firstResponder !== old) }
      else { precondition(old.currentEditor() != nil, "restore original field") }
    }
    model.composer.isPresented = true
    until("composer") { policy.blocked }
    isolated()
    model.composer.isPresented = false
    until("composer unmounted") { !policy.blocked }
    // Exercise the same MediaOverlay anchor installed by the document.
    let image = ImageViewerRequest(recordID: nil, rowID: UUID(), key: "test", name: "Image", data: Data())
    let presentation = NSHostingView(rootView: Color.clear.imagePresentation(.constant(image), fullWindow: true) { _ in
      Color.black
    })
    presentation.frame = desktop.bounds
    desktop.addSubview(presentation)
    until("viewer") { policy.modalRoot is ViewerHost }
    let viewer = policy.modalRoot as! ViewerHost
    isolated()
    var cancellations = 0
    let parent = TaskCommandAnchor.HostView()
    parent.handle = { _, _ in cancellations += 1; return true }
    desktop.addSubview(parent)
    func escape(repeated: Bool) -> NSEvent {
      NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2,
        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
        isARepeat: repeated, keyCode: 53)!
    }
    final class Count: @unchecked Sendable { var value = 0 }
    let keys = Count()
    let observer = NotificationCenter.default.addObserver(forName: ViewerHost.key, object: nil, queue: .main) { _ in
      keys.value += 1
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    let crop = NSHostingView(rootView: Color.clear.imagePresentation(.constant(image)) { _ in Color.gray })
    crop.frame = viewer.bounds
    viewer.addSubview(crop)
    until("nested image editor") { policy.modalRoot?.window is ViewerPanel }
    let panel = policy.modalRoot!.window as! ViewerPanel
    let cropKeys = Count()
    let cropObserver = NotificationCenter.default.addObserver(forName: ViewerPanel.escape, object: nil, queue: .main) { _ in
      cropKeys.value += 1
    }
    defer { NotificationCenter.default.removeObserver(cropObserver) }
    precondition(!policy.permits(.keyboardCommand, viewer))
    panel.sendEvent(escape(repeated: false))
    panel.sendEvent(escape(repeated: true))
    precondition(cropKeys.value == 1 && keys.value == 0 && cancellations == 0)
    crop.removeFromSuperview()
    until("viewer restored") { policy.modalRoot === viewer }
    precondition(window.makeFirstResponder(viewer))
    window.sendEvent(escape(repeated: false))
    precondition(keys.value == 1 && cancellations == 0, "viewer must own Escape")
    presentation.removeFromSuperview()
    until("viewer unmounted") { !policy.blocked }
    window.sendEvent(escape(repeated: true))
    precondition(cancellations == 0)
    let peers = HaruPresentationCoordinator()
    let first = peers.open(peerID: "palette")
    let replacement = peers.open(peerID: "palette")
    peers.close(first)
    precondition(peers.activePeer == replacement)
    peers.close(replacement)
    print("PASS NativeInteraction")
  }
}
