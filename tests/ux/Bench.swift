import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@main struct Bench {
  @MainActor static func main() throws {
    guard let root = ProcessInfo.processInfo.environment["HARU_TEST_DIR"],
      root.hasPrefix("/tmp/haru-bench.")
    else { fatalError("Use scripts/bench.sh") }
    #if os(iOS)
      let start = CACurrentMediaTime()
    #endif
    let w = AppModel()
    precondition(w.ready)
    let count = UXWorkload.count
    switch CommandLine.arguments[1] {
    case "seed":
      try UXWorkload.seed()
    case "start":
      precondition(w.items.count == count && !w.visible.isEmpty)
      #if os(macOS)
        print("ready")
        fflush(stdout)
        if CommandLine.arguments.contains("--layout") {
          _ = NSApplication.shared
          #if TASKS
          let host = taskDesktop(w)
          #else
          let host = NSHostingView(rootView: Root(w: w))
          #endif
          host.frame = NSRect(x: 0, y: 0, width: Product.width, height: 730)
          host.layoutSubtreeIfNeeded()
          precondition(!host.subviews.isEmpty || host.fittingSize.width > 0)
          print("layout")
          fflush(stdout)
        }
      #else
        print(
          String(format: "Local model + first list %.2f ms", 1000 * (CACurrentMediaTime() - start)))
      #endif
    default:
      try UXWorkload.run(w) { print($0) }
    }
  }
}
