import SwiftUI

typealias GraphState<T> = SwiftUI.State<T>
enum Kind: String, Decodable, Sendable { case tasks, journal }
struct EntityRef {
  let domain: Kind
  let id: UUID
}

// Exercises the production canvas and event controller with no library or database.
@main struct GraphFrames {
  @MainActor static func main() {
    _ = NSApplication.shared
    let scene = GraphInteraction()
    let frame = CGRect(x: 0, y: 0, width: 1000, height: 640)
    scene.size = frame.size
    let window = NSWindow(
      contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    let host = NSHostingView(
      rootView: GraphCanvas(scene: scene, tint: .green, minimap: false, action: { _ in })
        .background(Color(nsColor: .windowBackgroundColor)))
    window.contentView = host
    window.orderFrontRegardless()
    for count in [25, 100, 500, 2000] {
      let names = [
        "Implement sync engine", "Resolve conflicts", "Integration tests", "Prepare migration",
        "Publish release", "Update documentation", "Review privacy settings",
      ]
      let nodes: [GraphSnapshot.Node] = (0..<count).map { i in
        .init(
          key: String(i), id: String(i), title: names[i % names.count],
          state: i % 4 == 0 ? "inProgress" : "ready",
          domain: .tasks, revision: 1, x: 0, y: 0)
      }
      let edges: [GraphSnapshot.Edge] = (1..<count).compactMap { i in
        if i % 5 == 0 { return nil }
        return .init(
          source: String(i - (i % 5 == 3 ? 2 : 1)), target: String(i), kind: "blocks", context: nil,
          blocking: false, points: [])
      }
      let graph = GraphSnapshot(
        nodes: nodes, edges: edges, conflicts: [], width: 0, height: 0, cardWidth: 0,
        cardHeight: 0, ready: [], order: [], criticalPath: [], criticalMinutes: nil,
        truncated: false)
      scene.geometry = GraphTrace.measure("Layout") {
        GraphGeometry(
          GraphLayout(
            graph, focus: nil, aspect: 1.6, isolated: false, hideCompleted: false, previous: [:],
            pins: [:]))
      }
      scene.locate("1")
      let before = scene.layout.boxes["1"]!
      let p = scene.midpoint
      scene.begin(p)
      for i in 0..<65 {
        let point = CGPoint(x: p.x + CGFloat(i), y: p.y + sin(Double(i) / 10) * 50)
        scene.drag(point)
        if i == 64 { scene.finish(point, action: { _ in }) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.012))
      }
      precondition(
        abs(scene.layout.boxes["1"]!.minX - before.minX - 64 / scene.camera.scale) < 0.001
          && scene.pins["1"] != nil)
      scene.begin(p, pan: true)
      for i in 0..<45 {
        scene.drag(CGPoint(x: p.x + CGFloat(i), y: p.y))
        RunLoop.main.run(until: Date().addingTimeInterval(0.012))
      }
      scene.cancel()
      scene.fit()
      RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      GraphTrace.measure("Teardown") { scene.geometry = GraphGeometry(GraphLayout()) }
    }
    window.orderOut(nil)
  }
}
