import AppKit
import SwiftUI

// Offscreen sidebar replay. Run each renderer in a fresh process with -O.
@main @MainActor struct SidebarBench {
  static func main() {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 216, height: 612),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    func sidebar(_ selected: Int) -> SidebarOutline {
      let items = (0..<500).map { i -> SidebarItem in
        let title = "Folder \(i)"
        #if BASELINE
        return SidebarItem("folder-\(i)", estimate: 32) {
          Button(action: {}) {
            HStack(spacing: 10) {
              Image(systemName: "folder").frame(width: 18).foregroundStyle(Color.orange)
              Text(title).lineLimit(1)
              Spacer(minLength: 0)
            }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
              .background(i == selected ? Color.primary.opacity(0.095) : .clear, in: .rect(cornerRadius: 8))
          }.buttonStyle(.plain)
        }
        #else
        return SidebarItem("folder-\(i)", title, icon: "folder", style: .note, tint: .orange, selected: i == selected) {}
        #endif
      }
      return SidebarOutline(items: items, spacing: 3)
    }
    let host = NSHostingView(rootView: sidebar(1))
    window.contentView = host
    func settle() {
      host.layoutSubtreeIfNeeded()
      host.displayIfNeeded()
      RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.015))
    }
    func outline(_ view: NSView) -> NSOutlineView? {
      if let table = view as? NSOutlineView { return table }
      return view.subviews.compactMap(outline).first
    }
    for _ in 0..<6 { settle() }
    let table = outline(host)!
    precondition(table.numberOfRows == 500)
    let bitmap = table.bitmapImageRepForCachingDisplay(in: table.visibleRect)!
    func replay(_ label: String, count: Int, action: (Int) -> Void) {
      var values = [Double]()
      for i in 0..<count {
        autoreleasepool {
          let t = CACurrentMediaTime()
          action(i)
          host.layoutSubtreeIfNeeded()
          host.displayIfNeeded()
          table.cacheDisplay(in: table.visibleRect, to: bitmap)
          CATransaction.flush()
          values.append(1000 * (CACurrentMediaTime() - t))
          if i == 0, let path = ProcessInfo.processInfo.environment["SNAPSHOT"] {
            try! bitmap.representation(using: .png, properties: [:])!.write(
              to: URL(fileURLWithPath: path + "-" + label + ".png"))
          }
          settle()
        }
      }
      values.sort()
      print(label, "median", values[count / 2], "p95", values[Int(ceil(Double(count)*0.95))-1])
    }
    replay("selection", count: 20) { i in host.rootView = sidebar((i + 2) % 16) }
    replay("scroll", count: 40) { i in
      table.scroll(NSPoint(x: 0, y: 140 * (i + 1)))
    }
    precondition(table.visibleRect.minY > 5000)
  }
}
