import CoreGraphics
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class CanvasGuides: ChartSurface {
  var camera: CanvasCamera
  var x: CGFloat?
  var y: CGFloat?

  init(camera: CanvasCamera, x: CGFloat?, y: CGFloat?) {
    self.camera = camera
    self.x = x
    self.y = y
    super.init(frame: .zero)
    #if os(iOS)
      isOpaque = false
      backgroundColor = .clear
      isUserInteractionEnabled = false
      isAccessibilityElement = false
    #else
      setAccessibilityElement(false)
    #endif
  }

  required init?(coder: NSCoder) { nil }

  func update(camera: CanvasCamera, x: CGFloat?, y: CGFloat?) {
    self.camera = camera
    self.x = x
    self.y = y
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
  }

  private func paint(in context: CGContext, size: CGSize) {
    let path = CGMutablePath()
    if let x {
      let p = x * camera.zoom + camera.origin.x
      path.move(to: CGPoint(x: p, y: 0))
      path.addLine(to: CGPoint(x: p, y: size.height))
    }
    if let y {
      let p = y * camera.zoom + camera.origin.y
      path.move(to: CGPoint(x: 0, y: p))
      path.addLine(to: CGPoint(x: size.width, y: p))
    }
    context.setStrokeColor(ChartColor.systemPink.cgColor)
    context.setLineWidth(1)
    context.setLineDash(phase: 0, lengths: [5, 3])
    context.addPath(path)
    context.strokePath()
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      paint(in: context, size: bounds.size)
    }
  #else
    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      paint(in: context, size: bounds.size)
    }
  #endif
}

final class CanvasHandles: ChartSurface {
  var camera: CanvasCamera
  var boxes: [CanvasBox]
  var snap: Bool
  var preview: CanvasDelta?
  var onPreview: (CanvasDelta?) -> Void
  var commit: (CanvasDelta) -> Void

  private var activeHandle: HandleKind?
  private var dragOrigin = CGPoint.zero

  private enum HandleKind {
    case resize, rotate
  }

  init(
    camera: CanvasCamera,
    boxes: [CanvasBox],
    snap: Bool,
    preview: CanvasDelta? = nil,
    onPreview: @escaping (CanvasDelta?) -> Void = { _ in },
    commit: @escaping (CanvasDelta) -> Void
  ) {
    self.camera = camera
    self.boxes = boxes
    self.snap = snap
    self.preview = preview
    self.onPreview = onPreview
    self.commit = commit
    super.init(frame: .zero)
    #if os(iOS)
      isOpaque = false
      backgroundColor = .clear
    #endif
  }

  required init?(coder: NSCoder) { nil }

  func update(camera: CanvasCamera, boxes: [CanvasBox], snap: Bool, preview: CanvasDelta?) {
    self.camera = camera
    self.boxes = boxes
    self.snap = snap
    self.preview = preview
    redraw()
  }

  private var axis: CGFloat { boxes.count == 1 ? boxes[0].angle : 0 }

  private var selectionBounds: CGRect {
    if boxes.count == 1 {
      var box = boxes[0]
      box.angle = 0
      return box.bounds
    }
    return boxes.reduce(CGRect.null) { $0.union($1.bounds) }
  }

  private var limits: ClosedRange<CGFloat> {
    let scales = boxes.map(\.scale)
    return min(1, 0.1 / (scales.min() ?? 1))...max(1, 10 / (scales.max() ?? 1))
  }

  private struct HandleGeometry {
    let center: CGPoint
    let width: CGFloat
    let height: CGFloat
    let angle: CGFloat
    let resizeCenter: CGPoint
    let rotateCenter: CGPoint
  }

  private func geometry() -> HandleGeometry? {
    guard !boxes.isEmpty else { return nil }
    let box = selectionBounds
    let z = camera.zoom
    let center = CGPoint(x: camera.origin.x + box.midX * z, y: camera.origin.y + box.midY * z)
    let w = box.width * z * (preview?.factor ?? 1) + 16
    let h = box.height * z * (preview?.factor ?? 1) + 16
    let angle = axis + (preview?.angle ?? 0)
    func rotated(_ local: CGPoint) -> CGPoint {
      let c = cos(angle), s = sin(angle)
      return CGPoint(
        x: center.x + local.x * c - local.y * s,
        y: center.y + local.x * s + local.y * c)
    }
    return HandleGeometry(
      center: center, width: w, height: h, angle: angle,
      resizeCenter: rotated(CGPoint(x: w / 2, y: h / 2)),
      rotateCenter: rotated(CGPoint(x: 0, y: -h / 2 - 28)))
  }

  private func handle(at point: CGPoint) -> HandleKind? {
    guard let g = geometry() else { return nil }
    if hypot(point.x - g.resizeCenter.x, point.y - g.resizeCenter.y) <= 20 { return .resize }
    if hypot(point.x - g.rotateCenter.x, point.y - g.rotateCenter.y) <= 20 { return .rotate }
    return nil
  }

  private func change(for drag: CGSize, resize: Bool) -> CanvasDelta {
    .gesture(
      selectionBounds, resize: resize, drag: drag, zoom: camera.zoom, snap: snap, limits: limits,
      axis: axis)
  }

  private func apply(_ delta: CanvasDelta) {
    preview = nil
    onPreview(nil)
    redraw()
    if delta.factor != 1 || delta.angle != 0 { commit(delta) }
  }

  private func redraw() {
    #if os(macOS)
      needsDisplay = true
    #else
      setNeedsDisplay()
    #endif
  }

  private func paint(in context: CGContext) {
    guard let g = geometry() else { return }
    context.saveGState()
    context.translateBy(x: g.center.x, y: g.center.y)
    context.rotate(by: g.angle)
    let outline = CGRect(x: -g.width / 2, y: -g.height / 2, width: g.width, height: g.height)
    context.setStrokeColor(HaruColors.accent.cgColor)
    context.setLineWidth(1)
    context.setLineDash(phase: 0, lengths: [5, 3])
    context.stroke(outline)
    context.restoreGState()

    drawKnob(
      in: context, center: g.resizeCenter, symbol: "arrow.up.left.and.arrow.down.right")
    drawKnob(in: context, center: g.rotateCenter, symbol: "rotate.right")
  }

  private func drawKnob(in context: CGContext, center: CGPoint, symbol: String) {
    let rect = CGRect(x: center.x - 13, y: center.y - 13, width: 26, height: 26)
    context.saveGState()
    context.setLineDash(phase: 0, lengths: [])
    context.setFillColor(HaruColors.accent.cgColor)
    context.fillEllipse(in: rect)
    context.setStrokeColor(HaruColors.onPrimaryAction.cgColor)
    context.setLineWidth(1)
    context.strokeEllipse(in: rect)
    #if os(macOS)
      let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
        .applying(.init(paletteColors: [HaruColors.onPrimaryAction]))
      if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(config)
      {
        let iconRect = CGRect(
          x: center.x - image.size.width / 2, y: center.y - image.size.height / 2,
          width: image.size.width, height: image.size.height)
        image.draw(
          in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
          hints: nil)
      }
    #else
      let config = UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
      if let image = UIImage(systemName: symbol, withConfiguration: config)?
        .withTintColor(HaruColors.onPrimaryAction, renderingMode: .alwaysOriginal)
      {
        let iconRect = CGRect(
          x: center.x - image.size.width / 2, y: center.y - image.size.height / 2,
          width: image.size.width, height: image.size.height)
        image.draw(in: iconRect)
      }
    #endif
    context.restoreGState()
  }

  #if os(macOS)
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
      let local = convert(point, from: superview)
      return handle(at: local) != nil ? self : nil
    }

    override func draw(_ dirtyRect: NSRect) {
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      paint(in: context)
    }

    override func mouseDown(with event: NSEvent) {
      let local = convert(event.locationInWindow, from: nil)
      guard let kind = handle(at: local) else { return }
      activeHandle = kind
      dragOrigin = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
      guard let kind = activeHandle else { return }
      let drag = CGSize(
        width: event.locationInWindow.x - dragOrigin.x,
        height: dragOrigin.y - event.locationInWindow.y)
      let delta = change(for: drag, resize: kind == .resize)
      preview = delta
      onPreview(delta)
      redraw()
    }

    override func mouseUp(with event: NSEvent) {
      guard let kind = activeHandle else { return }
      activeHandle = nil
      let drag = CGSize(
        width: event.locationInWindow.x - dragOrigin.x,
        height: dragOrigin.y - event.locationInWindow.y)
      apply(change(for: drag, resize: kind == .resize))
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil && preview != nil {
        activeHandle = nil
        preview = nil
        onPreview(nil)
      }
    }
  #else
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      handle(at: point) != nil
    }

    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      paint(in: context)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
      guard let touch = touches.first else { return }
      let local = touch.location(in: self)
      guard let kind = handle(at: local) else { return }
      activeHandle = kind
      dragOrigin = touch.location(in: nil)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
      guard let kind = activeHandle, let touch = touches.first else { return }
      let current = touch.location(in: nil)
      let drag = CGSize(width: current.x - dragOrigin.x, height: current.y - dragOrigin.y)
      let delta = change(for: drag, resize: kind == .resize)
      preview = delta
      onPreview(delta)
      redraw()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
      guard let kind = activeHandle, let touch = touches.first else { return }
      activeHandle = nil
      let current = touch.location(in: nil)
      let drag = CGSize(width: current.x - dragOrigin.x, height: current.y - dragOrigin.y)
      apply(change(for: drag, resize: kind == .resize))
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
      if activeHandle != nil {
        activeHandle = nil
        preview = nil
        onPreview(nil)
        redraw()
      }
    }

    override func willMove(toWindow newWindow: UIWindow?) {
      super.willMove(toWindow: newWindow)
      if newWindow == nil && preview != nil {
        activeHandle = nil
        preview = nil
        onPreview(nil)
      }
    }
  #endif
}
