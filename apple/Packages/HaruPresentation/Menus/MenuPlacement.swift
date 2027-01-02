#if os(macOS)
  import AppKit

  /// Resolves a menu panel's screen frame from its anchor, visible screen area
  /// and current alignment. Keeps the initial drop direction until the panel
  /// closes so an open menu does not flip while its content resizes.
  @MainActor struct MenuPlacement {
    var alignment: HaruMenuPanel.Alignment

    private(set) var dropsBelow = true

    init(alignment: HaruMenuPanel.Alignment = .trailing) {
      self.alignment = alignment
    }

    mutating func frame(
      anchorRect: CGRect,
      visibleFrame: CGRect,
      size: CGSize,
      rightToLeft: Bool,
      isVisible: Bool
    ) -> CGRect {
      let padding = HaruMetrics.Menu.padding
      let area = visibleFrame.insetBy(dx: padding, dy: padding)
      let gap = padding
      if !isVisible {
        dropsBelow =
          anchorRect.minY - area.minY >= size.height + gap
          || anchorRect.minY - area.minY >= area.maxY - anchorRect.maxY
      }
      let left: CGFloat
      switch alignment {
      case .trailing: left = rightToLeft ? anchorRect.minX : anchorRect.maxX - size.width
      case .leading: left = rightToLeft ? anchorRect.maxX - size.width : anchorRect.minX
      }
      let bottom = dropsBelow ? anchorRect.minY - gap - size.height : anchorRect.maxY + gap
      return CGRect(
        x: min(max(left, area.minX), area.maxX - size.width),
        y: min(max(bottom, area.minY), area.maxY - size.height),
        width: size.width,
        height: size.height)
    }
  }
#endif
