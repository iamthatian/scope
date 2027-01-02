import CoreGraphics
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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
        level[start..<min(start + strip, level.count)].sort {
          $0.top + $0.bottom < $1.top + $1.bottom
        }
      }
      var parents = [Entry]()
      for start in stride(from: 0, to: level.count, by: fanout) {
        var bounds = CGRect.null
        for item in level[start..<min(start + fanout, level.count)] {
          bounds = bounds.union(
            CGRect(
              x: item.left, y: item.top,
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
      if level == 0 {
        hits.append(item.index)
      } else {
        collect(query, level: level - 1, start: item.index, into: &hits)
      }
    }
  }
}

extension GraphSnapshot {
  func placement(_ node: Node) -> CanvasBox {
    CanvasBox(
      rect: CGRect(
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
    return path.copy(
      strokingWithWidth: width, lineCap: .round, lineJoin: .round, miterLimit: 1
    ).contains(CGPoint(x: p.x - node.x, y: p.y - node.y))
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
    for (i, edge) in scene.edges.enumerated() {
      incident[edge.source, default: []].append(i)
      incident[edge.target, default: []].append(i)
    }
  }

  // The committed R-trees remain valid while a drag is in progress. Include
  // moving objects even if they entered the viewport from outside the query.
  func visible(_ graph: GraphSnapshot, in rect: CGRect, motion: BoardMotion?, all: Bool = false)
    -> ([GraphSnapshot.Node], [GraphSnapshot.Edge])
  {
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
        let a = byKey[edge.source], let b = byKey[edge.target]
      else { return edge }
      let start = motion.apply(graph.nodes[a], in: graph)
      let end = motion.apply(graph.nodes[b], in: graph)
      return .init(
        source: edge.source, target: edge.target, kind: edge.kind,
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
    return [
      [a.center.x + dx * from, a.center.y + dy * from],
      [b.center.x - dx * to, b.center.y - dy * to],
    ]
  }
}

final class CanvasGeometryCache {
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
  let color: ChartColor
  let weight: CGFloat
  let finish: ([CGPoint], Set<String>, [CGFloat]?) -> Void
}

extension GraphSnapshot.Node {
  var stroke: CGPath? {
    guard let ink, !ink.isEmpty else { return nil }
    let path = CGMutablePath()
    let pts = ink.compactMap { pair -> CGPoint? in
      guard pair.count == 2 else { return nil }
      return CGPoint(x: pair[0], y: pair[1])
    }
    guard !pts.isEmpty else { return nil }
    path.addLines(between: pts)
    return path.copy()
  }
}

// The stored pressure is a normalized sample, independent of selected pen width.
enum InkDynamics {
  static func normalized(_ force: CGFloat, maximum: CGFloat) -> CGFloat? {
    guard maximum.isFinite, force.isFinite, maximum > 0 else { return nil }
    return min(1, max(0, force / maximum))
  }
  static func width(_ base: CGFloat, _ pressure: [CGFloat]?, _ i: Int) -> CGFloat {
    guard let pressure, i >= 0, i + 1 < pressure.count else { return base }
    return base * (0.2 + 0.4 * (pressure[i] + pressure[i + 1]))
  }
}

final class CanvasInput: ChartSurface {
  var tool: CanvasTool
  var offset: CGPoint
  var zoom: CGFloat
  var scene: GraphSnapshot
  var geometry: CanvasGeometry

  private var points: [CGPoint] = []
  #if os(iOS)
  private weak var activeTouch: UITouch?
  private var pressure: [CGFloat]?
  #endif

  init(
    tool: CanvasTool, offset: CGPoint, zoom: CGFloat, scene: GraphSnapshot,
    geometry: CanvasGeometry
  ) {
    self.tool = tool
    self.offset = offset
    self.zoom = zoom
    self.scene = scene
    self.geometry = geometry
    super.init(frame: .zero)
    #if os(iOS)
      isOpaque = false
      backgroundColor = .clear
      isMultipleTouchEnabled = true
    #endif
  }

  required init?(coder: NSCoder) { nil }

  func update(
    tool: CanvasTool, offset: CGPoint, zoom: CGFloat, scene: GraphSnapshot,
    geometry: CanvasGeometry
  ) {
    self.tool = tool
    self.offset = offset
    self.zoom = zoom
    self.scene = scene
    self.geometry = geometry
    redraw()
  }

  private func redraw() {
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
  }

  private func finishPointerStroke(finalPoint: CGPoint?, pressureSamples: [CGFloat]? = nil) {
    let raw = finalPoint.map { points + [$0] } ?? points
    points.removeAll(keepingCapacity: true)
    #if os(iOS)
      activeTouch = nil
      pressure = nil
    #endif
    redraw()
    let world = raw.map {
      CGPoint(
        x: min(100000, max(0, ($0.x - offset.x) / zoom)),
        y: min(100000, max(0, ($0.y - offset.y) / zoom)))
    }
    guard let first = world.first, let last = world.last else { return }
    var hits = Set<String>()
    if tool.mode == .marquee {
      let rect = CGRect(
        x: first.x, y: first.y, width: last.x - first.x,
        height: last.y - first.y
      ).standardized.insetBy(dx: -0.5, dy: -0.5)
      hits = Set(
        geometry.nodes.query(rect).compactMap {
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
              let strokeWidth = radius * 2 / box.scale + (node.weight ?? 3)
              if path.copy(
                strokingWithWidth: strokeWidth, lineCap: .round, lineJoin: .round, miterLimit: 1
              ).contains(local) {
                hits.insert(node.key)
              }
            }
          }
        }
        previous = end
      }
    }
    tool.finish(world, hits, pressureSamples)
  }

  private func drawStroke(in context: CGContext) {
    guard let first = points.first, let last = points.last else { return }
    if tool.mode == .marquee {
      let rect = CGRect(
        x: first.x, y: first.y, width: last.x - first.x, height: last.y - first.y
      ).standardized
      context.setFillColor(HaruColors.accent.withAlphaComponent(0.1).cgColor)
      context.fill(rect)
      context.setStrokeColor(HaruColors.accent.cgColor)
      context.setLineWidth(1)
      context.setLineDash(phase: 0, lengths: [4, 3])
      context.stroke(rect)
      return
    }
    #if os(iOS)
      if tool.mode == .ink, let pressure {
        let resolved = tool.color.resolvedColor(with: traitCollection)
        context.setStrokeColor(resolved.cgColor)
        context.setLineCap(.round)
        let baseWeight = tool.weight * zoom
        for i in points.indices.dropFirst() {
          context.setLineWidth(InkDynamics.width(baseWeight, pressure, i - 1))
          context.move(to: points[i - 1])
          context.addLine(to: points[i])
          context.strokePath()
        }
        return
      }
    #endif
    let color =
      tool.mode == .erase
      ? HaruColors.destructive.withAlphaComponent(0.4)
      : tool.color
    context.setStrokeColor(color.cgColor)
    context.setLineWidth(tool.mode == .erase ? 20 : tool.weight * zoom)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.addLines(between: points)
    context.strokePath()
  }

  #if os(macOS)
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      drawStroke(in: context)
    }

    override func mouseDown(with event: NSEvent) {
      points = [convert(event.locationInWindow, from: nil)]
      redraw()
    }

    override func mouseDragged(with event: NSEvent) {
      let location = convert(event.locationInWindow, from: nil)
      if let last = points.last, hypot(location.x - last.x, location.y - last.y) < 0.7 { return }
      if points.count < 32767 { points.append(location) }
      redraw()
    }

    override func mouseUp(with event: NSEvent) {
      finishPointerStroke(finalPoint: convert(event.locationInWindow, from: nil))
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil {
        points.removeAll(keepingCapacity: true)
      }
    }
  #else
    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      drawStroke(in: context)
    }

    private func resetTouch() {
      activeTouch = nil
      points.removeAll(keepingCapacity: true)
      pressure = nil
      redraw()
    }

    private func appendTouch(_ touch: UITouch) {
      let point = tool.mode == .ink ? touch.preciseLocation(in: self) : touch.location(in: self)
      guard points.count < 32768 else { return }
      let threshold: CGFloat = tool.mode == .ink ? 0.35 : 0.7
      if let p = points.last, hypot(point.x - p.x, point.y - p.y) < threshold { return }
      points.append(point)
      if tool.mode == .ink {
        pressure?.append(
          InkDynamics.normalized(touch.force, maximum: touch.maximumPossibleForce) ?? 1)
      }
      redraw()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
      if tool.mode == .ink {
        let pencil = touches.first { $0.type == .pencil }
        guard activeTouch == nil || (pencil != nil && activeTouch?.type != .pencil),
          let touch = pencil ?? touches.first
        else { return }
        resetTouch()
        activeTouch = touch
        if touch.type == .pencil && touch.maximumPossibleForce > 0 { pressure = [] }
        appendTouch(touch)
      } else {
        guard activeTouch == nil, let touch = touches.first else { return }
        resetTouch()
        activeTouch = touch
        appendTouch(touch)
      }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
      guard let activeTouch, touches.contains(activeTouch) else { return }
      if tool.mode == .ink {
        for touch in event?.coalescedTouches(for: activeTouch) ?? [activeTouch] {
          appendTouch(touch)
        }
      } else {
        appendTouch(activeTouch)
      }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
      guard let activeTouch, touches.contains(activeTouch) else { return }
      appendTouch(activeTouch)
      if tool.mode == .ink {
        if points.count == 1 {
          points.append(points[0])
          pressure = nil
        }
        let samples = pressure
        finishPointerStroke(finalPoint: nil, pressureSamples: samples)
      } else {
        finishPointerStroke(finalPoint: activeTouch.location(in: self))
      }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
      if let activeTouch, touches.contains(activeTouch) { resetTouch() }
    }
  #endif
}
