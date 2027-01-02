import AppKit
import SwiftUI

// swiftc apple/Packages/HaruWorkspace/Sidebar/Sidebar{Cell,Outline}.swift tests/ux/SidebarOutlineTests.swift -o /tmp/sidebar-tests
// The standalone outline does not mount the app tooltip coordinator.
struct HaruTooltipContent { let title: String }

@main @MainActor struct SidebarOutlineTests {
  static func main() {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 224, height: 420),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }

    var actions = [String]()
    func sidebar(expanded: Bool, height: CGFloat = 35, count: Int = 100) -> SidebarOutline {
      let children = (0..<count).map { i in
        SidebarItem("child-\(i)", "Child \(i)", icon: "folder", style: .project, depth: 1, height: 27)
      }
      var root = SidebarItem("root", "Project", icon: "folder", style: .project, children: children,
        expanded: expanded, height: height) { actions.append("browse") }
      root.toggle = { actions.append("toggle") }
      root.editIcon = { actions.append("icon") }
      root.menu = { _ in AnyView(Text("Actions")) }
      var sibling = SidebarItem("sibling", "Other", icon: "folder", style: .note, height: 27)
      if height == 60 {
        sibling.editor = .init(initial: "Draft", placeholder: "Title") { actions.append($0 ?? "cancel") }
      }
      return SidebarOutline(items: [root, sibling], spacing: 2, inset: 12)
    }
    let host = NSHostingView(rootView: sidebar(expanded: false))
    window.contentView = host
    window.alphaValue = 0
    window.orderFront(nil)
    func settle() {
      for _ in 0..<4 {
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.025))
      }
    }
    func outline(in view: NSView) -> NSOutlineView? {
      if let table = view as? NSOutlineView { return table }
      return view.subviews.compactMap { outline(in: $0) }.first
    }
    settle()
    guard let table = outline(in: host) else { fatalError("Missing navigation outline") }
    precondition(table.numberOfRows == 2)
    let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: true) as! SidebarCell
    precondition(cell.subviews.allSatisfy { $0 is NSButton || $0 is NSTextField })
    cell.subviews.compactMap { $0 as? NSButton }.prefix(3).forEach { $0.performClick(nil) }
    precondition(actions == ["browse", "icon", "toggle"])
    let menu = cell.subviews.compactMap { $0 as? NSButton }.last!
    let move = NSEvent.mouseEvent(with: .mouseMoved, location: cell.convert(NSPoint(x: 45, y: 15), to: nil),
      modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
      eventNumber: 0, clickCount: 0, pressure: 0)!
    precondition(menu.alphaValue == 0)
    cell.mouseEntered(with: move)
    precondition(menu.alphaValue == 1)
    cell.mouseExited(with: move)
    precondition(menu.alphaValue == 0)
    let parent = table.item(atRow: 0) as AnyObject
    precondition(table.rect(ofRow: 0).height == 37)
    host.rootView = sidebar(expanded: true)
    settle()
    precondition(table.numberOfRows == 102)
    precondition(table.level(forRow: 1) == 1 && table.level(forRow: 101) == 0)
    precondition(table.item(atRow: 0) as AnyObject === parent)
    precondition(table.frameOfCell(atColumn: 0, row: 0).width > 150)
    precondition(table.frameOfCell(atColumn: 0, row: 0).width == table.frameOfCell(atColumn: 0, row: 1).width)
    table.scrollRowToVisible(100)
    settle()
    precondition(table.visibleRect.intersects(table.rect(ofRow: 100)))
    var cells = 0
    table.enumerateAvailableRowViews { _, _ in cells += 1 }
    precondition(cells < 50)
    table.scrollRowToVisible(0)
    settle()
    host.rootView = sidebar(expanded: true, count: 3)
    settle()
    precondition(table.numberOfRows == 5)
    precondition(table.item(atRow: 0) as AnyObject === parent)
    host.rootView = sidebar(expanded: false, count: 3)
    settle()
    precondition(table.numberOfRows == 2)
    host.rootView = sidebar(expanded: true, count: 3)
    settle()
    precondition(table.numberOfRows == 5)
    precondition(table.item(atRow: 0) as AnyObject === parent)
    host.rootView = sidebar(expanded: false, height: 60)
    settle()
    precondition(table.numberOfRows == 2)
    precondition(table.rect(ofRow: 0).height == 62)
    let editing = table.view(atColumn: 0, row: 1, makeIfNecessary: true) as! SidebarCell
    let field = editing.subviews.compactMap { $0 as? NSTextField }.first!
    precondition(editing.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
    precondition(actions.last == "Draft")
    host.rootView = sidebar(expanded: false)
    settle()
    host.rootView = sidebar(expanded: false, height: 60)
    settle()
    let cancel = table.view(atColumn: 0, row: 1, makeIfNecessary: true) as! SidebarCell
    let draft = cancel.subviews.compactMap { $0 as? NSTextField }.first!
    precondition(cancel.control(draft, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    precondition(actions.last == "cancel")
    print("Sidebar actions, hover, editing, cancel, expansion, collapse, identity, height and viewport reuse passed")
  }
}
