import AppKit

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
    // Exercise the native window presentation used by the document.
    let image = ImageViewerRequest(recordID: nil, rowID: UUID(), key: "test", name: "Image", data: Data())
    var keys = 0
    let presentation = ImagePresentation()
    presentation.show(image, actions: ViewerActions(close: { keys += 1 }), in: window)
    until("viewer") { policy.modalRoot is ViewerHost }
    let viewer = policy.modalRoot as! ViewerHost
    isolated()
    // Track whether Escape leaks past the modal viewer into the workspace.
    var cancellations = 0
    model.browse(.all)
    if let firstRow = model.visible.first { model.highlighted = firstRow.id }
    let initialHighlight = model.highlighted
    func escape(repeated: Bool) -> NSEvent {
      NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 2,
        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
        isARepeat: repeated, keyCode: 53)!
    }
    var cropKeys = 0
    let crop = ImagePresentation()
    crop.show(image, actions: ViewerActions(apply: { _, _, _ in }, close: { cropKeys += 1 }), in: window)
    until("nested image editor") { policy.modalRoot?.window is ViewerPanel }
    let panel = policy.modalRoot!.window as! ViewerPanel
    precondition(!policy.permits(.keyboardCommand, viewer))
    panel.sendEvent(escape(repeated: false))
    panel.sendEvent(escape(repeated: true))
    if model.highlighted != initialHighlight { cancellations += 1 }
    precondition(cropKeys == 1 && keys == 0 && cancellations == 0)
    crop.close()
    until("viewer restored") { policy.modalRoot === viewer }
    precondition(window.makeFirstResponder(viewer))
    window.sendEvent(escape(repeated: false))
    if model.highlighted != initialHighlight { cancellations += 1 }
    precondition(keys == 1 && cancellations == 0, "viewer must own Escape")
    presentation.close()
    until("viewer unmounted") { !policy.blocked }
    window.sendEvent(escape(repeated: true))
    if model.highlighted != initialHighlight { cancellations += 1 }
    precondition(cancellations == 0)
    model.highlighted = nil

    // Verify opt-in tooltips and peer popover coordination on DesktopButton.
    let implicitButton = DesktopButton("star", label: "Star") {}
    precondition(implicitButton.haruTip == nil, "Icon-only DesktopButton must not auto-create tooltips")
    let explicitButton = DesktopButton("star", label: "Star", tooltip: .init(title: "Star task")) {}
    precondition(explicitButton.haruTip?.title == "Star task", "Explicit tooltip must be preserved")
    let peers = window.presentations
    let first = peers.open(peerID: "palette")
    let replacement = peers.open(peerID: "palette")
    peers.close(first)
    precondition(peers.activePeer == replacement)
    peers.close(replacement)
    // Exercise the actual AppKit controls without presenting a second desktop.
    func descendants(_ view: NSView) -> [NSView] {
      [view] + view.subviews.flatMap(descendants)
    }
    func click(_ title: String, in controller: NSViewController) {
      let buttons = descendants(controller.view).compactMap { $0 as? NSButton }
      guard let button = buttons.first(where: { $0.title == title && !$0.isHiddenOrHasHiddenAncestor }) else {
        preconditionFailure("Missing control: " + title)
      }
      precondition(button.isEnabled && button.sendAction(button.action, to: button.target), title)
    }

    model.browse(.all)
    model.clearFilterCriteria()
    var closed = false
    let filters = TaskFiltersController(model) { closed = true }
    let search = descendants(filters.view).compactMap { $0 as? BoardSearchField }.first!
    search.field.stringValue = "prior"
    search.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search.field))
    precondition(search.field.sendAction(search.field.action, to: search.field.target))
    precondition(!closed && search.field.stringValue.isEmpty && search.placeholder == "Search values")
    click("High", in: filters)
    precondition(closed && Set(model.selectedValues("priority").map(\.value)) == ["3"])
    closed = false
    click("Low", in: filters)
    precondition(closed && Set(model.selectedValues("priority").map(\.value)) == ["1", "3"])
    closed = false
    filters.cancelOperation(nil)
    precondition(!closed && search.placeholder == "Add filter")
    click("Pinned", in: filters)
    precondition(closed && model.filter.starred && model.filterConditions.count == 2)
    closed = false
    click("Clear all", in: filters)
    precondition(!closed && !model.hasActiveFilter)
    filters.cancelOperation(nil)
    precondition(closed)

    let now = Date()
    model.standaloneFocusHistory = [.init(start: now.addingTimeInterval(-300), end: now.addingTimeInterval(-120))]
    model.standaloneFocus = .init(start: now.addingTimeInterval(-75), mode: .stopwatch, minutes: nil)
    let focus = ActiveFocusController(model)
    click("Pause", in: focus)
    precondition(model.focusPausedAt != nil)
    click("Resume", in: focus)
    precondition(model.focusPausedAt == nil)
    click("Session history", in: focus)
    let history = descendants(focus.view).compactMap { ($0 as? NSTextField)?.stringValue }
    precondition(history.contains("Independent session") && history.contains("3m"))
    click("Finish session", in: focus)
    precondition(!model.hasActiveFocus && model.standaloneFocusHistory.count == 2)
    print("PASS toolbar filters and active focus")

    // Verify Cmd-N composer presents above TaskDetail (never hidden behind it)
    let firstTask = Todo(id: UUID(), title: "Detail target", revision: 1)
    model.items = [firstTask]
    model.recordsChanged()
    model.selected = firstTask.id
    until("detail mounted") { model.showsTaskDetail }
    model.openComposer()
    until("composer over detail") { policy.blocked && model.composer.isPresented }
    let modalSurface = window.contentView?.subviews.last
    precondition(modalSurface is NativeModalSurface, "Cmd-N composer must be mounted above TaskDetail in NativeModalHost")
    model.composer.isPresented = false
    until("composer dismissed") { !policy.blocked && !model.composer.isPresented }
    precondition(model.selected == firstTask.id, "Dismissing Cmd-N must preserve open TaskDetail")
    model.selected = nil
    until("detail closed") { !model.showsTaskDetail }
    print("PASS Cmd-N above TaskDetail")
    print("PASS NativeInteraction")
  }
}
