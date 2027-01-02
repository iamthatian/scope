import AppKit
import QuartzCore

@main
struct WorkspaceSmoke {
  @MainActor static func main() {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    WindowChromeChecks.run()
    if !NSScreen.screens.isEmpty { checkDisplayPresentation() }
    for visible in [true, false] {
      let sidebar = DesktopSurface(HaruColors.surfaceSidebar)
      sidebar.draggable = true
      let marker = NSButton(title: "", target: nil, action: nil)
      marker.isBordered = false
      marker.frame = CGRect(x: 210, y: 8, width: 28, height: 28)
      sidebar.addSubview(marker)
      let content = DesktopSurface(HaruColors.surfaceBase)
      var resizedWidth: CGFloat = 246
      let split = DesktopSplitController(
        sidebar: sidebar,
        content: content,
        width: 246,
        limits: 194...290,
        visible: visible
      ) { resizedWidth = $0 }
      let window = NSWindow(
        contentRect: CGRect(x: 0, y: 0, width: 1024, height: 720),
        styleMask: [.titled, .resizable, .fullSizeContentView],
        backing: .buffered, defer: false)
      window.titlebarAppearsTransparent = true
      window.titleVisibility = .hidden
      window.contentViewController = split
      window.setContentSize(CGSize(width: 1024, height: 720))
      let document = split.splitViewItems[1].viewController
      for show in [visible, !visible, visible] {
        split.update(visible: show)
        for windowWidth in [1024.0, 710.0, 1300.0] {
          window.setContentSize(CGSize(width: windowWidth, height: 720))
          split.view.layoutSubtreeIfNeeded()
          if show {
            let center = marker.convert(CGPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: nil)
            let root = window.contentView!
            precondition(root.hitTest(center) === marker, "Header control lost its click")
            let offset = window.frame.height - center.y
            precondition(abs(offset - 22) < 1, "Sidebar header center is \(offset) points below the top")
          }
          let width = split.splitView.bounds.width
          let expected = show ? width - 246 - split.splitView.dividerThickness : width
          precondition(split.splitViewItems[1].viewController === document)
          precondition(abs(document.view.frame.width - expected) < 1,
            "Expected \(expected), got \(document.view.frame.width) with sidebar \(show)")
        }
      }
      _ = resizedWidth
      guard !NSScreen.screens.isEmpty else { continue }
      window.alphaValue = 0.01
      window.orderFront(nil)
      for show in [!visible, visible] {
        split.update(visible: show)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
          let animation: CABasicAnimation?
          if show {
            animation = sidebar.layer?
              .animation(forKey: "desktopSidebarSlide") as? CABasicAnimation
          } else {
            animation = split.splitView.layer?.sublayers?
              .compactMap { $0.animation(forKey: "desktopSidebarSlide") as? CABasicAnimation }.first
          }
          precondition(animation != nil, "Expected sidebar slide animation for show=\(show)")
          if !show {
            let target = animation?.toValue as? CGFloat ?? 0
            precondition(abs(target + 246) < 0.5,
              "Sidebar collapse translated to \(target), expected -246")
          }
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
        precondition(split.splitViewItems[0].isCollapsed == !show)
        let expected = split.splitView.bounds.width - (show ? 246 + split.splitView.dividerThickness : 0)
        precondition(abs(document.view.frame.width - expected) < 1,
          "Expected \(expected) got \(document.view.frame.width) show \(show)")
      }
      // A second click during the animation must restore the original state.
      split.update(visible: !visible)
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
      split.update(visible: visible)
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
      precondition(split.splitViewItems[0].isCollapsed == !visible)
      split.update(visible: !visible, reduceMotion: true)
      precondition(split.splitViewItems[0].isCollapsed == visible)
      window.orderOut(nil)
    }

    let controller = TaskViewportController()
    let window = NSWindow(
      contentRect: CGRect(x: 0, y: 0, width: 440, height: 320),
      styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentViewController = controller
    window.setContentSize(CGSize(width: 440, height: 320))
    for height: CGFloat in [930.0, 430.0] {
      controller.setDocumentHeight(height)
      controller.update(timeline: nil)
      controller.view.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      precondition(controller.scroll.documentView?.frame.height == height,
        "Expected \(height), got \(controller.scroll.documentView!.frame) inside \(controller.scroll.frame)")
    }
    let checkPanel = mountNativePanel(in: controller)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    precondition(checkPanel(), "Graph panel controls")
    checkGraphPopover()
    precondition(checkSuggestionSurface(), "Suggestion overlay scrolling and selection")

    let proxy = ScheduleScrollProxy()
    var origin = CGPoint.zero
    let extent = TimelineExtent(
      size: CGSize(width: 200440, height: 1300),
      slice: CGRect(x: 100000, y: 0, width: 440, height: 320),
      proxy: proxy, dragging: false, zoom: { _, _ in }) { origin = $0 }
    controller.update(timeline: extent)
    precondition(controller.scroll.gestureRecognizers.contains { $0 is NSMagnificationGestureRecognizer && $0.isEnabled })
    precondition(controller.scroll.contentView.bounds.minX == 100000)
    proxy.move?(CGPoint(x: 100220, y: 380))
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    precondition(origin == CGPoint(x: 100220, y: 380))

    let grid = TaskCalendarGrid(frame: .zero)
    let day = Date()
    let second = day.addingTimeInterval(86400)
    var firstSurface: ScheduleSurface?
    grid.configure(
      dates: [day, second],
      columns: 7,
      columnSpacing: 2,
      rowSpacing: 3,
      leading: 6
    ) { date, existing in
      let surface = existing ?? ScheduleSurface(frame: .zero)
      if date == day { firstSurface = surface }
      return (surface, date == day ? 32 : 45)
    }
    precondition(grid.measure(362).height == 80)
    grid.frame = CGRect(x: 0, y: 0, width: 362, height: 80)
    grid.layoutSubtreeIfNeeded()
    let preserved = firstSurface!
    precondition(preserved.frame.minX == 312)
    grid.configure(dates: [day], columns: 7, columnSpacing: 0, rowSpacing: 0, leading: 6) { _, existing in
      precondition(existing === preserved, "Calendar grid recreated surviving cell")
      return (existing!, 32)
    }

    var title = "Plan"
    var titleSubmitted = false
    let titleField = TaskTitleField(value: title, placeholder: "Title", size: 24, completed: false) { title = $0 }
    titleField.submit = {
      titleSubmitted = true
      window.makeFirstResponder(nil)
    }
    titleField.frame = CGRect(x: 0, y: 0, width: 440, height: 48)
    let editor = TaskViewportController()
    window.contentViewController = editor
    window.setContentSize(CGSize(width: 440, height: 320))
    editor.canvas.addSubview(titleField)
    editor.setDocumentHeight(120)
    editor.update(timeline: nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    guard window.makeFirstResponder(titleField.field),
      let input = titleField.field.currentEditor() as? NSTextView else { fatalError("Cannot focus title") }
    input.insertText(" ahead", replacementRange: NSRange(location: 4, length: 0))
    precondition(titleField.editing && title == "Plan ahead", "Title edit did not reach callback")
    input.setSelectedRange(NSRange(location: 2, length: 3))
    window.setContentSize(CGSize(width: 310, height: 320))
    editor.view.layoutSubtreeIfNeeded()
    precondition(titleField.field.currentEditor() === input && input.selectedRange() == NSRange(location: 2, length: 3))
    input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    precondition(titleSubmitted && !titleField.editing)

    let aliases = TaskTitleField(value: title, placeholder: "Aliases", size: 13, completed: false, multiline: true) { title = $0 }
    aliases.frame = CGRect(x: 0, y: 0, width: 310, height: 60)
    editor.canvas.subviews.forEach { $0.removeFromSuperview() }
    editor.canvas.addSubview(aliases)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    guard window.makeFirstResponder(aliases.field),
      let aliasEditor = aliases.field.currentEditor() as? NSTextView else { fatalError("Alias editor focus") }
    aliasEditor.setSelectedRange(NSRange(location: aliasEditor.string.utf16.count, length: 0))
    aliasEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    precondition(title == "Plan ahead\n" && aliases.editing, "Alias line break")
    window.makeFirstResponder(nil)

    var offsets = [CGFloat]()
    let grip = ScheduleTracking.Surface(frame: CGRect(x: 0, y: 0, width: 44, height: 10))
    grip.model = ScheduleTracking(mode: .vertical) { value, ended in
      offsets.append(value.dy)
      precondition(ended == (offsets.count == 2))
    }
    editor.view.addSubview(grip)
    func event(_ type: NSEvent.EventType, _ y: CGFloat) -> NSEvent {
      NSEvent.mouseEvent(with: type, location: CGPoint(x: 18, y: y), modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }
    grip.mouseDown(with: event(.leftMouseDown, 110))
    grip.mouseDragged(with: event(.leftMouseDragged, 109))
    grip.mouseDragged(with: event(.leftMouseDragged, 97))
    grip.frame.origin.y += 13
    grip.mouseUp(with: event(.leftMouseUp, 84))
    precondition(offsets == [13, 26])

    var submitted = ""
    var moves = [Int]()
    let search = PopoverField(
      text: title,
      placeholder: "Project",
      search: true,
      onTextChange: { title = $0 },
      move: { moves.append($0) },
      submit: { submitted = title }
    )
    search.frame = CGRect(x: 0, y: 0, width: 260, height: 28)
    editor.canvas.subviews.forEach { $0.removeFromSuperview() }
    editor.canvas.addSubview(search)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    func findSearch(in view: NSView) -> NSSearchField? {
      if let field = view as? NSSearchField { return field }
      for child in view.subviews {
        if let field = findSearch(in: child) { return field }
      }
      return nil
    }
    guard let searchField = findSearch(in: search), window.makeFirstResponder(searchField),
      let writer = searchField.currentEditor() as? NSTextView else { fatalError("Search focus") }
    writer.insertText("Project", replacementRange: NSRange(location: 0, length: writer.string.utf16.count))
    writer.doCommand(by: #selector(NSResponder.moveDown(_:)))
    writer.doCommand(by: #selector(NSResponder.moveUp(_:)))
    precondition(moves == [1, -1])
    writer.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    precondition(submitted == "Project")
    print("PASS desktop workspace, moving resize grip and popover search")
  }
}
