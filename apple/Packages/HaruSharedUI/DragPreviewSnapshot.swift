#if TASKS
  import SwiftUI

  #if os(macOS)
    import AppKit

    /// Builds native drag images from the actual source presentation.
    ///
    /// AppKit and Core Graphics disagree about bitmap orientation: drawing a
    /// cached view representation into an `NSImage(size:flipped: true)` handler
    /// flips it vertically. Every image here is therefore composed into an
    /// unflipped `NSBitmapImageRep` (top-left origin after conversion to an
    /// upright `CGImage`) and wrapped with its logical point size so AppKit,
    /// Retina backing stores and dark/light appearances all agree.
    @MainActor
    enum NativeDragPreview {
      /// Counts how many times a caller fell back to synthetic preview
      /// reconstruction (e.g. `boardPreview`) instead of snapshotting the live
      /// source view. Exposed for diagnostics and regression tests.
      private(set) static var fallbackCount: Int = 0

      static func recordFallback() {
        fallbackCount += 1
      }

      static func resetFallbackCount() {
        fallbackCount = 0
      }

      /// Snapshot an existing AppKit view (a real list row, board card, matrix
      /// row, timeline bar, etc.) with the supplied frame and appearance.
      /// Pass `rect` to capture a content sub-rect (for example excluding a
      /// list row's selection gutter).
      static func snapshot(
        of view: NSView,
        rect: CGRect? = nil,
        padding: CGFloat = 10,
        cornerRadius: CGFloat = 10,
        surface: NSColor? = nil,
        outline: NSColor? = NSColor.labelColor.withAlphaComponent(0.08),
        shadow: Bool = true,
        scale: CGFloat? = nil,
        appearance: NSAppearance? = nil
      ) -> NSImage? {
        let captureRect = (rect ?? view.bounds).intersection(view.bounds)
        let sourceSize = captureRect.size
        guard sourceSize.width > 0.5, sourceSize.height > 0.5 else { return nil }
        let appearance = appearance ?? view.effectiveAppearance
        let scale = normalizedScale(scale ?? view.window?.backingScaleFactor
          ?? NSScreen.main?.backingScaleFactor ?? 2)
        var output: NSImage?
        appearance.performAsCurrentDrawingAppearance {
          guard let source = view.bitmapImageRepForCachingDisplay(in: captureRect) else { return }
          view.cacheDisplay(in: captureRect, to: source)
          guard let cg = source.cgImage else { return }
          output = composeImage(cgImage: cg, sourceSize: sourceSize, padding: padding,
            cornerRadius: cornerRadius, surface: surface, outline: outline, shadow: shadow,
            scale: scale)
        }
        return output
      }

      /// Compose a pre-rendered upright CGImage (for example from
      /// `ImageRenderer`) into a drag image with the same padding, shadow and
      /// surface treatment as `snapshot`.
      static func compose(
        cgImage: CGImage,
        sourceSize: CGSize,
        padding: CGFloat = 0,
        cornerRadius: CGFloat = 0,
        surface: NSColor? = nil,
        outline: NSColor? = nil,
        shadow: Bool = false,
        scale: CGFloat? = nil,
        appearance: NSAppearance? = nil
      ) -> NSImage? {
        let scale = normalizedScale(scale ?? NSScreen.main?.backingScaleFactor ?? 2)
        let appearance = appearance ?? NSAppearance.currentDrawing()
        var output: NSImage?
        appearance.performAsCurrentDrawingAppearance {
          output = composeImage(cgImage: cgImage, sourceSize: sourceSize, padding: padding,
            cornerRadius: cornerRadius, surface: surface, outline: outline, shadow: shadow,
            scale: scale)
        }
        return output
      }

      /// Render a SwiftUI mirror of an item at its measured logical size.
      static func render<Content: View>(
        _ content: Content,
        size: CGSize,
        padding: CGFloat = 0,
        cornerRadius: CGFloat = 0,
        surface: NSColor? = nil,
        outline: NSColor? = nil,
        shadow: Bool = false,
        scale: CGFloat? = nil,
        colorScheme: ColorScheme? = nil,
        appearance: NSAppearance? = nil
      ) -> NSImage? {
        guard size.width > 0.5, size.height > 0.5 else { return nil }
        let scale = normalizedScale(scale ?? NSScreen.main?.backingScaleFactor ?? 2)
        let appearance = appearance ?? NSAppearance.currentDrawing()
        var output: NSImage?
        appearance.performAsCurrentDrawingAppearance {
          let rendered: AnyView
          if let colorScheme {
            rendered = AnyView(content.frame(width: size.width, height: size.height)
              .environment(\.colorScheme, colorScheme))
          } else {
            rendered = AnyView(content.frame(width: size.width, height: size.height))
          }
          let renderer = ImageRenderer(content: rendered)
          renderer.scale = scale
          guard let cg = renderer.cgImage else { return }
          output = composeImage(cgImage: cg, sourceSize: size, padding: padding,
            cornerRadius: cornerRadius, surface: surface, outline: outline, shadow: shadow,
            scale: scale)
        }
        return output
      }

      /// The vertical size a drag preview occupies for a source row/card and
      /// the standard shadow gutter. Destinations use the source's own point
      /// height, never the preview bitmap's padded height.
      static func normalizedScale(_ scale: CGFloat) -> CGFloat {
        min(max(scale, 1), 3)
      }

      /// Composes `cgImage` into an explicit pixel-sized `CGContext` with a
      /// single `scale` transformation (matching `TaskBacking.swift`), then
      /// wraps the resulting `CGImage` in an `NSImage` whose `.size` is the
      /// exact logical point size.
      private static func composeImage(
        cgImage: CGImage,
        sourceSize: CGSize,
        padding: CGFloat,
        cornerRadius: CGFloat,
        surface: NSColor?,
        outline: NSColor?,
        shadow: Bool,
        scale: CGFloat
      ) -> NSImage? {
        let logical = CGSize(
          width: max(1, sourceSize.width + padding * 2),
          height: max(1, sourceSize.height + padding * 2)
        )
        let pixelsWide = max(1, Int((logical.width * scale).rounded(.up)))
        let pixelsHigh = max(1, Int((logical.height * scale).rounded(.up)))
        guard let cg = CGContext(
          data: nil,
          width: pixelsWide,
          height: pixelsHigh,
          bitsPerComponent: 8,
          bytesPerRow: 0,
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        ) else { return nil }
        cg.interpolationQuality = .high
        cg.scaleBy(x: scale, y: scale)
        // Bitmap contexts are unflipped (origin bottom-left, y up). The rect is
        // symmetric in padding, and CGImage rows stay upright.
        let target = CGRect(x: padding, y: padding, width: sourceSize.width, height: sourceSize.height)
        if surface != nil || shadow {
          let radius = min(max(0, cornerRadius), min(target.width, target.height) / 2)
          let path = CGPath(roundedRect: target, cornerWidth: radius, cornerHeight: radius,
            transform: nil)
          if shadow {
            cg.saveGState()
            cg.setShadow(offset: CGSize(width: 0, height: -3), blur: 8,
              color: NSColor.black.withAlphaComponent(0.22).cgColor)
          }
          if let surface {
            cg.addPath(path)
            cg.setFillColor(surface.cgColor)
            cg.fillPath()
          }
          if shadow { cg.restoreGState() }
          if let outline {
            cg.addPath(path)
            cg.setStrokeColor(outline.cgColor)
            cg.setLineWidth(0.75)
            cg.strokePath()
          }
          if radius > 0, surface != nil {
            cg.saveGState()
            cg.addPath(path)
            cg.clip()
            cg.draw(cgImage, in: target)
            cg.restoreGState()
          } else {
            cg.draw(cgImage, in: target)
          }
        } else {
          cg.draw(cgImage, in: target)
        }
        guard let rendered = cg.makeImage() else { return nil }
        return NSImage(cgImage: rendered, size: logical)
      }
    }
  #endif
#endif
