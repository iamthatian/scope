import Foundation
import SwiftUI

// The isolated geometry fixture links the renderer without the app theme.
enum HaruColors {
  static let statusBlocked = Color.red, statusDone = Color.green, statusNeutral = Color.gray
  static let statusActive = Color.orange, navProjects = Color.purple, navHabits = Color.green
  static let accent = Color.blue, onDarkSurface = Color.white
  static func domainAccent(for kind: Kind) -> Color { .blue }
}

enum Kind: String, Decodable, Sendable { case tasks, journal }
struct EntityRef {
  let domain: Kind
  let id: UUID
}

@main struct SpatialTests {
  @MainActor static func main() {
    var camera = GraphCamera()
    let pointer = CGPoint(x: 317, y: 124)
    camera.zoom(0.37, at: pointer)
    precondition(abs(camera.world(pointer).x - pointer.x) < 0.00001)
    precondition(abs(camera.world(pointer).y - pointer.y) < 0.00001)
    let sample = GraphSnapshot(
      nodes: ["a", "b", "c", "d"].map {
        .init(
          key: $0, id: $0, title: $0, state: $0 == "a" ? "completed" : "ready", domain: .tasks,
          revision: 1, x: 0, y: 0)
      },
      edges: [
        .init(source: "a", target: "b", kind: "blocks", context: nil, blocking: false, points: []),
        .init(source: "b", target: "c", kind: "related", context: nil, blocking: false, points: []),
        .init(source: "c", target: "b", kind: "related", context: nil, blocking: false, points: []),
      ], conflicts: [], width: 0, height: 0, cardWidth: 0, cardHeight: 0, ready: [], order: [],
      criticalPath: [], criticalMinutes: nil, truncated: false)
    let mixed = GraphLayout(
      sample, focus: "b", aspect: 1.6, isolated: false, hideCompleted: false, previous: [:],
      pins: [:])
    precondition(mixed.keys == ["a", "b", "c"] && mixed.edges.count == 2)
    precondition(mixed.edges[0].directed && !mixed.edges[1].directed)
    precondition(mixed.boxes["a"]!.maxX < mixed.boxes["b"]!.minX)
    let interaction = GraphInteraction()
    interaction.geometry = GraphGeometry(mixed)
    let a = mixed.boxes["a"]!
    let b = mixed.boxes["b"]!
    let center = CGPoint(x: a.midX, y: a.midY)
    let end = CGPoint(x: b.midX, y: b.midY)
    interaction.begin(center)
    interaction.finish(center) { _ in preconditionFailure("Click must not commit geometry") }
    interaction.begin(end, shift: true)
    interaction.finish(end, shift: true) { _ in preconditionFailure() }
    precondition(interaction.selection == ["a", "b"])
    interaction.begin(center)
    interaction.drag(CGPoint(x: a.midX + 28, y: a.midY + 50))
    precondition(interaction.layout.boxes["b"] == b.offsetBy(dx: 28, dy: 50))
    for (edge, path) in zip(interaction.layout.edges, interaction.geometry.routes) {
      let source = interaction.layout.boxes[edge.source]!
      let target = interaction.layout.boxes[edge.target]!
      precondition(path.sourceCenter == CGPoint(x: source.midX, y: source.midY))
      precondition(path.targetCenter == CGPoint(x: target.midX, y: target.midY))
    }
    precondition(interaction.pins.isEmpty)
    interaction.cancel()
    precondition(interaction.layout.boxes == mixed.boxes)
    interaction.begin(center, pan: true)
    interaction.drag(end)
    precondition(interaction.camera.offset != .zero && interaction.layout.boxes == mixed.boxes)
    interaction.cancel()
    let port = CGPoint(x: a.maxX, y: a.midY)
    interaction.hoverAt(port)
    interaction.begin(port)
    var connected = false
    interaction.finish(end) { event in
      if case .connect("a", "b", false, _) = event { connected = true }
    }
    precondition(connected && interaction.layout.boxes == mixed.boxes)
    interaction.hoverAt(nil)
    interaction.begin(center)
    interaction.finish(CGPoint(x: a.midX + 10, y: a.midY + 8)) { event in
      guard case .save = event else { preconditionFailure() }
    }
    precondition(interaction.pins["a"] == a.offsetBy(dx: 10, dy: 8).origin)
    precondition(interaction.pins["b"] == b.offsetBy(dx: 10, dy: 8).origin)
    let hidden = GraphLayout(
      sample, focus: "b", aspect: 1.6, isolated: false, hideCompleted: true, previous: mixed.boxes,
      pins: [:])
    precondition(hidden.hiddenPrerequisites == ["b"] && hidden.boxes["b"] == mixed.boxes["b"])
    let pinned = GraphLayout(
      sample, focus: nil, aspect: 1.6, isolated: true, hideCompleted: false, previous: mixed.boxes,
      pins: ["d": mixed.boxes["a"]!.origin])
    precondition(
      pinned.boxes["d"] == mixed.boxes["a"] && !pinned.boxes["a"]!.intersects(pinned.boxes["d"]!))
    let left = CGRect(x: -500, y: 0, width: 100, height: 38)
    let right = left.offsetBy(dx: 900, dy: 0)
    let route = GraphRoute(left, right)
    precondition(route.hit(CGPoint(x: 0, y: 19), scale: 1) && route.tip.x == right.minX)
    var obstacles = GraphGrid()
    obstacles.insert(CGRect(x: -50, y: 0, width: 100, height: 38))
    let detour = GraphRoute(left, right, obstacles: obstacles)
    precondition(route.controls != nil && detour.controls == nil)
    precondition(!detour.hit(CGPoint(x: 0, y: 19), scale: 1))
    for count in [25, 100, 500, 2000] {
      for shape in ["sparse", "hub", "dense", "disconnected"] {
        let nodes: [GraphSnapshot.Node] = (0..<count).map { i in
          .init(
            key: String(i), id: String(i), title: "Example task \(i)", state: "ready",
            domain: .tasks, revision: 1, x: 0, y: 0)
        }
        var edges: [GraphSnapshot.Edge] = []
        for i in 1..<count {
          if shape == "disconnected" && i % 4 == 0 { continue }
          for j in 1...min(i, shape == "dense" ? 6 : 1) {
            edges.append(
              .init(
                source: shape == "hub" ? "0" : String(i - j), target: String(i),
                kind: shape == "hub" ? "related" : "blocks", context: nil, blocking: false,
                points: []))
          }
        }
        let g = GraphSnapshot(
          nodes: nodes, edges: edges, conflicts: [], width: 0, height: 0, cardWidth: 0,
          cardHeight: 0, ready: [], order: [], criticalPath: [], criticalMinutes: nil,
          truncated: false)
        let start = Date()
        let layout = GraphTrace.measure("Layout") {
          GraphLayout(
            g, focus: "0", aspect: 1.5, isolated: true, hideCompleted: false, previous: [:],
            pins: [:])
        }
        var geometry = GraphGeometry(layout)
        let build = Date().timeIntervalSince(start)
        if count == 2000 && shape == "sparse" {
          let scene = GraphInteraction()
          scene.geometry = geometry
          precondition(layout.matchingKeys("").isEmpty)
          precondition(layout.matchingKeys("READY") == layout.keys)
          var scans = [Double]()
          var selections = [Double]()
          for i in 0..<100 {
            let query = "task " + String(1000 + i)
            let start = CACurrentMediaTime()
            let keys = layout.matchingKeys(query)
            let found = CACurrentMediaTime()
            scene.locate(keys[0])
            let end = CACurrentMediaTime()
            precondition(keys == [String(1000 + i)] && scene.selection == Set(keys))
            scans.append((found - start) * 1000)
            selections.append((end - found) * 1000)
          }
          for (name, times) in [("filter", scans.sorted()), ("locate", selections.sorted())] {
            print(count, name, "p50 / p95 ms", times[49], times[94])
          }
        }
        var grid = GraphGrid()
        for r in layout.boxes.values {
          precondition(!grid.intersects(r))
          grid.insert(r)
        }
        for e in edges where e.dependency {
          precondition(layout.boxes[e.source]!.maxX < layout.boxes[e.target]!.minX)
        }
        precondition(geometry.routes[0].hit(geometry.routes[0].tip, scale: 1))
        let origin = layout.boxes["0"]!.origin
        var times = [Double]()
        for step in 0..<101 {
          let t = Date()
          geometry.move(["0": origin], by: CGPoint(x: 0, y: step))
          if step > 0 { times.append(Date().timeIntervalSince(t) * 1000) }
        }
        let r = geometry.layout.boxes["0"]!
        let p = geometry.routes[0].path.boundingBoxOfPath
        precondition(p.intersects(r.insetBy(dx: -1, dy: -1)))
        print(count, shape, "build ms", build * 1000, "move geometry p95 ms", times.sorted()[94])
      }
    }
  }
}
