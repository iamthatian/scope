#if os(macOS)
import AppKit

/// A rounded, arrowless child window for native menu content. The parent
/// tracks this panel just as it tracks a system menu, including nested menus.
@MainActor final class HaruMenuPanel: NSPanel, InteractionMenu {
  enum Alignment {
    /// Right edge (leading edge in RTL) aligns with the anchor, like a dropdown.
    case trailing
    /// Left edge (leading edge in LTR) aligns with the anchor, like a context menu.
    case leading
  }

  static let willShow = Notification.Name("HaruMenuPanelWillShow")
  private(set) weak var anchor: NSView?
  private(set) var targetSize = CGSize.zero
  private var lastTarget = CGRect.zero
  private var anchorRect = CGRect.zero
  private var alignment = Alignment.trailing
  private var below = true
  var didClose: (() -> Void)?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  init(controller: NSViewController) {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isReleasedWhenClosed = false
    isOpaque = false
    backgroundColor = .clear
    hasShadow = true
    level = .popUpMenu
    isMovable = false
    contentViewController = controller
    let root = controller.view
    root.wantsLayer = true
    root.layer?.cornerCurve = .continuous
    root.layer?.cornerRadius = HaruMetrics.Menu.cornerRadius
    root.layer?.masksToBounds = true
    let border = MenuBorderView(frame: root.bounds)
    border.autoresizingMask = [.width, .height]
    border.setAccessibilityElement(false)
    root.addSubview(border)
  }

  /// Presents the panel anchored to a view's bounds with trailing alignment.
  func show(from view: NSView, size: CGSize) {
    show(from: view, rect: view.bounds, size: size, alignment: .trailing)
  }

  /// Presents the panel anchored to a point in `view`.
  func show(from view: NSView, at point: CGPoint, size: CGSize, alignment: Alignment = .leading) {
    show(from: view, rect: CGRect(origin: point, size: CGSize(width: 1, height: 1)), size: size,
      alignment: alignment)
  }

  /// Presents the panel anchored to a rect in `view`'s coordinate space.
  func show(from view: NSView, rect: CGRect, size: CGSize, alignment: Alignment = .trailing) {
    guard let owner = view.window else { return }
    anchor = view
    anchorRect = rect
    self.alignment = alignment
    appearance = view.effectiveAppearance
    contentViewController?.view.layer?.cornerRadius = HaruMetrics.Menu.cornerRadius
    position(size: size, animated: false)
    owner.interaction.beginTracking(self)
    owner.addChildWindow(self, ordered: .above)
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(dismiss), name: NSWindow.willCloseNotification, object: owner)
    center.addObserver(self, selector: #selector(dismiss), name: NSWindow.willMiniaturizeNotification, object: owner)
    center.addObserver(self, selector: #selector(dismiss), name: NSApplication.didResignActiveNotification, object: nil)
    center.addObserver(self, selector: #selector(activated(_:)), name: NSWindow.didBecomeKeyNotification, object: nil)
    center.post(name: Self.willShow, object: self)
    makeKeyAndOrderFront(nil)
  }

  @objc private func activated(_ notification: Notification) {
    guard let window = notification.object as? NSWindow, window !== parent else { return }
    var ancestor: NSWindow? = window
    while let current = ancestor {
      if current === self { return }
      ancestor = current.parent
    }
    close()
  }

  func position(size: CGSize, animated: Bool) {
    guard let anchor, let owner = anchor.window, let screen = owner.screen ?? NSScreen.main else { return }
    let rect = owner.convertToScreen(anchor.convert(anchorRect, to: nil))
    let area = screen.visibleFrame.insetBy(dx: HaruMetrics.Menu.padding, dy: HaruMetrics.Menu.padding)
    let gap = HaruMetrics.Menu.padding
    if !isVisible {
      below = rect.minY - area.minY >= size.height + gap || rect.minY - area.minY >= area.maxY - rect.maxY
    }
    let rtl = anchor.userInterfaceLayoutDirection == .rightToLeft
    let left: CGFloat
    switch alignment {
    case .trailing: left = rtl ? rect.minX : rect.maxX - size.width
    case .leading: left = rtl ? rect.maxX - size.width : rect.minX
    }
    let bottom = below ? rect.minY - gap - size.height : rect.maxY + gap
    let target = CGRect(x: min(max(left, area.minX), area.maxX - size.width),
      y: min(max(bottom, area.minY), area.maxY - size.height), width: size.width, height: size.height)
    guard target != lastTarget else { return }
    let resize = size != targetSize
    targetSize = size
    lastTarget = target
    if resize && animated && isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let motion = HaruMotion.interactive(reduceMotion: false)
      NSAnimationContext.runAnimationGroup { context in
        context.duration = motion.duration
        if let timing = motion.timingFunction { context.timingFunction = timing }
        animator().setFrame(target, display: true)
      }
    } else { setFrame(target, display: true) }
  }

  override func sendEvent(_ event: NSEvent) {
    if interaction.dismissOutsideMenu(event) || interaction.consumeEscape(event) { return }
    super.sendEvent(event)
  }

  override func cancelOperation(_ sender: Any?) { close() }
  @objc private func dismiss() { close() }

  override func close() {
    guard let owner = parent else { return }
    NotificationCenter.default.removeObserver(self)
    for case let child as HaruMenuPanel in childWindows ?? [] { child.close() }
    owner.removeChildWindow(self)
    owner.interaction.endTracking(self)
    anchor = nil
    anchorRect = .zero
    super.close()
    if let parent = owner as? HaruMenuPanel, parent.isVisible { parent.makeKey() }
    let done = didClose
    didClose = nil
    done?()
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
    let path = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: radius, yRadius: radius)
    path.lineWidth = width
    effectiveAppearance.performAsCurrentDrawingAppearance {
      HaruColors.menuBorder.setStroke()
    }
    path.stroke()
  }
}
#endif
