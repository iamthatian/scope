import SwiftUI

extension CanvasPaint {
  static func ink(_ node: GraphSnapshot.Node, in context: CGContext) {
    guard let samples = node.ink else { return }
    let color = ChartColor(HaruColors.namedColor(node.pigment ?? "") ?? .primary).cgColor
    let width = node.weight ?? 3
    if node.pressure == nil, let path = node.stroke {
      stroke(path.cgPath, in: context, color: color, width: width)
      return
    }
    context.setLineCap(.round)
    context.setStrokeColor(color)
    for i in samples.indices.dropFirst() {
      let a = samples[i-1], b = samples[i]
      guard a.count == 2, b.count == 2 else { continue }
      context.setLineWidth(InkDynamics.width(width, node.pressure, i-1))
      context.move(to: CGPoint(x: a[0], y: a[1]))
      context.addLine(to: CGPoint(x: b[0], y: b[1]))
      context.strokePath()
    }
  }
}

// Cache only small overview strokes. The cache belongs to the mounted
// viewport and can be discarded under memory pressure.
final class OverviewInk {
  private let images = NSCache<NSString, CGImage>()
  private var scene: UUID?
  private var scale: CGFloat = 0
  private var scheme: ColorScheme?

  init() {
    images.totalCostLimit = 8 * 1024 * 1024
    images.countLimit = 1024
  }

  func prepare(_ id: UUID, scale: CGFloat, scheme: ColorScheme) {
    if scene != id || self.scale != scale || self.scheme != scheme {
      images.removeAllObjects()
      self.scene = id
      self.scale = scale
      self.scheme = scheme
    }
  }

  func draw(_ node: GraphSnapshot.Node, in context: CGContext) {
    guard let width = node.objectWidth, let height = node.objectHeight,
          scale > 0, width > 0, height > 0, width * scale <= 512, height * scale <= 512
    else { return CanvasPaint.ink(node, in: context) }
    let key = node.key as NSString
    let image: CGImage
    if let cached = images.object(forKey: key) {
      image = cached
    } else {
      // Include the cap outside the sample bounds for older strokes.
      let margin = ceil((node.weight ?? 3) * scale / 2) + 1
      guard let bitmap = CGContext(data: nil, width: Int(ceil(width * scale) + 2 * margin),
        height: Int(ceil(height * scale) + 2 * margin), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return CanvasPaint.ink(node, in: context) }
      bitmap.translateBy(x: margin, y: margin)
      bitmap.scaleBy(x: scale, y: scale)
      CanvasPaint.ink(node, in: bitmap)
      guard let result = bitmap.makeImage() else { return CanvasPaint.ink(node, in: context) }
      image = result
      images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
    }
    let pad = (ceil((node.weight ?? 3) * scale / 2) + 1) / scale
    context.draw(image, in: CGRect(x: -pad, y: -pad, width: CGFloat(image.width) / scale,
                                   height: CGFloat(image.height) / scale))
  }
}

struct CanvasSurface: View {
  @GraphState private var ink = OverviewInk()
  @Environment(\.colorScheme) private var scheme
  @Environment(\.displayScale) private var displayScale
  let graph: GraphSnapshot
  let visible: [GraphSnapshot.Node]
  let edges: [GraphSnapshot.Edge]
  let selectedKeys: Set<String>
  let overview: Bool
  let selection: String?
  let highlight: [String: String]
  let tint: Color
  let camera: CanvasCamera

  var body: some View {
    NativeDrawing { context, size, _ in
      #if SCENE_BENCH && !CANVAS_TEST
        let start = CACurrentMediaTime()
        defer {
          SceneSamples.shared.record(id: graph.sceneID, cpu: CACurrentMediaTime() - start,
                                     gpu: 0, count: 1)
        }
      #endif
      draw(in: context, size: size, ink: ink, displayScale: displayScale, scheme: scheme)
    }.allowsHitTesting(false).accessibilityHidden(true)
  }

  func draw(in context: CGContext, size: CGSize, ink: OverviewInk, displayScale: CGFloat, scheme: ColorScheme) {
    context.saveGState()
    defer { context.restoreGState() }
    camera.apply(to: context)
    let viewport = camera.viewport(size).insetBy(dx: -10, dy: -10)
    let accent = ChartColor(tint).cgColor
    let muted = ChartColor(HaruColors.secondaryTone(opacity: selection == nil ? 0.6 : 0.32)).cgColor
    context.setLineCap(.round)
    for edge in edges {
      let active = highlight.isEmpty
        ? edge.blocking || edge.source == selection || edge.target == selection
        : highlight[edge.source] == edge.target
      let color = active ? accent : muted
      context.setStrokeColor(color)
      context.setLineWidth(active ? 2.4 : 1.5)
      context.setLineDash(phase: 0, lengths: edge.kind == "blocks" ? [] : [5, 4])
      for i in edge.points.indices.dropFirst() {
        let a = edge.points[i-1], b = edge.points[i]
        guard a.count == 2, b.count == 2, a != b else { continue }
        context.move(to: CGPoint(x: a[0], y: a[1]))
        context.addLine(to: CGPoint(x: b[0], y: b[1]))
      }
      context.strokePath()
      guard edge.points.count >= 2, let b = edge.points.last, b.count == 2 else { continue }
      let a = edge.points[edge.points.count-2]
      guard a.count == 2, a != b else { continue }
      let angle = atan2(b[1] - a[1], b[0] - a[0])
      context.setFillColor(color)
      context.move(to: CGPoint(x: b[0], y: b[1]))
      for delta: CGFloat in [-0.48, 0.48] {
        context.addLine(to: CGPoint(x: b[0] - 9*cos(angle + delta), y: b[1] - 9*sin(angle + delta)))
      }
      context.fillPath()
    }
    guard overview else { return }
    context.setLineDash(phase: 0, lengths: [])
    ink.prepare(graph.sceneID, scale: camera.zoom * displayScale, scheme: scheme)
    for node in visible where node.ink != nil && graph.box(node).intersects(viewport) {
      context.saveGState()
      if node.rotation != nil || node.scale != nil { context.concatenate(graph.placement(node).transform) }
      context.translateBy(x: node.x, y: node.y)
      ink.draw(node, in: context)
      context.restoreGState()
    }
    context.setStrokeColor(accent.copy(alpha: 220/255) ?? accent)
    for node in visible where node.ink == nil {
      let box = graph.box(node)
      guard box.intersects(viewport) else { continue }
      let active = node.key == selection || selectedKeys.contains(node.key)
      context.setLineWidth((active ? 2 : 1) / camera.zoom)
      context.setFillColor(accent.copy(alpha: active ? 240/255 : 90/255) ?? accent)
      let placement = graph.placement(node)
      var transform = placement.transform
      context.addPath(CGPath(roundedRect: placement.rect, cornerWidth: 10, cornerHeight: 10,
                            transform: &transform))
      context.drawPath(using: .fillStroke)
    }
  }
}
