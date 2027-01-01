import SwiftUI

#if os(macOS)
  import AppKit
#endif

private struct TooltipBubbleSizeKey: PreferenceKey {
  static let defaultValue: CGSize = .zero
  static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
    let next = nextValue()
    if next != .zero {
      value = next
    }
  }
}

/// Window-level SwiftUI overlay that renders the active tooltip above all clipped scroll views,
/// split-view sidebars, and toolbars without stealing keyboard focus or blocking underlying clicks.
struct TooltipHostOverlay: View {
  let coordinator: TooltipCoordinator

  @SwiftUI.State private var measuredSize: CGSize = .zero
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { proxy in
      // Embedded editor hosting views can extend under the window title bar.
      // Solve in the same space as the triggers, then position locally in this overlay.
      let bounds = proxy.frame(in: .global)
      ZStack(alignment: .topLeading) {
        #if os(macOS)
          MacTooltipWindowRegistrar(coordinator: coordinator, container: bounds)
            .frame(width: bounds.width, height: bounds.height)
            .allowsHitTesting(false)
        #endif
        if let request = coordinator.phase.visibleRequest {
          #if os(macOS)
            MacTooltipOverlay(request: request, container: bounds, coordinator: coordinator)
              .frame(width: bounds.width, height: bounds.height)
              .transition(.opacity)
              .id(request.id)
          #else
          let effectiveSize = measuredSize == .zero
            ? CGSize(width: TooltipStyle.maxWidth, height: TooltipStyle.estimatedHeight)
            : measuredSize
          let resolved = TooltipPlacementSolver.resolve(
            anchorRect: request.anchorRect,
            tooltipSize: effectiveSize,
            containerBounds: bounds,
            preferred: request.content.preferredPlacement
          )

          TooltipBubble(
            content: request.content,
            onHoverChanged: { hovering in
              coordinator.setBubbleHovered(hovering)
            }
          )
          .background(
            GeometryReader { bubbleProxy in
              Color.clear.preference(key: TooltipBubbleSizeKey.self, value: bubbleProxy.size)
            }
          )
          .opacity(measuredSize == .zero ? 0 : 1)
          .position(resolved.center(in: bounds))
          .transition(.opacity)
          .id(request.id)
          #endif
        }
      }
      .frame(width: bounds.width, height: bounds.height, alignment: .topLeading)
      .onAppear {
        coordinator.updateContainerBounds(bounds)
      }
      .onChange(of: bounds) { _, newBounds in
        coordinator.updateContainerBounds(newBounds)
      }
    }
    .onPreferenceChange(TooltipBubbleSizeKey.self) { size in
      if size != .zero, size != measuredSize {
        measuredSize = size
      }
    }
    .onChange(of: coordinator.phase.visibleRequest?.id) { _, _ in
      measuredSize = .zero
    }
    .animation(
      coordinator.phase.isVisible
        ? .easeOut(duration: reduceMotion ? 0.01 : coordinator.policy.fadeInDuration)
        : .easeOut(duration: reduceMotion ? 0.01 : coordinator.policy.fadeOutDuration),
      value: coordinator.phase.visibleRequest?.id
    )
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

/// Keeps the window's `TooltipCoordinator` registered for AppKit views even while no tooltip is visible.
private struct MacTooltipWindowRegistrar: NSViewRepresentable {
  let coordinator: TooltipCoordinator
  let container: CGRect

  func makeNSView(context: Context) -> Anchor { Anchor() }
  func updateNSView(_ view: Anchor, context: Context) {
    view.update(coordinator: coordinator, container: container)
  }
  static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.unregister() }

  final class Anchor: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    private weak var coordinator: TooltipCoordinator?
    private weak var registeredWindow: NSWindow?
    private var container: CGRect = .zero

    func update(coordinator: TooltipCoordinator, container: CGRect) {
      self.coordinator = coordinator
      self.container = container
      sync()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      sync()
    }

    func unregister() {
      if let registeredWindow, let coordinator {
        HaruWindowTooltips.unregister(window: registeredWindow, coordinator: coordinator, overlay: self)
      }
      registeredWindow = nil
    }

    private func sync() {
      if let registeredWindow, registeredWindow !== window, let coordinator {
        HaruWindowTooltips.unregister(window: registeredWindow, coordinator: coordinator, overlay: self)
        self.registeredWindow = nil
      }
      if let window, let coordinator {
        HaruWindowTooltips.register(window: window, coordinator: coordinator, overlay: self, container: container)
        registeredWindow = window
      }
    }
  }
}

/// Measure and position only the active bubble. The overlay is transparent to
/// hit testing, including clicks through the area occupied by its shadow.
private struct MacTooltipOverlay: NSViewRepresentable {
  let request: TooltipRequest
  let container: CGRect
  let coordinator: TooltipCoordinator

  func makeNSView(context: Context) -> Overlay { Overlay() }
  func updateNSView(_ view: Overlay, context: Context) {
    let maxWidth = min(TooltipStyle.maxWidth, max(1, container.width - 16))
    let colorScheme = context.environment.colorScheme
    let content = TooltipBubble(content: request.content)
      .environment(\.haruCommandRegistry, context.environment.haruCommandRegistry)
      .environment(\.colorScheme, colorScheme)
      .padding(Overlay.margin)
    view.place(
      AnyView(content),
      request: request,
      container: container,
      maxWidth: maxWidth,
      colorScheme: colorScheme,
      coordinator: coordinator
    )
  }

  final class Overlay: NSView {
    static let margin = TooltipStyle.shadowRadius * 2
    private var bubble: NSHostingView<AnyView>?
    /// `sizingOptions = []` keeps the rendered host manually positioned, but
    /// leaves `NSHostingView.fittingSize` at zero. A controller answers
    /// `sizeThatFits(in:)` for the proposed width instead.
    private var sizer: NSHostingController<AnyView>?
    private var area: NSTrackingArea?
    private weak var coordinator: TooltipCoordinator?
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func place(
      _ content: AnyView,
      request: TooltipRequest,
      container: CGRect,
      maxWidth: CGFloat,
      colorScheme: ColorScheme,
      coordinator: TooltipCoordinator
    ) {
      self.coordinator = coordinator
      let host: NSHostingView<AnyView>
      if let bubble {
        host = bubble
        host.rootView = content
      } else {
        host = NSHostingView(rootView: content)
        host.sizingOptions = []
        bubble = host
        addSubview(host)
      }
      host.appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
      let pad = Self.margin
      let measure: NSHostingController<AnyView>
      if let sizer {
        measure = sizer
        measure.rootView = content
      } else {
        measure = NSHostingController(rootView: content)
        sizer = measure
      }
      let fitted = measure.sizeThatFits(in: CGSize(width: maxWidth + 2 * pad, height: 10_000))
      let tooltipSize = CGSize(
        width: min(maxWidth, max(1, ceil(fitted.width - 2 * pad))),
        height: max(1, ceil(fitted.height - 2 * pad))
      )
      let result = TooltipPlacementSolver.resolve(
        anchorRect: request.anchorRect,
        tooltipSize: tooltipSize,
        containerBounds: container,
        preferred: request.content.preferredPlacement
      )
      let rect = result.frame.offsetBy(dx: -container.minX, dy: -container.minY)
      let hostFrame = rect.insetBy(dx: -pad, dy: -pad)
      if host.frame != hostFrame { host.frame = hostFrame }
      host.layoutSubtreeIfNeeded()
      if area?.rect != rect {
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: rect, options: [.activeInKeyWindow, .mouseEnteredAndExited],
          owner: self, userInfo: nil)
        addTrackingArea(next)
        area = next
      }
    }

    override func mouseEntered(with event: NSEvent) { coordinator?.setBubbleHovered(true) }
    override func mouseExited(with event: NSEvent) { coordinator?.setBubbleHovered(false) }
  }
}
#endif
