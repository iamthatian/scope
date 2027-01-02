#if os(macOS)
import AppKit

/// A rounded, arrowless child window for native menu content. The parent
/// tracks this panel just as it tracks a system menu, including nested menus.
@MainActor final class HaruMenuPanel: NSPanel, InteractionMenu {
  static let willShow = Notification.Name("HaruMenuPanelWillShow")
  private(set) weak var anchor: NSView?
  private(set) var targetSize = CGSize.zero
  private var lastTarget = CGRect.zero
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
    root.layer?.borderWidth = 0.75
    updateBorder()
  }

  private func updateBorder() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      contentView?.layer?.borderColor = NSColor(HaruColors.borderSubtle).cgColor
    }
  }

  func show(from view: NSView, size: CGSize) {
    guard let owner = view.window else { return }
    anchor = view
    appearance = view.effectiveAppearance
    updateBorder()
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
    let rect = owner.convertToScreen(anchor.convert(anchor.bounds, to: nil))
    let area = screen.visibleFrame.insetBy(dx: 6, dy: 6)
    let gap = HaruMetrics.Menu.padding
    if !isVisible {
      below = rect.minY - area.minY >= size.height + gap || rect.minY - area.minY >= area.maxY - rect.maxY
    }
    let left = anchor.userInterfaceLayoutDirection == .rightToLeft ? rect.minX : rect.maxX - size.width
    let bottom = below ? rect.minY - gap - size.height : rect.maxY + gap
    let target = CGRect(x: min(max(left, area.minX), area.maxX - size.width),
      y: min(max(bottom, area.minY), area.maxY - size.height), width: size.width, height: size.height)
    guard target != lastTarget else { return }
    let resize = size != targetSize
    targetSize = size
    lastTarget = target
    if resize && animated && isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.16
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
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
    super.close()
    let done = didClose
    didClose = nil
    done?()
  }
}
#endif
