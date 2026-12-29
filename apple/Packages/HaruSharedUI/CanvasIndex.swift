import SwiftUI

#if canImport(HaruScene)
  import HaruScene
#endif

// The arrays and R-tree have identical lifetimes. Indices are in draw order.
final class CanvasIndex {
  private let rects: [CGRect]
  #if canImport(HaruScene)
    private let tree: OpaquePointer?
    deinit { haru_index_destroy(tree) }
  #endif
  init(_ rects: [CGRect]) {
    self.rects = rects
    #if canImport(HaruScene)
      let entries = rects.map {
        HaruBounds(x: $0.minX, y: $0.minY, right: $0.maxX, bottom: $0.maxY)
      }
      tree = haru_index_create(entries, entries.count)
    #endif
  }
  func query(_ rect: CGRect) -> [Int] {
    #if canImport(HaruScene)
      if let tree {
        let bounds = HaruBounds(x: rect.minX, y: rect.minY, right: rect.maxX, bottom: rect.maxY)
        var indices = [UInt32](repeating: 0, count: min(128, rects.count))
        let count = haru_index_query(tree, bounds, &indices, indices.count)
        if count > indices.count {
          indices = [UInt32](repeating: 0, count: count)
          haru_index_query(tree, bounds, &indices, count)
        }
        return indices.prefix(count).map(Int.init).sorted()
      }
    #endif
    return rects.indices.filter { rects[$0].intersects(rect) }
  }
}

extension GraphSnapshot {
  func box(_ node: Node) -> CGRect {
    CGRect(
      x: node.x, y: node.y, width: node.objectWidth ?? cardWidth,
      height: node.objectHeight ?? cardHeight)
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
    let objects = objectIDs.sorted().map { motion.apply(graph.nodes[$0]) }
    let links = edgeIDs.sorted().map { id -> GraphSnapshot.Edge in
      let edge = graph.edges[id]
      guard motion.keys.contains(edge.source) || motion.keys.contains(edge.target),
            let a = byKey[edge.source], let b = byKey[edge.target] else { return edge }
      let start = motion.apply(graph.nodes[a]), end = motion.apply(graph.nodes[b])
      return .init(source: edge.source, target: edge.target, kind: edge.kind,
        context: edge.context, blocking: edge.blocking,
        points: BoardMotion.route(start.x,start.y,end.x,end.y))
    }
    return (objects, links)
  }
}

struct BoardMotion {
  let keys: Set<String>
  let dx, dy: CGFloat

  func apply(_ node: GraphSnapshot.Node) -> GraphSnapshot.Node {
    guard keys.contains(node.key) else { return node }
    var copy = node
    copy.x += dx
    copy.y += dy
    return copy
  }

  static func route(_ x: CGFloat, _ y: CGFloat, _ toX: CGFloat, _ toY: CGFloat) -> [[CGFloat]] {
    let dx = toX - x, dy = toY - y
    let distance = max(abs(dx)/110,abs(dy)/77)
    guard distance > 2 else { return [] }
    return [[x+110+dx/distance,y+77+dy/distance],[toX+110-dx/distance,toY+77-dy/distance]]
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
            hits = Set(geometry.nodes.query(rect).map { scene.nodes[$0].key })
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
                    let local = CGPoint(x: point.x - node.x, y: point.y - node.y)
                    if path.strokedPath(
                      StrokeStyle(
                        lineWidth: radius * 2 + (node.weight ?? 3),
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
