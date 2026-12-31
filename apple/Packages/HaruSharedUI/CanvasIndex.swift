import SwiftUI

// Immutable, packed R-tree. Sort each level into vertical strips, then pack
// adjacent entries by y. Large connectors occupy one slot regardless of span.
final class CanvasIndex {
  private struct Entry {
    let left, top, right, bottom: CGFloat
    let index: Int

    init(_ rect: CGRect, _ index: Int) {
      left = rect.minX
      top = rect.minY
      right = rect.maxX
      bottom = rect.maxY
      self.index = index
    }

    func overlaps(_ other: Entry) -> Bool {
      right >= other.left && left <= other.right && bottom >= other.top && top <= other.bottom
    }
  }

  private static let capacity = 8
  private let levels: [[Entry]]

  init(_ rects: [CGRect]) {
    var level = rects.indices.compactMap { rects[$0].isNull ? nil : Entry(rects[$0], $0) }
    var packed = [[Entry]]()
    let fanout = Self.capacity
    while level.count > fanout {
      let pages = (level.count + fanout - 1) / fanout
      let strip = Int(ceil(sqrt(Double(pages)))) * fanout
      level.sort { $0.left + $0.right < $1.left + $1.right }
      for start in stride(from: 0, to: level.count, by: strip) {
        level[start..<min(start + strip, level.count)].sort { $0.top + $0.bottom < $1.top + $1.bottom }
      }
      var parents = [Entry]()
      for start in stride(from: 0, to: level.count, by: fanout) {
        var bounds = CGRect.null
        for item in level[start..<min(start + fanout, level.count)] {
          bounds = bounds.union(CGRect(x: item.left, y: item.top,
            width: item.right - item.left, height: item.bottom - item.top))
        }
        parents.append(Entry(bounds, start))
      }
      packed.append(level)
      level = parents
    }
    packed.append(level)
    levels = packed
  }

  func query(_ rect: CGRect) -> [Int] {
    guard !rect.isNull else { return [] }
    var hits = [Int]()
    collect(Entry(rect, 0), level: levels.count - 1, start: 0, into: &hits)
    hits.sort()
    return hits
  }

  private func collect(_ query: Entry, level: Int, start: Int, into hits: inout [Int]) {
    let entries = levels[level]
    for i in start..<min(start + Self.capacity, entries.count) {
      let item = entries[i]
      guard item.overlaps(query) else { continue }
      if level == 0 { hits.append(item.index) }
      else { collect(query, level: level - 1, start: item.index, into: &hits) }
    }
  }
}

extension GraphSnapshot {
  func placement(_ node: Node) -> CanvasBox {
    CanvasBox(rect: CGRect(
      x: node.x, y: node.y, width: node.objectWidth ?? cardWidth,
      height: node.objectHeight ?? cardHeight),
      scale: node.scale ?? 1, angle: node.rotation ?? 0)
  }

  func box(_ node: Node) -> CGRect { placement(node).bounds }

  func hit(_ node: Node, at point: CGPoint, zoom: CGFloat) -> Bool {
    let box = placement(node)
    let p = box.local(point)
    guard let path = node.stroke else { return box.rect.contains(p) }
    let width = (node.weight ?? 3) + 10 / (zoom * box.scale)
    return path.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
      .contains(CGPoint(x: p.x-node.x, y: p.y-node.y))
  }
}

final class CanvasGeometry {
  let nodes: CanvasIndex
  let edges: CanvasIndex
  let byKey: [String: Int]
  private var incident = [String: [Int]]()
  init(_ scene: GraphSnapshot) {
    nodes = CanvasIndex(scene.nodes.map(scene.box))
    byKey = Dictionary(uniqueKeysWithValues: scene.nodes.enumerated().map { ($1.key, $0) })
    edges = CanvasIndex(
      scene.edges.map { edge in
        var rect = CGRect.null
        for p in edge.points where p.count == 2 {
          rect = rect.union(CGRect(x: p[0], y: p[1], width: 0.01, height: 0.01))
        }
        return rect.isNull ? .zero : rect.insetBy(dx: -18, dy: -18)
      })
    for (i,edge) in scene.edges.enumerated() {
      incident[edge.source, default: []].append(i)
      incident[edge.target, default: []].append(i)
    }
  }

  // The committed R-trees remain valid while a drag is in progress. Include
  // moving objects even if they entered the viewport from outside the query.
  func visible(_ graph: GraphSnapshot, in rect: CGRect, motion: BoardMotion?, all: Bool = false)
    -> ([GraphSnapshot.Node], [GraphSnapshot.Edge]) {
    let keys = all ? Array(graph.nodes.indices) : nodes.query(rect)
    let lines = edges.query(rect)
    guard let motion else { return (keys.map { graph.nodes[$0] }, lines.map { graph.edges[$0] }) }
    var objectIDs = Set(keys)
    var edgeIDs = Set(lines)
    for key in motion.keys {
      if let id = byKey[key] { objectIDs.insert(id) }
      edgeIDs.formUnion(incident[key] ?? [])
    }
    let objects = objectIDs.sorted().map { motion.apply(graph.nodes[$0], in: graph) }
    let links = edgeIDs.sorted().map { id -> GraphSnapshot.Edge in
      let edge = graph.edges[id]
      guard motion.keys.contains(edge.source) || motion.keys.contains(edge.target),
            let a = byKey[edge.source], let b = byKey[edge.target] else { return edge }
      let start = motion.apply(graph.nodes[a], in: graph), end = motion.apply(graph.nodes[b], in: graph)
      return .init(source: edge.source, target: edge.target, kind: edge.kind,
        context: edge.context, blocking: edge.blocking,
        points: BoardMotion.route(graph.placement(start), graph.placement(end)))
    }
    return (objects, links)
  }
}

struct BoardMotion {
  let keys: Set<String>
  let dx, dy: CGFloat

  var delta: CanvasDelta?
  var guideX, guideY: CGFloat?

  func apply(_ node: GraphSnapshot.Node, in graph: GraphSnapshot) -> GraphSnapshot.Node {
    guard keys.contains(node.key) else { return node }
    var copy = node
    if let delta {
      let next = graph.placement(node).applying(delta)
      copy.x = next.rect.minX
      copy.y = next.rect.minY
      copy.scale = next.scale
      copy.rotation = next.angle
    }
    copy.x += dx
    copy.y += dy
    return copy
  }

  static func route(_ a: CanvasBox, _ b: CanvasBox) -> [[CGFloat]] {
    let from = a.exitFraction(toward: b.center), to = b.exitFraction(toward: a.center)
    guard from + to < 1 else { return [] }
    let dx = b.center.x - a.center.x, dy = b.center.y - a.center.y
    return [[a.center.x + dx*from, a.center.y + dy*from],
            [b.center.x - dx*to, b.center.y - dy*to]]
  }
}

final class CanvasGeometryCache: ObservableObject {
  private var cached: (UUID, CanvasGeometry)?
  func resolve(_ scene: GraphSnapshot) -> CanvasGeometry {
    if let cached, cached.0 == scene.sceneID { return cached.1 }
    let value = CanvasGeometry(scene)
    cached = (scene.sceneID, value)
    return value
  }
}

struct CanvasTool {
  enum Mode { case ink, marquee, erase }
  let mode: Mode
  let color: Color
  let weight: CGFloat
  let finish: ([CGPoint], Set<String>, [CGFloat]?) -> Void
}

struct CanvasInput: View {
  let tool: CanvasTool
  let offset: CGPoint
  let zoom: CGFloat
  let scene: GraphSnapshot
  let geometry: CanvasGeometry
  @GraphState private var points: [CGPoint] = []
  @GestureState private var drawing = false

  var body: some View {
    #if os(iOS)
    if tool.mode == .ink { PencilInput(tool: tool, zoom: zoom, offset: offset) }
    else { pointerInput }
    #else
    pointerInput
    #endif
  }
  private var pointerInput: some View {
    Canvas { context, _ in
      guard let first = points.first, let last = points.last else { return }
      if tool.mode == .marquee {
        let path = Path(
          CGRect(
            x: first.x, y: first.y, width: last.x - first.x,
            height: last.y - first.y
          ).standardized)
        context.fill(path, with: .color(.accentColor.opacity(0.1)))
        context.stroke(path, with: .color(.accentColor), style: StrokeStyle(dash: [4, 3]))
      } else {
        var path = Path()
        path.addLines(points)
        context.stroke(
          path, with: .color(tool.mode == .erase ? HaruColors.destructive.opacity(0.4) : tool.color),
          style: StrokeStyle(
            lineWidth: tool.mode == .erase ? 20 : tool.weight * zoom,
            lineCap: .round, lineJoin: .round))
      }
    }
    .contentShape(Rectangle())
    .gesture(
      DragGesture(minimumDistance: 0).updating($drawing) { _, value, _ in value = true }
        .onChanged { event in
          if let last = points.last,
            hypot(event.location.x - last.x, event.location.y - last.y) < 0.7
          {
            return
          }
          if points.count < 32767 { points.append(event.location) }
        }.onEnded { event in
          let world = (points + [event.location]).map {
            CGPoint(
              x: min(100000, max(0, ($0.x - offset.x) / zoom)),
              y: min(100000, max(0, ($0.y - offset.y) / zoom)))
          }
          points = []
          guard let first = world.first, let last = world.last else { return }
          var hits = Set<String>()
          if tool.mode == .marquee {
            let rect = CGRect(
              x: first.x, y: first.y, width: last.x - first.x,
              height: last.y - first.y
            ).standardized.insetBy(dx: -0.5, dy: -0.5)
            hits = Set(geometry.nodes.query(rect).compactMap {
              let node = scene.nodes[$0]
              return scene.placement(node).intersects(rect) ? node.key : nil
            })
          } else if tool.mode == .erase {
            let radius = 10 / zoom
            var previous = first
            for end in world {
              let dx = end.x - previous.x
              let dy = end.y - previous.y
              let steps = max(1, Int(ceil(hypot(dx, dy) / radius)))
              for step in 1...steps {
                let fraction = CGFloat(step) / CGFloat(steps)
                let point = CGPoint(x: previous.x + fraction * dx, y: previous.y + fraction * dy)
                let rect = CGRect(origin: point, size: .zero).insetBy(dx: -radius, dy: -radius)
                for i in geometry.nodes.query(rect) {
                  let node = scene.nodes[i]
                  if let path = node.stroke, !hits.contains(node.key) {
                    let box = scene.placement(node)
                    let p = box.local(point)
                    let local = CGPoint(x: p.x - node.x, y: p.y - node.y)
                    if path.strokedPath(
                      StrokeStyle(
                        lineWidth: radius * 2 / box.scale + (node.weight ?? 3),
                        lineCap: .round, lineJoin: .round)
                    ).contains(local) {
                      hits.insert(node.key)
                    }
                  }
                }
              }
              previous = end
            }
          }
          tool.finish(world, hits, nil)
        }
    )
    .onChange(of: drawing) { if !drawing { points = [] } }
  }
}

extension GraphSnapshot.Node {
  var stroke: Path? {
    guard let ink else { return nil }
    var path = Path()
    path.addLines(ink.map { CGPoint(x: $0[0], y: $0[1]) })
    return path
  }
}

// The stored pressure is a normalized sample, independent of selected pen width.
enum InkDynamics {
  static func normalized(_ force: CGFloat, maximum: CGFloat) -> CGFloat? {
    guard maximum.isFinite, force.isFinite, maximum > 0 else { return nil }
    return min(1,max(0,force / maximum))
  }
  static func width(_ base: CGFloat, _ pressure: [CGFloat]?, _ i: Int) -> CGFloat {
    guard let pressure, i >= 0, i + 1 < pressure.count else { return base }
    return base * (0.2 + 0.4 * (pressure[i] + pressure[i+1]))
  }
}

#if os(iOS)
import UIKit

private final class PencilSurface: UIView {
  var finish: (([CGPoint], [CGFloat]?) -> Void)?
  var tint = UIColor.label
  var weight: CGFloat = 3
  private weak var active: UITouch?
  private var samples = [CGPoint]()
  private var pressure: [CGFloat]?

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    isMultipleTouchEnabled = true
    backgroundColor = .clear
  }
  required init?(coder: NSCoder) { nil }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    let pencil = touches.first { $0.type == .pencil }
    guard active == nil || (pencil != nil && active?.type != .pencil),
          let touch = pencil ?? touches.first else { return }
    reset()
    active = touch
    if touch.type == .pencil && touch.maximumPossibleForce > 0 { pressure = [] }
    append(touch)
  }

  private func append(_ touch: UITouch) {
    let point = touch.preciseLocation(in: self)
    guard samples.count < 32768 else { return }
    if let p = samples.last, hypot(point.x-p.x,point.y-p.y) < 0.35 { return }
    samples.append(point)
    pressure?.append(InkDynamics.normalized(touch.force,maximum:touch.maximumPossibleForce) ?? 1)
    setNeedsDisplay()
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let active, touches.contains(active) else { return }
    for touch in event?.coalescedTouches(for:active) ?? [active] { append(touch) }
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    guard let active, touches.contains(active) else { return }
    append(active)
    if samples.count == 1 { samples.append(samples[0]); pressure = nil }
    finish?(samples,pressure)
    reset()
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    if let active, touches.contains(active) { reset() }
  }
  private func reset() {
    active = nil
    samples.removeAll(keepingCapacity: true)
    pressure = nil
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    guard let ctx = UIGraphicsGetCurrentContext() else { return }
    ctx.setStrokeColor(tint.cgColor)
    ctx.setLineCap(.round)
    for i in samples.indices.dropFirst() {
      ctx.setLineWidth(InkDynamics.width(weight,pressure,i-1))
      ctx.move(to:samples[i-1])
      ctx.addLine(to:samples[i])
      ctx.strokePath()
    }
  }
}

private struct PencilInput: UIViewRepresentable {
  let tool: CanvasTool
  let zoom: CGFloat
  let offset: CGPoint
  func makeUIView(context: Context) -> PencilSurface { PencilSurface(frame:.zero) }
  func updateUIView(_ view: PencilSurface, context: Context) {
    view.tint = UIColor(tool.color).resolvedColor(with: view.traitCollection)
    view.weight = tool.weight*zoom
    view.finish = { samples, pressure in
      let world = samples.map {
        CGPoint(x:min(100000,max(0,($0.x-offset.x)/zoom)), y:min(100000,max(0,($0.y-offset.y)/zoom)))
      }
      tool.finish(world,[],pressure)
    }
  }
}
#endif
