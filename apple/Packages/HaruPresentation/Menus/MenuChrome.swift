#if os(macOS)
  import AppKit

  /// Installs the shared chrome for menu panels: nonactivating panel behavior,
  /// rounded content clipping and the one-physical-pixel menu border.
  @MainActor enum MenuChrome {
    static func configure(_ panel: HaruMenuPanel) {
      panel.isReleasedWhenClosed = false
      panel.isOpaque = false
      panel.backgroundColor = .clear
      panel.hasShadow = true
      panel.level = .popUpMenu
      panel.isMovable = false
    }

    static func install(in root: NSView) {
      root.wantsLayer = true
      root.layer?.cornerCurve = .continuous
      applyCorner(to: root)
      root.layer?.masksToBounds = true
      let border = MenuBorderView(frame: root.bounds)
      border.autoresizingMask = [.width, .height]
      border.setAccessibilityElement(false)
      root.addSubview(border)
    }

    static func applyCorner(to root: NSView?) {
      root?.layer?.cornerRadius = HaruMetrics.Menu.cornerRadius
    }
  }

  /// Draws the shared one-physical-pixel menu outline in the current appearance
  /// and backing scale. It never participates in hit testing.
  private final class MenuBorderView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsDisplay = true
    }
    override func viewDidChangeBackingProperties() {
      super.viewDidChangeBackingProperties()
      needsDisplay = true
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
      guard bounds.width > 0, bounds.height > 0 else { return }
      let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
      let width = HaruMetrics.borderWidth / max(1, scale)
      let inset = width / 2
      let radius = max(0, HaruMetrics.Menu.cornerRadius - inset)
      let path = NSBezierPath(
        roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
      path.lineWidth = width
      effectiveAppearance.performAsCurrentDrawingAppearance {
        HaruColors.menuBorder.setStroke()
      }
      path.stroke()
    }
  }
#endif
