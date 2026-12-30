import SwiftUI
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
    .flag("References and related items", Binding(get: { flag }, set: { flag = $0 })),
    .segments("Depth", ["1 hop", "2 hops", "3 hops"], 0) { index = $0 },
    .action("Open") { opened = true }
  ])
  viewport.update(panel.frame(width: 228), environment: EnvironmentValues(), timeline: nil)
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

@MainActor final class PopoverProbe: ObservableObject {
  @Published var shown = false
  @Published var title = "Graph options"
}

struct PopoverTrigger: View {
  @ObservedObject var probe: PopoverProbe
  var body: some View {
    NativePopoverAnchor(shown: $probe.shown) {
      AnyView(NativePanel(probe.title) { probe.shown = false }.padding().frame(width: 258))
    }.frame(width: 1, height: 1)
  }
}

#if os(macOS)
@MainActor func checkGraphPopover() {
  let probe = PopoverProbe()
  let host = NSHostingController(rootView: PopoverTrigger(probe: probe))
  let window = NSWindow(contentRect: CGRect(x: 120, y: 120, width: 300, height: 200),
    styleMask: .borderless, backing: .buffered, defer: false)
  window.contentViewController = host
  window.alphaValue = 0.01
  window.orderFront(nil)
  defer { window.orderOut(nil) }
  func tick() { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
  func anchor(_ view: NSView) -> NativePopoverAnchor.Anchor? {
    if let match = view as? NativePopoverAnchor.Anchor { return match }
    return view.subviews.compactMap(anchor).first
  }
  tick()
  probe.shown = true
  tick()
  guard let view = anchor(host.view), let popup = view.popup, popup.isShown else {
    preconditionFailure("Missing graph popover")
  }
  probe.title = "Open"
  tick()
  precondition(view.popup === popup && popup.contentSize.width >= 250)
  popup.performClose(nil)
  tick()
  precondition(!probe.shown && view.popup == nil)
}
#else
@MainActor func checkGraphPopover(in parent: UIViewController) async -> Bool {
  let probe = PopoverProbe()
  let host = UIHostingController(rootView: PopoverTrigger(probe: probe))
  parent.addChild(host)
  host.view.frame = CGRect(x: 100, y: 100, width: 50, height: 50)
  parent.view.addSubview(host.view)
  host.didMove(toParent: parent)
  defer {
    host.willMove(toParent: nil)
    host.view.removeFromSuperview()
    host.removeFromParent()
  }
  probe.shown = true
  try? await Task.sleep(for: .seconds(1))
  guard let popup = host.presentedViewController,
    popup.popoverPresentationController?.sourceView is NativePopoverAnchor.Anchor else { return false }
  probe.title = "Open"
  try? await Task.sleep(for: .milliseconds(300))
  guard host.presentedViewController === popup, popup.preferredContentSize.width >= 250 else { return false }
  probe.shown = false
  try? await Task.sleep(for: .milliseconds(300))
  return host.presentedViewController == nil
}
#endif
