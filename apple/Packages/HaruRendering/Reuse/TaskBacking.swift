#if os(macOS)
import AppKit

// Drawing text-heavy rows through AppKit's backing store can allocate a
// persistent accelerated rendering context. Publish only the visible view's
// bitmap, while keeping the same geometry and drawing code for printing.
extension NSView {
  @discardableResult
  func updateTaskBacking(scale fallback: CGFloat = 1, paintedWidth: CGFloat? = nil, paint: () -> Void) -> Bool {
    guard let layer else { return false }
    let scale = window?.backingScaleFactor ?? fallback
    // A left-aligned partial bitmap avoids uploading transparent pixels under
    // independently composited controls. Keep the original view coordinates.
    let width = min(bounds.width, paintedWidth ?? bounds.width)
    guard width > 0, bounds.height > 0,
      let bitmap = CGContext(data: nil, width: Int(ceil(width * scale)),
        height: Int(ceil(bounds.height * scale)), bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
    else {
      layer.contents = nil
      return false
    }
    if isFlipped { bitmap.translateBy(x: 0, y: bounds.height * scale) }
    bitmap.scaleBy(x: scale, y: isFlipped ? -scale : scale)
    bitmap.translateBy(x: -bounds.minX, y: -bounds.minY)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: isFlipped)
    paint()
    NSGraphicsContext.restoreGraphicsState()
    layer.contentsGravity = width < bounds.width ? .left : .resize
    layer.contentsScale = scale
    let image = bitmap.makeImage()
    layer.contents = image
    return image != nil
  }
}
#endif
