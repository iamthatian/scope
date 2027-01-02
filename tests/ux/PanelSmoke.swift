#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
func mountNativePanel(in viewport: TaskViewportController) -> @MainActor () -> Bool {
  var flag = false
  var index = 0
  var opened = false
  let panel = NativePanel([
    .flag("References and related items", flag) { flag = $0 },
    .segments("Depth", ["1 hop", "2 hops", "3 hops"], 0) { index = $0 },
    .action("Open") { opened = true }
  ])
  _ = viewport.view
  let panelView = NativePanelView()
  panelView.apply(panel.rows)
  panelView.frame = CGRect(x: 0, y: 0, width: 228, height: 180)
  viewport.canvas.subviews.forEach { $0.removeFromSuperview() }
  viewport.canvas.addSubview(panelView)
  viewport.setDocumentHeight(180)
  viewport.update(timeline: nil)
  return {
    #if os(macOS)
    viewport.view.layoutSubtreeIfNeeded()
    @MainActor func flatten(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(flatten) }
    let views = flatten(viewport.view)
    guard let toggle = views.compactMap({ $0 as? NSSwitch }).first,
      let segments = views.compactMap({ $0 as? NSSegmentedControl }).first,
      let action = views.compactMap({ $0 as? NSButton }).first(where: { $0.title == "Open" }),
      segments.bounds.width > 150, action.bounds.height > 0 else { return false }
    toggle.state = .on
    toggle.sendAction(toggle.action, to: toggle.target)
    segments.selectedSegment = 2
    segments.sendAction(segments.action, to: segments.target)
    action.performClick(nil)
    #else
    viewport.view.layoutIfNeeded()
    @MainActor func flatten(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(flatten) }
    let views = flatten(viewport.view)
    guard let toggle = views.compactMap({ $0 as? UISwitch }).first,
      let segments = views.compactMap({ $0 as? UISegmentedControl }).first,
      let action = views.compactMap({ $0 as? UIButton }).first(where: { $0.currentTitle == "Open" }),
      segments.bounds.width > 150, action.bounds.height > 0 else { return false }
    toggle.isOn = true
    toggle.sendActions(for: .valueChanged)
    segments.selectedSegmentIndex = 2
    segments.sendActions(for: .valueChanged)
    action.sendActions(for: .touchUpInside)
    #endif
    return flag && index == 2 && opened
  }
}

@MainActor
func checkSuggestionSurface() -> Bool {
  let overlay = SuggestionSurface(frame: CGRect(x: 0, y: 0, width: 290, height: 160))
  var selected = -1
  let rows = (0..<20).map { SuggestionMenu.Row(name: "Command \($0)", symbol: "plus", command: "/\($0)") }
  overlay.update(SuggestionMenu(items: rows, selected: 0) { selected = $0 })
  overlay.update(SuggestionMenu(items: rows, selected: 17) { selected = $0 })
  #if os(macOS)
  overlay.layoutSubtreeIfNeeded()
  guard let scroll = overlay.subviews.compactMap({ $0 as? NSScrollView }).first,
    let table = scroll.documentView as? NSTableView,
    !table.acceptsFirstResponder, table.selectedRow == 17,
    table.visibleRect.intersects(table.rect(ofRow: 17)) else { return false }
  #else
  overlay.layoutIfNeeded()
  guard let table = overlay.subviews.compactMap({ $0 as? UITableView }).first,
    table.indexPathForSelectedRow?.row == 17, table.contentOffset.y > 0 else { return false }
  table.delegate?.tableView?(table, didSelectRowAt: IndexPath(row: 17, section: 0))
  guard selected == 17 else { return false }
  #endif
  overlay.update(SuggestionMenu(items: [rows[4]], selected: 0) { selected = $0 })
  #if os(macOS)
  return table.numberOfRows == 1 && table.selectedRow == 0
  #else
  return table.numberOfRows(inSection: 0) == 1 && table.indexPathForSelectedRow?.row == 0
  #endif
}

#if os(macOS)
@MainActor func checkGraphPopover() {
  let root = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
  let anchor = NativePopoverAnchor(frame: CGRect(x: 100, y: 100, width: 20, height: 20))
  root.addSubview(anchor)
  let window = NSWindow(contentRect: CGRect(x: 120, y: 120, width: 300, height: 200),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.contentView = root
  window.alphaValue = 0.01
  window.orderFront(nil)
  defer { window.orderOut(nil) }
  func tick() { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
  var dismissed = false
  let panelView = NativePanelView()
  panelView.apply(NativePanel("Graph options") {}.rows)
  panelView.frame = CGRect(x: 0, y: 0, width: 258, height: 56)
  anchor.show(view: panelView) { dismissed = true }
  tick()
  guard let popup = anchor.popup, popup.isShown else {
    preconditionFailure("Missing graph popover")
  }
  panelView.apply(NativePanel("Open") {}.rows)
  tick()
  precondition(anchor.popup === popup)
  popup.performClose(nil)
  tick()
  precondition(dismissed && anchor.popup == nil)
}
#else
@MainActor func checkGraphPopover(in parent: UIViewController) async -> Bool {
  let anchor = NativePopoverAnchor(frame: CGRect(x: 100, y: 100, width: 50, height: 50))
  parent.view.addSubview(anchor)
  defer { anchor.removeFromSuperview() }
  let panelView = NativePanelView()
  panelView.apply(NativePanel("Graph options") {}.rows)
  let controller = UIViewController()
  controller.view = panelView
  controller.preferredContentSize = CGSize(width: 258, height: 56)
  anchor.show(controller)
  try? await Task.sleep(for: .seconds(1))
  guard let popup = parent.presentedViewController else { return false }
  panelView.apply(NativePanel("Open") {}.rows)
  try? await Task.sleep(for: .milliseconds(300))
  guard parent.presentedViewController === popup else { return false }
  anchor.close()
  try? await Task.sleep(for: .milliseconds(300))
  return parent.presentedViewController == nil
}
#endif

#if os(macOS) && TASKS
@MainActor private final class DisplayEvents: NSObject {
  var opened = 0
  var closed = 0
  @objc func receive(_ note: Notification) {
    guard let popover = note.object as? HaruMenuPanel, popover.contentViewController is TaskDisplayController else { return }
    if note.name == HaruMenuPanel.willShow { opened += 1 }
    else { closed += 1 }
  }
}

@MainActor func checkDisplayPresentation() {
  precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"]?.hasPrefix("/tmp/haru-display.") == true)
  let model = TaskList()
  precondition(model.ready, model.error ?? "Cannot open test workspace")
  model.browse(.all)
  model.layout = .list
  let desktop = taskDesktop(model)
  let window = TaskWindow(contentRect: CGRect(x: 0, y: 0, width: 1040, height: 700),
    styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
  window.contentView = desktop
  window.center()
  window.alphaValue = 0.01
  window.makeKeyAndOrderFront(nil)
  defer { window.orderOut(nil) }
  func settle(_ delay: Double = 0.25) { RunLoop.main.run(until: Date(timeIntervalSinceNow: delay)) }
  func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
  settle()
  let toolbar = descendants(desktop).compactMap { $0 as? PaneNavigationBar }.first!
  let anchor = toolbar.subviews.compactMap { $0 as? BoardButton }.first { $0.accessibilityLabel() == "Display" }!
  let frame = toolbar.frame
  let presenter = toolbar.display
  let events = DisplayEvents()
  for name in [HaruMenuPanel.willShow, NSWindow.willCloseNotification] {
    NotificationCenter.default.addObserver(events, selector: #selector(DisplayEvents.receive), name: name, object: nil)
  }
  defer { NotificationCenter.default.removeObserver(events) }
  anchor.performClick(nil)
  settle()
  let pop = presenter.popover!
  let controller = presenter.controller!
  let selector = descendants(controller.view).compactMap { $0 as? BoardButton }
  let layouts = model.displayLayouts
  precondition(layouts.count == 6 && selector.count == 6)
  precondition(!window.interaction.permits(.hover, desktop) && !window.interaction.permits(.tooltip, desktop))
  let height = pop.targetSize.height
  let top = pop.frame.maxY
  let chips = descendants(controller.view).compactMap { $0 as? HaruNativePropertyChip }
  precondition(chips.count == TaskPropertyKey.listKeys.count)
  for chip in chips {
    precondition(chip.superview!.bounds.contains(chip.frame), "Chip outside its measured row")
    for peer in chips where chip !== peer && chip.superview === peer.superview {
      precondition(!chip.frame.intersects(peer.frame))
    }
  }
  let original = model.listProperties
  let chip = descendants(controller.view).compactMap { $0 as? NSButton }.first {
    $0.accessibilityLabel() == TaskPropertyKey.priority.title
  }!
  chip.performClick(nil)
  precondition(model.listProperties.symmetricDifference(original) == [.priority])
  chip.performClick(nil)
  precondition(model.listProperties == original)
  precondition(pop.styleMask.contains(.nonactivatingPanel) && !pop.styleMask.contains(.titled))
  precondition(pop.frame.size == pop.targetSize && pop.parent === window)
  let toggle = descendants(controller.view).compactMap { $0 as? HaruNativeSwitch }.first!
  let nested = model.nestSubtasksInList
  toggle.performClick(nil)
  precondition(model.nestSubtasksInList != nested)
  toggle.performClick(nil)
  precondition(model.nestSubtasksInList == nested)
  let choices = descendants(controller.view).compactMap { $0 as? HaruBoardPopup }
  precondition(choices.count == 2 && choices[0].frame.minX == choices[1].frame.minX)
  let choice = choices[0]
  func dropdown() -> HaruMenuPanel {
    precondition(choice.accessibilityPerformPress())
    let child = pop.childWindows!.compactMap { $0 as? HaruMenuPanel }.first!
    precondition(child.isVisible && child.anchor === choice && child.frame.size == child.targetSize)
    return child
  }
  func pick(_ label: String) {
    let child = dropdown()
    let item = descendants(child.contentView!).compactMap { $0 as? NSButton }.first { $0.title == label }!
    item.performClick(nil)
    precondition(!child.isVisible && presenter.isPresented)
  }
  pick(String(localized: "Priority"))
  precondition(model.filter.sort == "priority" && choice.selection == 1)
  pick(String(localized: "Default"))
  precondition(model.filter.sort == nil && choice.window === controller.view.window)
  let popupWindow = controller.view.window!
  func escape(in target: NSWindow) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: target.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
      isARepeat: false, keyCode: 53)!
  }
  let menu = dropdown()
  pop.sendEvent(escape(in: pop))
  precondition(!menu.isVisible && presenter.isPresented && model.filter.sort == nil)
  let ownsFocus = popupWindow.makeFirstResponder(selector[0])
  let audit = DisplayAudit()
  audit.start(window, initial: model.layout)
  func select(_ layout: TaskLayout) {
    let button = selector.first { $0.accessibilityLabel() == NSLocalizedString(layout.rawValue, comment: "") }!
    audit.measure(from: model.layout, to: layout) {
      button.sendAction(button.action, to: button.target)
      desktop.layoutSubtreeIfNeeded()
    }
    precondition(model.layout == layout && button.state == .on)
    precondition(toolbar.superview != nil && !toolbar.isHiddenOrHasHiddenAncestor && toolbar.frame == frame)
    precondition(presenter.anchor === anchor && presenter.popover === pop && presenter.isPresented)
    precondition(pop.contentViewController === controller && pop.targetSize.width == 316)
    if [.graph, .calendar, .matrix].contains(layout) { precondition(pop.targetSize.height < height) }
  }
  for source in layouts {
    for target in layouts where source != target {
      select(source)
      select(target)
      settle(0.025)
    }
  }
  for layout in [TaskLayout.list, .board, .graph, .timeline, .list] { select(layout) }
  settle()
  audit.finish()
  fflush(stdout)
  precondition(events.opened == 1 && events.closed == 0)
  if ownsFocus { precondition(popupWindow.firstResponder === selector[0]) }
  precondition(pop.targetSize.height == height && presenter.controller === controller)
  precondition(pop.frame.size == pop.targetSize && abs(pop.frame.maxY - top) <= 1, "Unsettled menu \(pop.frame) vs \(pop.targetSize)")
  select(.graph)
  settle()
  precondition(pop.frame.size == pop.targetSize && abs(pop.frame.maxY - top) <= 1, "Collapsed menu \(pop.frame) vs \(pop.targetSize)")
  select(.list)
  settle()
  window.setContentSize(CGSize(width: 920, height: 660))
  settle()
  precondition(presenter.anchor === anchor && presenter.isPresented)
  pop.sendEvent(escape(in: pop))
  let deadline = Date(timeIntervalSinceNow: 2)
  while presenter.controller != nil && Date() < deadline { settle(0.02) }
  precondition(presenter.controller == nil && presenter.anchor == nil && presenter.popover == nil,
    "Popover cleanup failed, shown=\(pop.isVisible)")
  precondition(events.closed == 1)
  anchor.performClick(nil)
  precondition(presenter.isPresented)
  let outside = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: 10, y: 10), modifierFlags: [],
    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
    eventNumber: 1, clickCount: 1, pressure: 1)!
  precondition(!window.interaction.dismissOutsideMenu(outside) && !presenter.isPresented)
  precondition(!window.interaction.nativeTracking)
  model.toggleSplit()
  settle()
  let bars = descendants(desktop).compactMap { $0 as? PaneNavigationBar }
    .filter { !$0.isHiddenOrHasHiddenAncestor }
  precondition(bars.count == 2)
  let panes = descendants(desktop).compactMap { $0 as? TaskPane }
  let secondaryPane = panes.first { $0.w === model.secondPane }!
  let secondary = descendants(secondaryPane).compactMap { $0 as? PaneNavigationBar }.first!
  let secondAnchor = secondary.subviews.compactMap { $0 as? BoardButton }.first { $0.accessibilityLabel() == "Display" }!
  secondAnchor.performClick(nil)
  settle()
  precondition(secondary.display.isPresented)
  model.secondPane?.layout = .graph
  settle()
  precondition(secondary.display.anchor === secondAnchor && model.layout == .list)
  precondition(secondary.display.popover!.targetSize.height < height)
  model.toggleSplit()
  settle()
  precondition(secondary.display.controller == nil)
  print("PASS display identity, 30 transitions, interruption, property toggles, resizing and cleanup")
  fflush(stdout)
}
#endif
