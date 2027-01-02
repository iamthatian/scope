#if os(macOS)
  import CoreGraphics
  import Foundation

  /// Resolves the card frame for a modal presentation. Content measurement and
  /// anchor conversion stay with the host; sizing, placement and clamping are
  /// pure geometry so they can be reused without a mounted surface.
  @MainActor enum PresentationLayout {
    static func cardFrame(
      configuration: PresentationConfiguration,
      bounds: CGRect,
      anchorRect: CGRect?,
      measureIntrinsicHeight: (CGFloat, CGFloat) -> CGFloat
    ) -> CGRect {
      let availableWidth = max(1, bounds.width - 2 * configuration.horizontalInset)
      let availableHeight = max(
        1,
        min(
          bounds.height - 2 * configuration.verticalInset,
          bounds.height * configuration.maxHeightFraction))
      let width: CGFloat
      let height: CGFloat
      let origin: CGPoint

      switch configuration.sizing {
      case .fixed(let size):
        width = min(max(1, size.width), max(1, bounds.width - 2 * configuration.horizontalInset))
        height = min(max(1, size.height), availableHeight)
        origin = position(
          configuration.position, size: CGSize(width: width, height: height), in: bounds,
          anchorRect: anchorRect)
      case .fill(let inset):
        width = max(1, bounds.width - 2 * inset)
        height = max(1, bounds.height - 2 * inset)
        origin = CGPoint(x: inset, y: inset)
      case .intrinsic(let minWidth, let maxWidth, let minHeight, let maxHeight):
        let cap = maxWidth.isFinite ? min(maxWidth, availableWidth) : availableWidth
        width = min(availableWidth, max(minWidth, cap))
        let heightCap = min(maxHeight, availableHeight)
        var measured = measureIntrinsicHeight(width, heightCap)
        if measured <= 0 { measured = min(44, heightCap) }
        height = min(heightCap, max(minHeight, measured))
        origin = position(
          configuration.position, size: CGSize(width: width, height: height), in: bounds,
          anchorRect: anchorRect)
      }

      return CGRect(
        x: round(origin.x), y: round(origin.y),
        width: max(1, round(width)), height: max(1, round(height)))
    }

    private static func position(
      _ position: PresentationPosition,
      size: CGSize,
      in bounds: CGRect,
      anchorRect: CGRect?
    ) -> CGPoint {
      let safe = bounds.insetBy(dx: 6, dy: 6)
      switch position {
      case .centered:
        return CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
      case .top(let padding):
        let y = bounds.height - padding - size.height
        return CGPoint(
          x: (bounds.width - size.width) / 2,
          y: max(safe.minY, min(y, bounds.height - size.height)))
      case .bottom(let inset):
        return CGPoint(x: (bounds.width - size.width) / 2, y: max(safe.minY, inset))
      case .fill:
        return .zero
      case .anchored(let edge, let gap):
        guard let anchorRect else {
          let y = bounds.height - 64 - size.height
          return CGPoint(
            x: (bounds.width - size.width) / 2,
            y: max(safe.minY, min(y, bounds.height - size.height)))
        }
        var origin: CGPoint
        switch edge {
        case .bottom:
          var y = anchorRect.minY - gap - size.height
          if y < safe.minY { y = anchorRect.maxY + gap }
          origin = CGPoint(x: anchorRect.maxX - size.width, y: y)
        case .top:
          var y = anchorRect.maxY + gap
          if y + size.height > safe.maxY { y = anchorRect.minY - gap - size.height }
          origin = CGPoint(x: anchorRect.maxX - size.width, y: y)
        case .leading:
          origin = CGPoint(x: anchorRect.maxX + gap, y: anchorRect.maxY - size.height)
        case .trailing:
          origin = CGPoint(x: anchorRect.minX - gap - size.width, y: anchorRect.maxY - size.height)
        }
        origin.x = min(max(origin.x, safe.minX), max(safe.minX, safe.maxX - size.width))
        origin.y = min(max(origin.y, safe.minY), max(safe.minY, safe.maxY - size.height))
        return origin
      }
    }
  }
#endif
