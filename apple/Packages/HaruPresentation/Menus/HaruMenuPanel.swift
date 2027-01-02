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
  private var placement = MenuPlacement()
  var didClose: (() -> Void)?
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  init(controller: NSViewController) {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    MenuChrome.configure(self)
    contentViewController = controller
    MenuChrome.install(in: controller.view)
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
    placement = MenuPlacement(alignment: alignment)
    appearance = view.effectiveAppearance
    MenuChrome.applyCorner(to: contentViewController?.view)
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
    let target = placement.frame(
      anchorRect: rect,
      visibleFrame: screen.visibleFrame,
      size: size,
      rightToLeft: anchor.userInterfaceLayoutDirection == .rightToLeft,
      isVisible: isVisible)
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

#endif
