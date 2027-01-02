import AppKit
import SwiftUI

private struct HeaderProbe: NSViewRepresentable {
  let marker: NSView
  func makeNSView(context: Context) -> NSView { marker }
  func updateNSView(_ view: NSView, context: Context) {}
}

@main
struct WorkspaceSmoke {
  @MainActor static func main() {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    if !NSScreen.screens.isEmpty { checkDisplayPresentation() }
    for visible in [true, false] {
      let split = DesktopSplitController(width: .constant(246), limits: 194...290)
      let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1024, height: 720),
                            styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
      window.titlebarAppearsTransparent = true
      window.titleVisibility = .hidden
      window.contentViewController = split
      let marker = NSButton()
      marker.isBordered = false
      let sidebar = VStack(spacing: 0) {
        HStack {
          Spacer()
          HeaderProbe(marker: marker).frame(width: 28, height: 28)
        }.frame(height: 44).windowDragBackground()
        Spacer()
      }
      window.setContentSize(CGSize(width: 1024, height: 720))
      let document = split.splitViewItems[1].viewController
      for show in [visible, !visible, visible] {
        split.update(visible: show, sidebar: AnyView(sidebar), content: AnyView(Text("Document")))
        for windowWidth in [1024.0, 710.0, 1300.0] {
          window.setContentSize(CGSize(width: windowWidth, height: 720))
          split.view.layoutSubtreeIfNeeded()
          if show {
            let center = marker.convert(CGPoint(x: marker.bounds.midX, y: marker.bounds.midY), to: nil)
            let root = window.contentView!
            precondition(root.hitTest(center) === marker, "Header control lost its click")
            let sidebarView = split.splitViewItems[0].viewController.view
            let blank = sidebarView.convert(sidebarView.bounds, to: nil).midX
            for depth in [10.0, 32.0, 42.0] {
              let hit = root.hitTest(CGPoint(x: blank, y: window.frame.height - depth))
              precondition(hit is WindowDragArea, "Blank header hit \(String(describing: hit)) at \(depth)")
            }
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
      // Offscreen layout works without a display, but AppKit needs a screen
      // to drive the split item's animation and resolve its final width.
      guard !NSScreen.screens.isEmpty else { continue }
      window.alphaValue = 0.01
      window.orderFront(nil)
      for show in [!visible, visible] {
        split.update(visible: show, sidebar: AnyView(sidebar), content: AnyView(Text("Document")))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
        precondition(split.splitViewItems[0].isCollapsed == !show)
        let expected = split.splitView.bounds.width - (show ? 246 + split.splitView.dividerThickness : 0)
        precondition(abs(document.view.frame.width - expected) < 1, "Expected \(expected) got \(document.view.frame.width) show \(show)")
      }
      // A second click during the animation must restore the original state.
      split.update(visible: !visible, sidebar: AnyView(sidebar), content: AnyView(Text("Document")))
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
      split.update(visible: visible, sidebar: AnyView(sidebar), content: AnyView(Text("Document")))
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
      precondition(split.splitViewItems[0].isCollapsed == !visible)
      split.update(visible: !visible, reduceMotion: true, sidebar: AnyView(sidebar), content: AnyView(Text("Document")))
      precondition(split.splitViewItems[0].isCollapsed == visible)
      window.orderOut(nil)
    }
    let controller = TaskViewportController()
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 320),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentViewController = controller
    window.setContentSize(CGSize(width: 440, height: 320))
    for height: CGFloat in [930.0, 430.0] {
      controller.update(Text("Inspector").frame(height: height), environment: EnvironmentValues(), timeline: nil)
      controller.view.layoutSubtreeIfNeeded()
      RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      precondition(controller.scroll.documentView?.frame.height == height, "Expected \(height), got \(controller.scroll.documentView!.frame) inside \(controller.scroll.frame)")
    }
    let checkPanel = mountNativePanel(in: controller)
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    precondition(checkPanel(), "Graph panel controls")
    checkGraphPopover()
    precondition(checkSuggestionSurface(), "Suggestion overlay scrolling and selection")
    let proxy = ScheduleScrollProxy()
    var origin = CGPoint.zero
    let extent = TimelineExtent(size: CGSize(width: 200440, height: 1300),
      slice: CGRect(x: 100000, y: 0, width: 440, height: 320), proxy: proxy, dragging: false, zoom: { _, _ in }) { origin = $0 }
    controller.update(Text("Schedule"), environment: EnvironmentValues(), timeline: extent)
    precondition(controller.scroll.gestureRecognizers.contains { $0 is NSMagnificationGestureRecognizer && $0.isEnabled })
    precondition(controller.scroll.contentView.bounds.minX == 100000)
    proxy.move?(CGPoint(x: 100220, y: 380))
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    precondition(origin == CGPoint(x: 100220, y: 380))
    let grid = CalendarGridController()
    let day = Date()
    let second = day.addingTimeInterval(86400)
    let items: [(CalendarGridController.Key, Int, AnyView)] = [
      (.date(day), 6, AnyView(Text("1").frame(height: 32))),
      (.date(second), 7, AnyView(Text("2").frame(height: 45)))
    ]
    grid.configure(items, columns: 7, gap: CGSize(width: 2, height: 3), environment: EnvironmentValues())
    precondition(grid.measure(362)?.height == 80)
    grid.view.frame = CGRect(x: 0, y: 0, width: 362, height: 80)
    grid.view.layoutSubtreeIfNeeded()
    let firstCell = grid.children[0]
    precondition(firstCell.view.frame.minX == 312 && grid.children[1].view.frame.minY == 35)
    grid.configure([items[0]], columns: 7, gap: .zero, environment: EnvironmentValues())
    precondition(grid.children.count == 1 && grid.children.first === firstCell)
    var title = "Plan"
    var editing = false
    var titleSubmitted = false
    let titleField = TaskTitleField(text: Binding(get: { title }, set: { title = $0 }),
                                    editing: Binding(get: { editing }, set: { editing = $0 }),
                                    size: 24, completed: false, submit: {
                                      titleSubmitted = true
                                      window.makeFirstResponder(nil)
                                    })
    let editor = TaskViewportController()
    window.contentViewController = editor
    window.setContentSize(CGSize(width: 440, height: 320))
    editor.update(titleField, environment: EnvironmentValues(), timeline: nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    func findTitle(in view: NSView) -> NSTextField? {
      if let field = view as? NSTextField { return field }
      for child in view.subviews {
        if let field = findTitle(in: child) { return field }
      }
      return nil
    }
    guard let field = findTitle(in: editor.view), window.makeFirstResponder(field),
          let input = field.currentEditor() as? NSTextView else { fatalError("Cannot focus title") }
    input.insertText(" ahead", replacementRange: NSRange(location: 4, length: 0))
    precondition(editing && title == "Plan ahead", "Title edit did not reach binding")
    input.setSelectedRange(NSRange(location: 2, length: 3))
    window.setContentSize(CGSize(width: 310, height: 320))
    editor.update(titleField, environment: EnvironmentValues(), timeline: nil)
    editor.view.layoutSubtreeIfNeeded()
    precondition(field.currentEditor() === input && input.selectedRange() == NSRange(location: 2, length: 3))
    input.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    precondition(titleSubmitted && !editing)
    let aliases = TaskTitleField(text: Binding(get: { title }, set: { title = $0 }),
      editing: Binding(get: { editing }, set: { editing = $0 }), size: 13, completed: false, multiline: true)
    editor.update(aliases, environment: EnvironmentValues(), timeline: nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    guard let aliasField = findTitle(in: editor.view), window.makeFirstResponder(aliasField),
      let aliasEditor = aliasField.currentEditor() as? NSTextView else { fatalError("Alias editor focus") }
    aliasEditor.setSelectedRange(NSRange(location: aliasEditor.string.utf16.count, length: 0))
    aliasEditor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    precondition(title == "Plan ahead\n" && editing, "Alias line break")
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
    let search = PopoverField(text: Binding(get: { title }, set: { title = $0 }),
      placeholder: "Project", search: true, move: { moves.append($0) }) { submitted = title }
    editor.update(search, environment: EnvironmentValues(), timeline: nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    guard let input = findTitle(in: editor.view) as? NSSearchField, window.makeFirstResponder(input),
      let writer = input.currentEditor() as? NSTextView else { fatalError("Search focus") }
    writer.insertText("Project", replacementRange: NSRange(location: 0, length: writer.string.utf16.count))
    writer.doCommand(by: #selector(NSResponder.moveDown(_:)))
    writer.doCommand(by: #selector(NSResponder.moveUp(_:)))
    precondition(moves == [1, -1])
    writer.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    precondition(submitted == "Project")
    print("PASS desktop workspace, moving resize grip and popover search")
  }
}
