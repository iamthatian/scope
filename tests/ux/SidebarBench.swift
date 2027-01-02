import AppKit

// Offscreen native AppKit sidebar replay. Run in a fresh process with -O.
@main @MainActor struct SidebarBench {
  static func main() {
    NSApplication.shared.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 216, height: 612),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    func makeItems(_ selected: Int) -> [SidebarItem] {
      (0..<500).map { i in
        SidebarItem("folder-\(i)", "Folder \(i)", icon: "folder", style: .note, tint: .systemOrange, selected: i == selected) {}
      }
    }
    let host = SidebarOutline(items: makeItems(1), spacing: 3)
    host.frame = CGRect(x: 0, y: 0, width: 216, height: 612)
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
      print(label, "median", values[count / 2], "p95", values[Int(ceil(Double(count) * 0.95)) - 1])
    }
    host.resetBenchCounters()
    replay("selection", count: 20) { i in
      host.updateSelection(["folder-\((i + 2) % 16)"])
    }
    precondition(host.reloadCount == 0, "Selection change triggered \(host.reloadCount) full sidebar reloads")
    precondition(host.reconfiguredRowCount <= 40, "Expected at most 2 cells per selection change, got \(host.reconfiguredRowCount)")
    replay("scroll", count: 40) { i in
      table.scroll(NSPoint(x: 0, y: 140 * (i + 1)))
    }
    precondition(table.visibleRect.minY > 5000)
    print("PASS SidebarBench (reloads=\(host.reloadCount), reconfigured=\(host.reconfiguredRowCount))")
  }
}
