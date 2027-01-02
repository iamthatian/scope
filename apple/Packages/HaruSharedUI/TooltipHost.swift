import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// The same transparent presentation anchor carries window-local suggestions and tooltips.
private struct TooltipHostOverlay: View {
  let coordinator: TooltipCoordinator
  @Environment(\.haruCommandRegistry) private var registry
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var scheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.layoutDirection) private var direction
  #if os(iOS)
  @Environment(\.dynamicTypeSize) private var typeSize
  #endif

  var body: some View {
    GeometryReader { proxy in
      let bounds = proxy.frame(in: .global)
      let request = coordinator.phase.visibleRequest
      let item = request?.content.resolved(using: registry ?? .shared)
      let dark = scheme == .dark
      let highContrast = contrast == .increased
      let rtl = direction == .rightToLeft
      let animate = !reduceMotion
      #if os(iOS)
      let _ = typeSize
      #endif
      PresentationAnchorView { anchor in
        let layer: TooltipOverlay
        if let existing = anchor.subviews.first as? TooltipOverlay {
          layer = existing
        } else {
          layer = TooltipOverlay(frame: anchor.bounds)
          #if os(macOS)
          layer.autoresizingMask = [.width, .height]
          #else
          layer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
          #endif
          anchor.addSubview(layer)
        }
        layer.update(coordinator: coordinator, request: request, item: item, container: bounds,
          dark: dark, contrast: highContrast, rtl: rtl, animate: animate)
      }
      .frame(width: bounds.width, height: bounds.height)
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .onChange(of: bounds, initial: true) { _, current in
        coordinator.updateContainerBounds(current)
      }
    }
  }
}

/// Installs a window-scoped `TooltipCoordinator` and its overlay host at a window or
/// presentation root, coordinating dismissal with window focus, Escape key, drag sessions,
/// and competing popovers.
struct HaruTooltipHostModifier: ViewModifier {
  @SwiftUI.State private var coordinator: TooltipCoordinator
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.haruPresentationCoordinator) private var presentationCoordinator

  init(coordinator: TooltipCoordinator? = nil) {
    _coordinator = SwiftUI.State(initialValue: coordinator ?? TooltipCoordinator())
  }

  func body(content: Content) -> some View {
    content
      #if os(macOS)
        .haruKeyboardFocus()
      #endif
      .environment(\.haruTooltipCoordinator, coordinator)
      .overlay {
        TooltipHostOverlay(coordinator: coordinator)
          .zIndex(9_500)
      }
      .onChange(of: scenePhase) { _, phase in
        if phase != .active {
          coordinator.dismiss(reason: .windowInactive)
        }
      }
      .onChange(of: presentationCoordinator?.activePeerID) { _, activePeerID in
        if activePeerID != nil {
          coordinator.dismiss(reason: .competingPresentation)
        }
      }
      .onChange(of: DragSessionCoordinator.shared.isDragging) { _, isDragging in
        if isDragging {
          coordinator.dismiss(reason: .dragStarted)
        }
      }
      #if os(macOS)
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
        ) { _ in
          coordinator.dismiss(reason: .windowInactive)
        }
      #endif
      .onDisappear { coordinator.dismiss(reason: .windowInactive) }
  }
}

extension View {
  /// Installs a window-scoped Haru tooltip host and coordinator at this window or presentation root.
  @ViewBuilder func haruTooltipHost(_ coordinator: TooltipCoordinator? = nil) -> some View {
    #if os(iOS)
      if UIDevice.current.userInterfaceIdiom == .pad {
        modifier(HaruTooltipHostModifier(coordinator: coordinator))
      } else {
        self
      }
    #else
      modifier(HaruTooltipHostModifier(coordinator: coordinator))
    #endif
  }
}

#if os(macOS)
/// Window-level registry so native AppKit views (cells, toolbars, buttons)
/// inside a window can route hover tooltips to the same themed SwiftUI
/// `TooltipCoordinator` instead of falling back to native `NSView.toolTip`.
@MainActor enum HaruWindowTooltips {
  private struct Entry {
    weak var coordinator: TooltipCoordinator?
    weak var overlay: NSView?
    var container: CGRect
  }

  private final class Registry: WindowHelp {
    var entries: [Entry] = []

    func eligible(in window: NSWindow) -> Entry? {
      entries.first {
        guard let overlay = $0.overlay, overlay.window === window, $0.coordinator != nil else { return false }
        return window.interaction.permits(.tooltip, overlay)
      }
    }
    func suspendHelp() {
      for entry in entries { entry.coordinator?.dismiss(reason: .competingPresentation) }
    }
    func pressedPointer() {
      for entry in entries { entry.coordinator?.dismiss(reason: .activated) }
    }
    func cancelHelp() -> Bool {
      guard let active = entries.compactMap(\.coordinator).first(where: { $0.phase.isVisible }) else { return false }
      active.dismiss(reason: .escape)
      return true
    }
  }

  private static func entry(in window: NSWindow) -> Entry? {
    (window.interaction.help as? Registry)?.eligible(in: window)
  }

  static func register(window: NSWindow, coordinator: TooltipCoordinator, overlay: NSView, container: CGRect) {
    let registry = window.interaction.help as? Registry ?? Registry()
    window.interaction.help = registry
    registry.entries.removeAll { $0.overlay == nil || $0.coordinator == nil }
    let entry = Entry(coordinator: coordinator, overlay: overlay, container: container)
    if let index = registry.entries.firstIndex(where: { $0.overlay === overlay }) {
      registry.entries[index] = entry
    } else {
      registry.entries.append(entry)
    }
    coordinator.eligible = { [weak window, weak overlay] in
      guard let window, let overlay else { return false }
      return Self.entry(in: window)?.overlay === overlay
    }
  }

  static func unregister(window: NSWindow, coordinator: TooltipCoordinator, overlay: NSView) {
    guard let registry = window.interaction.help as? Registry else { return }
    registry.entries.removeAll { $0.overlay === overlay && $0.coordinator === coordinator }
    coordinator.dismiss(reason: .anchorInvalidated)
  }

  static func coordinator(for window: NSWindow?) -> TooltipCoordinator? {
    guard let window else { return nil }
    return entry(in: window)?.coordinator
  }

  static func anchorRect(
    for localRect: CGRect, in view: NSView, targetWindow: NSWindow
  ) -> CGRect? {
    guard let sourceWindow = view.window else { return nil }
    let screen = sourceWindow.convertToScreen(view.convert(localRect, to: nil))
    if let entry = entry(in: targetWindow), let overlay = entry.overlay,
      overlay.window === targetWindow
    {
      let inOverlay = overlay.convert(targetWindow.convertFromScreen(screen), from: nil)
      return inOverlay.offsetBy(dx: entry.container.minX, dy: entry.container.minY)
    }
    guard let root = targetWindow.contentView else { return nil }
    var rect = root.convert(targetWindow.convertFromScreen(screen), from: nil)
    if !root.isFlipped {
      rect.origin.y = root.bounds.maxY - rect.maxY
    }
    return rect
  }

  static func anchorRect(for localRect: CGRect, in view: NSView) -> CGRect? {
    guard let window = view.window else { return nil }
    if let entry = entry(in: window), let overlay = entry.overlay, overlay.window === window {
      let inOverlay = view.convert(localRect, to: overlay)
      return inOverlay.offsetBy(dx: entry.container.minX, dy: entry.container.minY)
    }
    guard let root = window.contentView else { return nil }
    var rect = view.convert(localRect, to: root)
    if !root.isFlipped {
      rect.origin.y = root.bounds.maxY - rect.maxY
    }
    return rect
  }
}

extension NSView {
  /// Requests a themed Haru tooltip anchored to `localRect` (defaulting to `bounds`)
  /// using the window's `TooltipCoordinator`. Returns `true` when handled.
  @discardableResult
  @MainActor func haruRequestTooltip(
    id: AnyHashable,
    content: HaruTooltipContent,
    in localRect: CGRect? = nil,
    groupID: String? = nil,
    coordinator overrideCoordinator: TooltipCoordinator? = nil
  ) -> Bool {
    guard window?.interaction.permits(.tooltip, self) == true, !content.isEmpty else {
      haruInvalidateTooltip(id: id, coordinator: overrideCoordinator)
      return false
    }
    let coordinator = overrideCoordinator ?? HaruWindowTooltips.coordinator(for: window)
    guard let coordinator, let anchor = HaruWindowTooltips.anchorRect(for: localRect ?? bounds, in: self) else {
      return false
    }
    if toolTip != nil { toolTip = nil }
    coordinator.request(id: id, content: content, anchorRect: anchor, groupID: groupID)
    return true
  }

  @MainActor func haruExitTooltip(id: AnyHashable, coordinator overrideCoordinator: TooltipCoordinator? = nil) {
    (overrideCoordinator ?? HaruWindowTooltips.coordinator(for: window))?.pointerExited(id: id)
  }

  @MainActor func haruInvalidateTooltip(id: AnyHashable, coordinator overrideCoordinator: TooltipCoordinator? = nil) {
    (overrideCoordinator ?? HaruWindowTooltips.coordinator(for: window))?.invalidateTrigger(id: id)
  }

  @MainActor func haruDismissTooltips(reason: TooltipDismissReason = .competingPresentation) {
    HaruWindowTooltips.coordinator(for: window)?.dismiss(reason: reason)
  }
}

/// Borderless AppKit button that routes hover tooltips through Haru's window coordinator
/// instead of installing a native `toolTip` help tag.
@MainActor class HaruTooltipNSButton: NSButton {
  var haruTip: HaruTooltipContent? {
    didSet {
      if inside {
        if let haruTip { _ = haruRequestTooltip(id: tipID, content: haruTip, in: bounds) }
        else { haruExitTooltip(id: tipID) }
      }
    }
  }
  private let tipID = UUID()
  private var inside = false
  private var tracking: NSTrackingArea?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
  }
  required init?(coder: NSCoder) { nil }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }
  override func mouseEntered(with event: NSEvent) {
    inside = true
    super.mouseEntered(with: event)
    if let haruTip { _ = haruRequestTooltip(id: tipID, content: haruTip, in: bounds) }
  }
  override func mouseExited(with event: NSEvent) {
    inside = false
    super.mouseExited(with: event)
    haruExitTooltip(id: tipID)
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if window != nil, newWindow == nil {
      inside = false
      haruInvalidateTooltip(id: tipID)
    }
    super.viewWillMove(toWindow: newWindow)
  }
}
#endif

#if os(macOS)
private typealias TooltipSurface = NSView
#else
private typealias TooltipSurface = UIView
#endif

/// Presentation is local to the registered anchor. Only the small bubble draws,
/// and the pointer continues to reach the underlying window during fade-out.
private final class TooltipOverlay: TooltipSurface {
  private weak var coordinator: TooltipCoordinator?
  private var container = CGRect.zero
  private var activeID: AnyHashable?
  private var bubble: Drawing?
  private var hoverRect = CGRect.null

  #if os(macOS)
  private var area: NSTrackingArea?
  private weak var registeredWindow: NSWindow?
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewWillMove(toWindow next: NSWindow?) {
    if let registeredWindow, registeredWindow !== next, let coordinator {
      HaruWindowTooltips.unregister(window: registeredWindow, coordinator: coordinator, overlay: self)
      self.registeredWindow = nil
    }
    super.viewWillMove(toWindow: next)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    register()
  }

  private func register() {
    guard let window, let coordinator else { return }
    HaruWindowTooltips.register(window: window, coordinator: coordinator, overlay: self, container: container)
    registeredWindow = window
  }

  override func mouseEntered(with event: NSEvent) { coordinator?.setBubbleHovered(true) }
  override func mouseExited(with event: NSEvent) { coordinator?.setBubbleHovered(false) }
  #else
  private lazy var hover = UIHoverGestureRecognizer(target: self, action: #selector(moved))
  private var inside = false

  override func willMove(toWindow newWindow: UIWindow?) {
    if window !== newWindow { hover.view?.removeGestureRecognizer(hover) }
    super.willMove(toWindow: newWindow)
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    trackHover()
  }

  private func trackHover() {
    if hoverRect.isNull || window == nil {
      hover.view?.removeGestureRecognizer(hover)
      inside = false
    } else if hover.view !== window {
      hover.cancelsTouchesInView = false
      window?.addGestureRecognizer(hover)
    }
  }

  @objc private func moved(_ gesture: UIHoverGestureRecognizer) {
    let hovering = (gesture.state == .began || gesture.state == .changed)
      && hoverRect.contains(gesture.location(in: self))
    guard hovering != inside else { return }
    inside = hovering
    coordinator?.setBubbleHovered(hovering)
  }
  #endif

  private func track(_ rect: CGRect) {
    guard rect != hoverRect else { return }
    hoverRect = rect
    #if os(macOS)
    if let area { removeTrackingArea(area); self.area = nil }
    guard !rect.isNull else { return }
    let next = NSTrackingArea(rect: rect, options: [.activeInKeyWindow, .mouseEnteredAndExited], owner: self, userInfo: nil)
    addTrackingArea(next)
    area = next
    #else
    trackHover()
    #endif
  }

  func update(coordinator: TooltipCoordinator, request: TooltipRequest?, item: HaruTooltipContent?,
    container: CGRect, dark: Bool, contrast: Bool, rtl: Bool, animate: Bool) {
    #if os(macOS)
    if let previous = self.coordinator, previous !== coordinator, let registeredWindow {
      HaruWindowTooltips.unregister(window: registeredWindow, coordinator: previous, overlay: self)
    }
    #endif
    self.coordinator = coordinator
    self.container = container
    #if os(macOS)
    register()
    #else
    isUserInteractionEnabled = false
    backgroundColor = .clear
    #endif

    if activeID != request?.id, let old = bubble {
      bubble = nil
      activeID = nil
      track(.null)
      old.dismiss(duration: animate ? coordinator.policy.fadeOutDuration : 0)
    }
    guard let request, let item else { return }
    let layout = TooltipBubble(item, maxWidth: container.width - 2 * TooltipPlacementSolver.defaultEdgeInset,
      dark: dark, contrast: contrast, rtl: rtl)
    let position = TooltipPlacementSolver.resolve(anchorRect: request.anchorRect, tooltipSize: layout.size,
      containerBounds: container, preferred: item.preferredPlacement)
    let rect = position.frame.offsetBy(dx: -container.minX, dy: -container.minY)
    let drawing = bubble ?? Drawing(frame: .zero)
    drawing.frame = rect.insetBy(dx: -TooltipBubble.margin, dy: -TooltipBubble.margin)
    drawing.layoutData = layout
    #if os(macOS)
    drawing.wantsLayer = true
    drawing.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    drawing.needsDisplay = true
    #else
    drawing.backgroundColor = .clear
    drawing.overrideUserInterfaceStyle = dark ? .dark : .light
    drawing.setNeedsDisplay()
    #endif
    if drawing.superview == nil {
      addSubview(drawing)
      if animate { drawing.reveal(duration: coordinator.policy.fadeInDuration) }
    }
    bubble = drawing
    activeID = request.id
    track(rect)
  }

  private final class Drawing: TooltipSurface {
    var layoutData: TooltipBubble?
    private let origin = CGPoint(x: TooltipBubble.margin, y: TooltipBubble.margin)

    #if os(macOS)
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      layoutData?.draw(in: context, at: origin)
    }
    #else
    override func draw(_ rect: CGRect) {
      guard let context = UIGraphicsGetCurrentContext() else { return }
      layoutData?.draw(in: context, at: origin)
    }
    #endif

    func reveal(duration: TimeInterval) {
      #if os(macOS)
      alphaValue = 0
      NSAnimationContext.runAnimationGroup { context in
        context.duration = duration
        animator().alphaValue = 1
      }
      #else
      alpha = 0
      UIView.animate(withDuration: duration) { self.alpha = 1 }
      #endif
    }

    func dismiss(duration: TimeInterval) {
      guard duration > 0 else { removeFromSuperview(); return }
      #if os(macOS)
      NSAnimationContext.runAnimationGroup { context in
        context.duration = duration
        animator().alphaValue = 0
      } completionHandler: { [weak self] in self?.removeFromSuperview() }
      #else
      UIView.animate(withDuration: duration, animations: { self.alpha = 0 }) { _ in self.removeFromSuperview() }
      #endif
    }
  }
}
