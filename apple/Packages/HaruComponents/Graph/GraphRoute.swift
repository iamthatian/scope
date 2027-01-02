import CoreGraphics
import Foundation

struct GraphRoute: @unchecked Sendable {
  // CGPath is frozen before publication. No mutable path crosses the worker boundary.
  let path: CGPath
  let bounds: CGRect
  let origin: CGPoint
  let tip: CGPoint
  let angle: CGFloat
  // Keep overview endpoints and the common single cubic with the route.
  // Moving a node replaces these values along with the hit-test path.
  let sourceCenter: CGPoint
  let targetCenter: CGPoint
  let controls: (CGPoint, CGPoint)?
  init(_ a: CGRect, _ b: CGRect, obstacles: GraphGrid? = nil) {
    sourceCenter = CGPoint(x: a.midX, y: a.midY)
    targetCenter = CGPoint(x: b.midX, y: b.midY)
    let curve = CGMutablePath()
    let dx = b.midX - a.midX
    let dy = b.midY - a.midY
    let sign: CGFloat = dx < 0 ? -1 : 1
    var start = CGPoint(x: sign > 0 ? a.maxX : a.minX, y: a.midY)
    var end = CGPoint(x: sign > 0 ? b.minX : b.maxX, y: b.midY)
    let control: CGPoint
    let first: CGPoint
    let gap = (end.x - start.x) * sign
    if gap > 18 {
      let t = sign * min(160, max(10, gap / 2))
      first = CGPoint(x: start.x + t, y: start.y)
      control = CGPoint(x: end.x - t, y: end.y)
      curve.move(to: start)
      curve.addCurve(to: end, control1: first, control2: control)
      if let obstacles, gap > 90,
        obstacles.intersects(curve.boundingBoxOfPath.insetBy(dx: 1, dy: -4))
      {
        // Find a free horizontal channel between ranks, rounding every turn.
        let left = start.x + sign * 16
        let right = end.x - sign * 16
        for i in 1...24 {
          let y = start.y + CGFloat(i % 2 == 1 ? 1 : -1) * CGFloat((i + 1) / 2) * 32
          let points = [
            start, CGPoint(x: left, y: start.y), CGPoint(x: left, y: y),
            CGPoint(x: right, y: y), CGPoint(x: right, y: end.y), end,
          ]
          let clear = (1...3).allSatisfy { j in
            let p = points[j]
            let q = points[j + 1]
            return !obstacles.intersects(
              CGRect(x: p.x, y: p.y, width: q.x - p.x, height: q.y - p.y)
                .standardized.insetBy(dx: -7, dy: -7))
          }
          if clear {
            let route = CGMutablePath()
            route.move(to: start)
            for j in 1...4 {
              route.addArc(tangent1End: points[j], tangent2End: points[j + 1], radius: 6)
            }
            route.addLine(to: end)
            controls = nil
            path = route.copy()!
            bounds = path.boundingBoxOfPath
            angle = sign > 0 ? 0 : .pi
            origin = start
            tip = end
            return
          }
        }
      }
    } else {
      let direction: CGFloat = dy < 0 ? -1 : 1
      start = CGPoint(x: a.midX, y: direction > 0 ? a.maxY : a.minY)
      end = CGPoint(x: b.midX, y: direction > 0 ? b.minY : b.maxY)
      let t = direction * min(96, max(10, abs(end.y - start.y) / 2))
      control = CGPoint(x: end.x, y: end.y - t)
      curve.move(to: start)
      first = CGPoint(x: start.x, y: start.y + t)
      curve.addCurve(to: end, control1: first, control2: control)
    }
    controls = (first, control)
    origin = start
    path = curve.copy()!
    bounds = path.boundingBoxOfPath
    tip = end
    angle = atan2(end.y - control.y, end.x - control.x)
  }
  func hit(_ p: CGPoint, scale: CGFloat) -> Bool {
    let radius = 6 / scale
    return bounds.insetBy(dx: -radius, dy: -radius).contains(p)
      && path.copy(strokingWithWidth: radius * 2, lineCap: .round, lineJoin: .round, miterLimit: 1)
        .contains(p)
  }
}

struct GraphGeometry: Sendable {
  var layout: GraphLayout
  var routes: [GraphRoute]
  init(_ layout: GraphLayout) {
    self.layout = layout
    routes = GraphTrace.measure("Routes") {
      var grid = GraphGrid()
      for box in layout.boxes.values { grid.insert(box) }
      return layout.edges.map {
        GraphRoute(layout.boxes[$0.source]!, layout.boxes[$0.target]!, obstacles: grid)
      }
    }
  }
  mutating func move(_ origins: [String: CGPoint], by delta: CGPoint) {
    var changed = Set<Int>()
    for (key, p) in origins {
      layout.boxes[key]?.origin = CGPoint(x: p.x + delta.x, y: p.y + delta.y)
      changed.formUnion(layout.incident[key] ?? [])
    }
    for i in changed {
      let e = layout.edges[i]
      routes[i] = GraphRoute(layout.boxes[e.source]!, layout.boxes[e.target]!)
    }
  }
}
