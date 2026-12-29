import CoreGraphics

/// Resolved tooltip frame and chosen side inside the window-level presentation host.
struct TooltipResolvedPlacement: Equatable, Sendable {
  let frame: CGRect
  let edge: TooltipPlacement

  var origin: CGPoint { frame.origin }
  func center(in overlay: CGRect) -> CGPoint {
    CGPoint(x: frame.midX - overlay.minX, y: frame.midY - overlay.minY)
  }
}

/// Pure geometry solver that anchors a tooltip to its trigger rectangle, flips to an alternate
/// side when space is insufficient, and clamps the final frame inside the presentation bounds.
enum TooltipPlacementSolver {
  static let defaultAnchorSpacing: CGFloat = 7
  static let defaultEdgeInset: CGFloat = 8

  static func resolve(
    anchorRect: CGRect,
    tooltipSize: CGSize,
    containerBounds: CGRect,
    preferred: TooltipPlacement = .automatic,
    spacing: CGFloat = defaultAnchorSpacing,
    edgeInset: CGFloat = defaultEdgeInset
  ) -> TooltipResolvedPlacement {
    let usable = containerBounds.insetBy(dx: edgeInset, dy: edgeInset)
    guard usable.width > 0, usable.height > 0 else {
      let origin = CGPoint(
        x: anchorRect.midX - tooltipSize.width / 2,
        y: anchorRect.maxY + spacing
      )
      return TooltipResolvedPlacement(
        frame: CGRect(origin: origin, size: tooltipSize),
        edge: preferred == .automatic ? .bottom : preferred
      )
    }

    let order = candidateOrder(for: preferred)

    // 1. Prefer the first candidate edge that fits cleanly without overlapping the anchor.
    for edge in order {
      let candidate = rawFrame(
        for: edge,
        anchorRect: anchorRect,
        tooltipSize: tooltipSize,
        spacing: spacing
      )
      if fitsAlongPrimaryAxis(candidate, edge: edge, usable: usable) {
        let clamped = clamp(candidate, inside: usable)
        if !clamped.intersects(anchorRect) {
          return TooltipResolvedPlacement(frame: clamped, edge: edge)
        }
      }
    }

    // 2. Fallback: pick the edge with the most available space along its primary axis, then clamp.
    let bestEdge = order.max { lhs, rhs in
      availableSpace(for: lhs, anchorRect: anchorRect, usable: usable)
        < availableSpace(for: rhs, anchorRect: anchorRect, usable: usable)
    } ?? .bottom

    let fallback = rawFrame(
      for: bestEdge,
      anchorRect: anchorRect,
      tooltipSize: tooltipSize,
      spacing: spacing
    )
    return TooltipResolvedPlacement(
      frame: clamp(fallback, inside: usable),
      edge: bestEdge
    )
  }

  /// Returns `true` when the anchor rectangle is geometrically valid and at least partially
  /// visible inside the host's container bounds.
  static func isAnchorValid(_ anchorRect: CGRect, in containerBounds: CGRect) -> Bool {
    guard anchorRect.width > 0.5, anchorRect.height > 0.5,
      anchorRect.origin.x.isFinite, anchorRect.origin.y.isFinite,
      anchorRect.size.width.isFinite, anchorRect.size.height.isFinite
    else {
      return false
    }
    if containerBounds.isEmpty {
      return true
    }
    return containerBounds.intersects(anchorRect)
  }

  // MARK: - Helpers

  private static func candidateOrder(for preferred: TooltipPlacement) -> [TooltipPlacement] {
    switch preferred {
    case .automatic:
      [.bottom, .top, .trailing, .leading]
    case .top:
      [.top, .bottom, .trailing, .leading]
    case .bottom:
      [.bottom, .top, .trailing, .leading]
    case .leading:
      [.leading, .trailing, .bottom, .top]
    case .trailing:
      [.trailing, .leading, .bottom, .top]
    }
  }

  private static func rawFrame(
    for edge: TooltipPlacement,
    anchorRect: CGRect,
    tooltipSize: CGSize,
    spacing: CGFloat
  ) -> CGRect {
    let origin: CGPoint
    switch edge {
    case .top:
      origin = CGPoint(
        x: anchorRect.midX - tooltipSize.width / 2,
        y: anchorRect.minY - spacing - tooltipSize.height
      )
    case .bottom, .automatic:
      origin = CGPoint(
        x: anchorRect.midX - tooltipSize.width / 2,
        y: anchorRect.maxY + spacing
      )
    case .leading:
      origin = CGPoint(
        x: anchorRect.minX - spacing - tooltipSize.width,
        y: anchorRect.midY - tooltipSize.height / 2
      )
    case .trailing:
      origin = CGPoint(
        x: anchorRect.maxX + spacing,
        y: anchorRect.midY - tooltipSize.height / 2
      )
    }
    return CGRect(origin: origin, size: tooltipSize)
  }

  private static func fitsAlongPrimaryAxis(
    _ rect: CGRect,
    edge: TooltipPlacement,
    usable: CGRect
  ) -> Bool {
    switch edge {
    case .top:
      rect.minY >= usable.minY
    case .bottom, .automatic:
      rect.maxY <= usable.maxY
    case .leading:
      rect.minX >= usable.minX
    case .trailing:
      rect.maxX <= usable.maxX
    }
  }

  private static func availableSpace(
    for edge: TooltipPlacement,
    anchorRect: CGRect,
    usable: CGRect
  ) -> CGFloat {
    switch edge {
    case .top:
      anchorRect.minY - usable.minY
    case .bottom, .automatic:
      usable.maxY - anchorRect.maxY
    case .leading:
      anchorRect.minX - usable.minX
    case .trailing:
      usable.maxX - anchorRect.maxX
    }
  }

  private static func clamp(_ rect: CGRect, inside usable: CGRect) -> CGRect {
    let maxX = max(usable.minX, usable.maxX - rect.width)
    let maxY = max(usable.minY, usable.maxY - rect.height)
    let x = min(max(rect.origin.x, usable.minX), maxX)
    let y = min(max(rect.origin.y, usable.minY), maxY)
    return CGRect(origin: CGPoint(x: x, y: y), size: rect.size)
  }
}
