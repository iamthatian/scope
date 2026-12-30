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

