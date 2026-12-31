// Opt-in foreground test. Events are local to this process.
import SwiftUI

@MainActor final class Counts {
  var commits = [CanvasDelta]()
  var previews = 0
}
struct Surface: View {
  let counts: Counts
  @State var delta: CanvasDelta?
  var body: some View {
    Color.white.frame(width: 480, height: 360)
      .overlay {
        CanvasHandles(
          camera: .init(origin: .zero, zoom: 1),
          boxes: [CanvasBox(rect: CGRect(x: 140, y: 130, width: 200, height: 100))],
          snap: true, preview: $delta
        ) { counts.commits.append($0) }
      }.onChange(of: delta) { if delta != nil { counts.previews += 1 } }
  }
}
@main struct Probe {
  @MainActor static func main() {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    let counts = Counts()
    let window = NSWindow(
      contentRect: CGRect(x: 20, y: 20, width: 480, height: 360), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.title = "Canvas gesture check"
    window.contentView = NSHostingView(rootView: Surface(counts: counts))
    app.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
      @MainActor func tick() { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
      tick()
      @MainActor func send(_ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
        let event = NSEvent.mouseEvent(
          with: type, location: CGPoint(x: x, y: 360 - y),
          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: window.windowNumber,
          context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        app.postEvent(event, atStart: false)
        while let posted = app.nextEvent(
          matching: .any, until: .distantPast, inMode: .default, dequeue: true)
        {
          app.sendEvent(posted)
        }
        tick()
      }
      send(.leftMouseDown, 348, 238)
      send(.leftMouseDragged, 375, 252)
      send(.leftMouseDragged, 402, 267)
      precondition(counts.commits.isEmpty)
      send(.leftMouseUp, 402, 267)
      send(.leftMouseDown, 240, 94)
      send(.leftMouseDragged, 299, 121)
      send(.leftMouseDragged, 326, 180)
      precondition(counts.commits.count == 1)
      send(.leftMouseUp, 326, 180)
      window.orderOut(nil)
      guard counts.commits.count == 2, counts.commits.first?.factor == 1.5,
        counts.commits.last?.angle == .pi / 2, counts.previews >= 2
      else { exit(1) }
      print("PASS resize and rotation handles with one commit per drag")
      exit(0)
    }
    app.run()
  }
}
