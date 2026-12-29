import SwiftUI
import AppKit

/// Run in separate processes with and without --legacy for Instruments.
/// Keep the content, scroll distance and frame pacing identical.
@main @MainActor struct HoverProfile {
  final class Window: NSWindow {
    override var isKeyWindow: Bool { true }
  }

  static var bodies = 0
  static var transitions = 0
  static var requests = 0
  static var presentation: [Double] = []
  static var acquired: [Int: Double] = [:]

  struct Row: View {
    let id: Int
    let legacy: Bool
    @State private var hovered = false
    func setHovered(_ inside: Bool) {
      requests += 1
      if hovered != inside {
        acquired[id] = inside ? CACurrentMediaTime() : nil
        transitions += 1
        hovered = inside
      }
    }

    var body: some View {
      let _ = Self.record(id, hovered)
      let label = Text("Item \(id)").frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: CGFloat(28 + id % 8))
        .background(Color.primary.opacity(hovered ? 0.05 : 0))
      if legacy {
        label.onHover(perform: setHovered)
      } else {
        label.haruHover(id: id, setHovered)
      }
    }

    static func record(_ id: Int, _ hovered: Bool) {
      bodies += 1
      if hovered, let start = acquired.removeValue(forKey: id) {
        presentation.append((CACurrentMediaTime() - start) * 1000)
      }
    }
  }

  static func scrollView(_ view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView { return scroll }
    for child in view.subviews {
      if let match = scrollView(child) { return match }
    }
    return nil
  }

  static func main() {
    _ = NSApplication.shared
    let legacy = CommandLine.arguments.contains("--legacy")
    let window = Window(contentRect: .init(x: 0, y: 0, width: 600, height: 650),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let scope = HoverScope()
    let content = ScrollView {
      LazyVStack(spacing: 0) {
        ForEach(0..<10000, id: \.self) { Row(id: $0, legacy: legacy) }
      }
    }.environment(\.haruHoverScope, scope).frame(width: 600, height: 650)
    let view = NSHostingView(rootView: content)
    window.contentView = view
    window.orderBack(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
    guard let scroll = scrollView(view) else { fatalError("Missing viewport") }
    var dispatch: [Double] = []
    for frame in 0..<480 {
      let deadline = Date().addingTimeInterval(1 / 120)
      if frame == 1 || frame == 240 {
        print("frame", frame, "row bodies", bodies, "callbacks", requests, "state writes", transitions)
        #if HARU_HOVER_PROFILE
        if frame == 240 && !legacy {
          precondition(WindowPointerRouter.measurements.count == 1 && scope.state.hoveredID != nil)
        }
        #endif
        bodies = 0
        requests = 0
        transitions = 0
      }
      if frame == 0 || frame >= 240 {
        let event = NSEvent.mouseEvent(with: .mouseMoved, location: .init(x: 100, y: 620 - frame * 11 % 600),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: frame, clickCount: 0, pressure: 0)!
        let start = CACurrentMediaTime()
        NSApp.sendEvent(event)
        dispatch.append((CACurrentMediaTime() - start) * 1000)
      }
      scroll.contentView.scroll(to: CGPoint(x: 0, y: frame * 12))
      RunLoop.main.run(until: deadline)
    }
    print("final row bodies", bodies, "callbacks", requests, "state writes", transitions)
    if !presentation.isEmpty {
      print("hovered body p95 ms", presentation.sorted()[presentation.count * 95 / 100])
    }
    print(legacy ? "legacy" : "movement", "p95 event ms", dispatch.sorted()[228], "offset", scroll.contentView.bounds.minY)
    #if HARU_HOVER_PROFILE
    let samples = WindowPointerRouter.measurements
    if !samples.isEmpty {
      let rank = samples.count * 95 / 100
      print("lookups", samples.count, "lookup p95 ms", samples.map(\.lookup).sorted()[rank],
        "max mounted", samples.map(\.mounted).max()!)
    }
    #endif
    window.close()
  }
}
