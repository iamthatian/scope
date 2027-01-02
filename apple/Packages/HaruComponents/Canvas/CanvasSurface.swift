import CoreGraphics
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension CanvasPaint {
  static func ink(_ node: GraphSnapshot.Node, in context: CGContext) {
    guard let samples = node.ink else { return }
    let color = (HaruColors.namedColor(node.pigment ?? "") ?? HaruColors.textPrimary).cgColor
    let width = node.weight ?? 3
    if node.pressure == nil, let path = node.stroke {
      stroke(path, in: context, color: color, width: width)
      return
    }
    context.setLineCap(.round)
    context.setStrokeColor(color)
    for i in samples.indices.dropFirst() {
      let a = samples[i - 1], b = samples[i]
      guard a.count == 2, b.count == 2 else { continue }
      context.setLineWidth(InkDynamics.width(width, node.pressure, i - 1))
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
  private var dark: Bool?

  init() {
    images.totalCostLimit = 8 * 1024 * 1024
    images.countLimit = 1024
  }

  func prepare(_ id: UUID, scale: CGFloat, dark: Bool) {
    if scene != id || self.scale != scale || self.dark != dark {
      images.removeAllObjects()
      self.scene = id
      self.scale = scale
      self.dark = dark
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
      guard
        let bitmap = CGContext(
          data: nil, width: Int(ceil(width * scale) + 2 * margin),
          height: Int(ceil(height * scale) + 2 * margin), bitsPerComponent: 8, bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return CanvasPaint.ink(node, in: context) }
      bitmap.translateBy(x: margin, y: margin)
      bitmap.scaleBy(x: scale, y: scale)
      CanvasPaint.ink(node, in: bitmap)
      guard let result = bitmap.makeImage() else { return CanvasPaint.ink(node, in: context) }
      image = result
      images.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
    }
    let pad = (ceil((node.weight ?? 3) * scale / 2) + 1) / scale
    context.draw(
      image,
      in: CGRect(
        x: -pad, y: -pad, width: CGFloat(image.width) / scale,
        height: CGFloat(image.height) / scale))
  }
}

final class CanvasSurface: ChartSurface {
  private let ink = OverviewInk()
  var graph: GraphSnapshot
  var visible: [GraphSnapshot.Node]
  var edges: [GraphSnapshot.Edge]
  var selectedKeys: Set<String>
  var overview: Bool
  var selection: String?
  var highlight: [String: String]
  var tint: ChartColor
  var camera: CanvasCamera

  init(
    graph: GraphSnapshot,
    visible: [GraphSnapshot.Node],
    edges: [GraphSnapshot.Edge],
    selectedKeys: Set<String>,
    overview: Bool,
    selection: String?,
    highlight: [String: String],
    tint: ChartColor,
    camera: CanvasCamera
  ) {
    self.graph = graph
    self.visible = visible
    self.edges = edges
    self.selectedKeys = selectedKeys
    self.overview = overview
    self.selection = selection
    self.highlight = highlight
    self.tint = tint
    self.camera = camera
    super.init(frame: .zero)
    #if os(iOS)
      isOpaque = false
      backgroundColor = .clear
      isUserInteractionEnabled = false
      isAccessibilityElement = false
      contentMode = .redraw
    #else
      setAccessibilityElement(false)
    #endif
  }

  required init?(coder: NSCoder) { nil }

  func update(
    graph: GraphSnapshot,
    visible: [GraphSnapshot.Node],
    edges: [GraphSnapshot.Edge],
    selectedKeys: Set<String>,
    overview: Bool,
    selection: String?,
    highlight: [String: String],
    tint: ChartColor,
    camera: CanvasCamera
  ) {
    self.graph = graph
    self.visible = visible
    self.edges = edges
    self.selectedKeys = selectedKeys
    self.overview = overview
    self.selection = selection
    self.highlight = highlight
    self.tint = tint
    self.camera = camera
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      let scale = window?.backingScaleFactor ?? 2
      render(in: context, size: bounds.size, displayScale: scale, dark: dark)
    }
  #else
    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      let dark = traitCollection.userInterfaceStyle == .dark
      let scale = max(1, traitCollection.displayScale)
      render(in: context, size: bounds.size, displayScale: scale, dark: dark)
    }
  #endif

  private func render(in context: CGContext, size: CGSize, displayScale: CGFloat, dark: Bool) {
    #if SCENE_BENCH && !CANVAS_TEST
      let start = CACurrentMediaTime()
      defer {
        SceneSamples.shared.record(
          id: graph.sceneID, cpu: CACurrentMediaTime() - start, gpu: 0, count: 1)
      }
    #endif
    draw(in: context, size: size, ink: ink, displayScale: displayScale, dark: dark)
  }

  func draw(
    in context: CGContext, size: CGSize, ink: OverviewInk, displayScale: CGFloat, dark: Bool
  ) {
    context.saveGState()
    defer { context.restoreGState() }
    camera.apply(to: context)
    let viewport = camera.viewport(size).insetBy(dx: -10, dy: -10)
    let accent = tint.cgColor
    let muted = HaruColors.secondaryTone(opacity: selection == nil ? 0.6 : 0.32).cgColor
    context.setLineCap(.round)
    for edge in edges {
      let active =
        highlight.isEmpty
        ? edge.blocking || edge.source == selection || edge.target == selection
        : highlight[edge.source] == edge.target
      let color = active ? accent : muted
      context.setStrokeColor(color)
      context.setLineWidth(active ? 2.4 : 1.5)
      context.setLineDash(phase: 0, lengths: edge.kind == "blocks" ? [] : [5, 4])
      for i in edge.points.indices.dropFirst() {
        let a = edge.points[i - 1], b = edge.points[i]
        guard a.count == 2, b.count == 2, a != b else { continue }
        context.move(to: CGPoint(x: a[0], y: a[1]))
        context.addLine(to: CGPoint(x: b[0], y: b[1]))
      }
      context.strokePath()
      guard edge.points.count >= 2, let b = edge.points.last, b.count == 2 else { continue }
      let a = edge.points[edge.points.count - 2]
      guard a.count == 2, a != b else { continue }
      let angle = atan2(b[1] - a[1], b[0] - a[0])
      context.setFillColor(color)
      context.move(to: CGPoint(x: b[0], y: b[1]))
      for delta: CGFloat in [-0.48, 0.48] {
        context.addLine(
          to: CGPoint(x: b[0] - 9 * cos(angle + delta), y: b[1] - 9 * sin(angle + delta)))
      }
      context.fillPath()
    }
    guard overview else { return }
    context.setLineDash(phase: 0, lengths: [])
    ink.prepare(graph.sceneID, scale: camera.zoom * displayScale, dark: dark)
    for node in visible where node.ink != nil && graph.box(node).intersects(viewport) {
      context.saveGState()
      if node.rotation != nil || node.scale != nil {
        context.concatenate(graph.placement(node).transform)
      }
      context.translateBy(x: node.x, y: node.y)
      ink.draw(node, in: context)
      context.restoreGState()
    }
    context.setStrokeColor(accent.copy(alpha: 220 / 255) ?? accent)
    for node in visible where node.ink == nil {
      let box = graph.box(node)
      guard box.intersects(viewport) else { continue }
      let active = node.key == selection || selectedKeys.contains(node.key)
      context.setLineWidth((active ? 2 : 1) / camera.zoom)
      context.setFillColor(accent.copy(alpha: active ? 240 / 255 : 90 / 255) ?? accent)
      let placement = graph.placement(node)
      var transform = placement.transform
      context.addPath(
        CGPath(
          roundedRect: placement.rect, cornerWidth: 10, cornerHeight: 10, transform: &transform))
      context.drawPath(using: .fillStroke)
    }
  }
}
