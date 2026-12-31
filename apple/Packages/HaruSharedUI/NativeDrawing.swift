import SwiftUI
#if os(macOS)
import AppKit
typealias ChartColor = NSColor
typealias ChartFont = NSFont
#else
import UIKit
typealias ChartColor = UIColor
typealias ChartFont = UIFont
#endif

/// The host owns layout. These transparent, non-interactive views leave
/// hit testing to the status controls, drop targets and tracking surfaces.
struct NativeDrawing {
  let paint: (CGContext, CGSize, Bool) -> Void
}

#if os(macOS)
extension NativeDrawing: NSViewRepresentable {
  final class Layer: NSView {
    var drawing: NativeDrawing?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: CGPoint) -> NSView? { nil }
    override func draw(_ rect: CGRect) {
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      drawing?.paint(context, bounds.size, userInterfaceLayoutDirection == .rightToLeft)
    }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
  }
  func makeNSView(context: Context) -> Layer { Layer() }
  func updateNSView(_ view: Layer, context: Context) {
    view.drawing = self
    view.needsDisplay = true
  }
}
#else
extension NativeDrawing: UIViewRepresentable {
  final class Layer: UIView {
    var drawing: NativeDrawing?
    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      drawing?.paint(context, bounds.size, effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }
  }
  func makeUIView(context: Context) -> Layer {
    let view = Layer()
    view.isOpaque = false
    view.isUserInteractionEnabled = false
    view.contentMode = .redraw
    return view
  }
  func updateUIView(_ view: Layer, context: Context) {
    view.drawing = self
    view.setNeedsDisplay()
  }
}
#endif

struct CanvasCamera {
  let origin: CGPoint
  let zoom: CGFloat

  func world(_ point: CGPoint) -> CGPoint {
    CGPoint(x: (point.x - origin.x) / zoom, y: (point.y - origin.y) / zoom)
  }

  func apply(to context: CGContext) {
    context.translateBy(x: origin.x, y: origin.y)
    context.scaleBy(x: zoom, y: zoom)
  }

  func viewport(_ size: CGSize) -> CGRect {
    CGRect(origin: world(.zero), size: CGSize(width: size.width / zoom, height: size.height / zoom))
  }
}

enum CanvasPaint {
  static func stroke(_ path: CGPath, in context: CGContext, color: CGColor, width: CGFloat) {
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setStrokeColor(color)
    context.setLineWidth(width)
    context.addPath(path)
    context.strokePath()
  }
}

// A similarity transform about the object's center. Local paths are immutable.
struct CanvasBox {
  var rect: CGRect
  var scale: CGFloat = 1
  var angle: CGFloat = 0
  var center: CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
  var transform: CGAffineTransform {
    CGAffineTransform(translationX: rect.midX, y: rect.midY)
      .rotated(by: angle).scaledBy(x: scale, y: scale)
      .translatedBy(x: -rect.midX, y: -rect.midY)
  }
  var bounds: CGRect { angle == 0 && scale == 1 ? rect : rect.applying(transform) }
  func local(_ point: CGPoint) -> CGPoint { point.applying(transform.inverted()) }
  func applying(_ delta: CanvasDelta) -> Self {
    let next = center == delta.pivot ? center : center.applying(delta.transform)
    return Self(rect: rect.offsetBy(dx: next.x-center.x, dy: next.y-center.y),
                scale: scale * delta.factor,
                angle: (angle + delta.angle).remainder(dividingBy: 2 * .pi))
  }

  // Check the axes of both rectangles. The spatial index has already
  // narrowed the candidates using the world-aligned bounds.
  func intersects(_ marquee: CGRect) -> Bool {
    guard bounds.intersects(marquee) else { return false }
    return angle == 0 || rect.intersects(marquee.applying(transform.inverted()))
  }

  // Fraction of the center-to-center segment inside this oriented rectangle.
  func exitFraction(toward point: CGPoint) -> CGFloat {
    let p = local(point)
    let distance = max(abs(p.x - rect.midX) / max(0.001, rect.width/2),
                       abs(p.y - rect.midY) / max(0.001, rect.height/2))
    return distance == 0 ? 1 : 1 / distance
  }
}

struct CanvasDelta: Equatable {
  var pivot: CGPoint
  var factor: CGFloat = 1
  var angle: CGFloat = 0
  var transform: CGAffineTransform {
    CGAffineTransform(translationX: pivot.x, y: pivot.y).rotated(by: angle)
      .scaledBy(x: factor, y: factor).translatedBy(x: -pivot.x, y: -pivot.y)
  }

  static func gesture(_ box: CGRect, resize: Bool, drag: CGSize, zoom: CGFloat,
                      snap: Bool, limits: ClosedRange<CGFloat>, axis: CGFloat = 0) -> Self {
    let pivot = CGPoint(x: box.midX, y: box.midY)
    let dx = (drag.width*cos(axis) + drag.height*sin(axis)) / zoom
    let dy = (drag.height*cos(axis) - drag.width*sin(axis)) / zoom
    if resize {
      // Project onto the corner diagonal, preserving aspect ratio.
      let x = box.width/2 + 8/zoom, y = box.height/2 + 8/zoom
      var factor = 1 + (dx*x + dy*y) / (x*x + y*y)
      let nearest = (factor * 4).rounded()/4
      if snap && abs(nearest-factor)*hypot(x,y)*zoom <= 5 { factor = nearest }
      return Self(pivot: pivot, factor: min(limits.upperBound, max(limits.lowerBound, factor)))
    }
    var angle = atan2(dx, box.height/2 + 36/zoom - dy)
    let nearest = ((axis + angle) / (.pi/12)).rounded() * (.pi/12)
    if snap && abs(axis+angle-nearest) <= .pi/45 { angle = nearest - axis }
    return Self(pivot: pivot, angle: angle)
  }
}

struct CanvasAlignment {
  var dx: CGFloat
  var dy: CGFloat
  var guideX: CGFloat?
  var guideY: CGFloat?

  // Index candidate edges and centers once, not on every pointer event.
  struct Targets {
    private var xs = [CGFloat](), ys = [CGFloat]()
    init(_ boxes: [CGRect]) {
      for box in boxes {
        xs.append(contentsOf: [box.minX, box.midX, box.maxX])
        ys.append(contentsOf: [box.minY, box.midY, box.maxY])
      }
      xs.sort()
      ys.sort()
    }
    func align(_ bounds: CGRect, dx: CGFloat, dy: CGFloat, zoom: CGFloat) -> CanvasAlignment {
      func match(_ points: [CGFloat], _ targets: [CGFloat]) -> (CGFloat, CGFloat?) {
        var distance: CGFloat = 6 / zoom
        var correction: CGFloat = 0, guide: CGFloat?
        for p in points {
          var l = 0, r = targets.count
          while l < r {
            let m = (l+r)/2
            if targets[m] < p { l = m+1 } else { r = m }
          }
          for i in [l-1,l] where targets.indices.contains(i) {
            let diff = targets[i] - p
            if abs(diff) < distance {
              distance = abs(diff)
              correction = diff
              guide = targets[i]
            }
          }
        }
        return (correction, guide)
      }
      let box = bounds.offsetBy(dx: dx, dy: dy)
      let x = match([box.midX,box.minX,box.maxX], xs)
      let y = match([box.midY,box.minY,box.maxY], ys)
      return CanvasAlignment(dx: dx+x.0, dy: dy+y.0, guideX: x.1, guideY: y.1)
    }
  }
}
