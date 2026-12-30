import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// TextKit reserves the full line. The native container centers the media
/// within it, leaving room for the selection border and the two resize handles.
struct MediaPreviewLayout {
  let lineWidth: CGFloat
  let fraction: CGFloat

  var available: CGFloat { max(1, lineWidth - 24) }
  static func width(available: CGFloat, fraction: CGFloat) -> CGFloat {
    min(available, max(136, available * fraction))
  }
  var width: CGFloat { Self.width(available: available, fraction: fraction) }
  func height(aspect: CGFloat) -> CGFloat { ceil(width / max(0.1, aspect)) + 20 }
  func frame(in bounds: CGRect) -> CGRect {
    // The card adds six points around its content on each edge.
    let w = min(bounds.width, width + 12)
    let h = max(0, bounds.height - 8)
    return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
  }
}

@MainActor final class MediaPreviewContainer: PlatformView {
  var fraction: () -> CGFloat = { 1 }
  var metrics: MediaPreviewLayout { .init(lineWidth: bounds.width, fraction: fraction()) }

  func placeCard() {
    guard let card = subviews.first else { return }
    let next = metrics.frame(in: bounds)
    if card.frame != next { card.frame = next }
  }
  #if os(macOS)
  override func layout() { super.layout(); placeCard() }
  #else
  override func layoutSubviews() { super.layoutSubviews(); placeCard() }
  #endif
}

/// Keep the decoded image on one layer while the editor reflows or zooms.
/// Gallery tiles crop to fill, document previews preserve the full image.
struct MediaPreviewImage {
  let image: CGImage
  var fill = false

  @MainActor final class Canvas: PlatformView {
    let bitmap = CALayer()
    #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); placeImage() }
    #else
    override func layoutSubviews() { super.layoutSubviews(); placeImage() }
    #endif
    func install() {
      #if os(macOS)
      wantsLayer = true
      layer?.addSublayer(bitmap)
      #else
      isUserInteractionEnabled = false
      layer.addSublayer(bitmap)
      #endif
      bitmap.masksToBounds = true
      bitmap.minificationFilter = .trilinear
    }
    private func placeImage() {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      bitmap.frame = bounds
      CATransaction.commit()
    }
    func display(_ preview: MediaPreviewImage) {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      bitmap.contentsGravity = preview.fill ? .resizeAspectFill : .resizeAspect
      if bitmap.contents as AnyObject? !== preview.image { bitmap.contents = preview.image }
      CATransaction.commit()
    }
  }
}

#if os(macOS)
extension MediaPreviewImage: NSViewRepresentable {
  func makeNSView(context: Context) -> Canvas {
    let canvas = Canvas(frame: .zero)
    canvas.install()
    return canvas
  }
  func updateNSView(_ view: Canvas, context: Context) { view.display(self) }
}
#else
extension MediaPreviewImage: UIViewRepresentable {
  func makeUIView(context: Context) -> Canvas {
    let canvas = Canvas(frame: .zero)
    canvas.install()
    return canvas
  }
  func updateUIView(_ view: Canvas, context: Context) { view.display(self) }
}
#endif
