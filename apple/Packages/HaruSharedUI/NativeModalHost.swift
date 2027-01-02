#if os(macOS)
  import AppKit

  extension Notification.Name {
    /// Posted by content hosted in `NativeModalHost` when its preferred presentation
    /// size changes. The notification object is the hosted content view.
    static let nativePresentationContentSizeDidChange = Notification.Name(
      "HaruNativePresentationContentSizeDidChange")
  }

  /// Content that computes its own height for a proposed width.
  @MainActor protocol NativePresentationSized: AnyObject {
    func presentationSize(forWidth width: CGFloat, maxHeight: CGFloat) -> CGSize
  }

  /// Lets a hosted content view opt out of drawing its own surface chrome when
  /// the shared presentation host supplies the card/background.
  @MainActor protocol NativePresentationHosted: AnyObject {
    var isHostedInNativePresentation: Bool { get set }
  }

  /// Tracks whether workspace commands are available for the key window.
  /// Native editing commands stay available to the field editor in the active presentation.
  @MainActor final class WorkspaceCommandAvailability: NSObject {
    private(set) var enabled = true {
      didSet {
        guard enabled != oldValue else { return }
        onChange?(enabled)
      }
    }
    var onChange: ((Bool) -> Void)?

    override init() {
      super.init()
      for name in [
        InteractionContext.ownershipChanged,
        NSWindow.didBecomeKeyNotification,
        NSWindow.didResignKeyNotification,
      ] {
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: name, object: nil)
      }
      update()
    }

    deinit {
      NotificationCenter.default.removeObserver(self)
    }

    @objc private func update() {
      #if TASKS
        // Tasks' menu belongs to its one desktop. A popover can temporarily
        // become key or leave the application without a key window.
        let window = NSApp?.windows.first { $0 is TaskWindow && $0.isVisible }
      #else
        let window = NSApp?.keyWindow ?? NSApp?.mainWindow
      #endif
      let allowed = window?.interaction.blocked != true && window?.parent?.interaction.blocked != true
      if enabled != allowed { enabled = allowed }
    }
  }

  /// Card chrome owned by the shared presentation host: surface color, corners,
  /// border, material, and shadow. Content is clipped inside the card.
  @MainActor final class NativePresentationCardView: NSView {
    private let clip = NSView()
    private let material = NSVisualEffectView()
    private(set) var content: NSView?
    private(set) var chrome = PresentationChrome.none

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
      layer?.masksToBounds = false
      clip.wantsLayer = true
      addSubview(clip)
      material.blendingMode = .behindWindow
      material.material = .popover
      material.state = .active
      material.isHidden = true
      clip.addSubview(material)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    var contentBounds: CGRect { bounds }

    func setContent(_ view: NSView?) {
      if let old = content, old !== view { old.removeFromSuperview() }
      content = view
      guard let view else { return }
      if view.superview !== clip { clip.addSubview(view) }
      view.frame = clip.bounds
      view.autoresizingMask = [.width, .height]
    }

    func apply(_ next: PresentationChrome) {
      chrome = next
      material.isHidden = !next.usesMaterial
      refreshColors()
      layer?.shadowOpacity = Float(next.shadowOpacity)
      layer?.shadowRadius = next.shadowRadius
      layer?.shadowOffset = CGSize(width: 0, height: -next.shadowOffsetY)
      layer?.shadowColor = NSColor.black.cgColor
      updateShadowPath()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refreshColors()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard window != nil else { return }
      refreshColors()
      layer?.shadowOpacity = Float(chrome.shadowOpacity)
      layer?.shadowRadius = chrome.shadowRadius
      layer?.shadowOffset = CGSize(width: 0, height: -chrome.shadowOffsetY)
      layer?.shadowColor = NSColor.black.cgColor
      updateShadowPath()
    }

    override func layout() {
      super.layout()
      clip.frame = bounds
      material.frame = clip.bounds
      content?.frame = clip.bounds
      updateShadowPath()
    }

    private func refreshColors() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        let radius = chrome.cornerRadius
        clip.layer?.cornerRadius = radius
        clip.layer?.cornerCurve = .continuous
        clip.layer?.masksToBounds =
          (chrome.surface != .none || chrome.usesMaterial) && chrome.clipsContent
        let surface: NSColor
        switch chrome.surface {
        case .none: surface = .clear
        case .surfaceBase: surface = HaruColors.surfaceBase
        case .surfacePopover: surface = HaruColors.surfacePopover
        case .surfaceSecondary: surface = HaruColors.surfaceSecondary
        case .surfaceCard: surface = HaruColors.surfaceCard
        }
        clip.layer?.backgroundColor = surface.cgColor
        switch chrome.border {
        case .none:
          clip.layer?.borderWidth = 0
          clip.layer?.borderColor = NSColor.clear.cgColor
        case .primary(let opacity):
          clip.layer?.borderWidth = 0.75
          clip.layer?.borderColor = HaruColors.primaryTone(opacity: opacity).cgColor
        case .subtle:
          clip.layer?.borderWidth = 0.75
          clip.layer?.borderColor = HaruColors.borderSubtle.cgColor
        }
      }
    }

    private func updateShadowPath() {
      guard chrome.shadowOpacity > 0, !bounds.isEmpty else {
        layer?.shadowPath = nil
        return
      }
      layer?.shadowPath = CGPath(
        roundedRect: bounds,
        cornerWidth: chrome.cornerRadius,
        cornerHeight: chrome.cornerRadius,
        transform: nil)
    }
  }

  /// AppKit modal overlay surface that coordinates with `InteractionContext`.
  /// Owns the shared card chrome and routes backdrop clicks and Escape.
  @MainActor final class NativeModalSurface: NSView {
    let cardView = NativePresentationCardView()
    var configuration: PresentationConfiguration = .composer {
      didSet { applyBackdrop() }
    }
    var onLayout: ((CGRect) -> Void)?
    var onOutsideClick: (() -> Void)?
    var onEscape: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override init(frame frameRect: NSRect) {
      super.init(frame: frameRect)
      wantsLayer = true
      addSubview(cardView)
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyBackdrop() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        switch configuration.backdrop {
        case .none:
          layer?.backgroundColor = NSColor.clear.cgColor
        case .dim(let opacity):
          layer?.backgroundColor = HaruColors.blackOverlay(opacity: opacity).cgColor
        }
      }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      applyBackdrop()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil { applyBackdrop() }
    }

    override func layout() {
      super.layout()
      onLayout?(bounds)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard frame.contains(point) else { return nil }
      guard window?.interaction.permits(.activate, self) == true else { return self }
      return super.hitTest(point) ?? self
    }

    override func mouseDown(with event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      if cardView.frame.contains(point) { super.mouseDown(with: event); return }
      onOutsideClick?()
    }

    override func rightMouseDown(with event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      if cardView.frame.contains(point) { super.rightMouseDown(with: event); return }
      onOutsideClick?()
    }

    override func cancelOperation(_ sender: Any?) {
      onEscape?()
    }

    override func keyDown(with event: NSEvent) {
      if event.type == .keyDown, event.charactersIgnoringModifiers == "\u{1b}" {
        onEscape?()
        return
      }
      super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
      if event.type == .keyDown, event.charactersIgnoringModifiers == "\u{1b}", window?.firstResponder === self {
        onEscape?()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  }

  /// Mounts a native AppKit view above the entire workspace, including sibling native panes,
  /// coordinating ownership and focus restoration with `InteractionContext`.
  /// Owns presentation position, sizing, backdrop, card chrome, dismissal and transitions.
  @MainActor final class NativeModalHost {
    private final class Entry {
      let surface: NativeModalSurface
      let token: PresentationToken
      let isBase: Bool
      weak var window: NSWindow?
      var configuration: PresentationConfiguration
      var contentView: NSView
      var controller: NSViewController?
      var anchor: NSView?
      var onDismiss: (() -> Void)?
      var onEscape: (() -> Void)?
      var onOutsideClick: (() -> Void)?
      var observers: [NSObjectProtocol] = []

      init(
        surface: NativeModalSurface,
        token: PresentationToken,
        isBase: Bool,
        window: NSWindow,
        configuration: PresentationConfiguration,
        contentView: NSView,
        controller: NSViewController?,
        anchor: NSView?,
        onDismiss: (() -> Void)?,
        onEscape: (() -> Void)?,
        onOutsideClick: (() -> Void)?
      ) {
        self.surface = surface
        self.token = token
        self.isBase = isBase
        self.window = window
        self.configuration = configuration
        self.contentView = contentView
        self.controller = controller
        self.anchor = anchor
        self.onDismiss = onDismiss
        self.onEscape = onEscape
        self.onOutsideClick = onOutsideClick
      }
    }

    private var entries: [Entry] = []

    var isPresented: Bool { !entries.isEmpty }
    var presentedKind: PresentationKind? { entries.last?.configuration.kind }

    // MARK: - Presentation

    func present(
      _ contentView: NSView,
      in window: NSWindow,
      configuration: PresentationConfiguration = .composer,
      onDismiss: (() -> Void)? = nil,
      onEscape: (() -> Void)? = nil,
      onOutsideClick: (() -> Void)? = nil,
      anchoredTo anchor: NSView? = nil
    ) {
      present(
        contentView: contentView,
        controller: nil,
        in: window,
        configuration: configuration,
        anchor: anchor,
        onDismiss: onDismiss,
        onEscape: onEscape,
        onOutsideClick: onOutsideClick)
    }

    func present(
      _ controller: NSViewController,
      in window: NSWindow,
      configuration: PresentationConfiguration = .composer,
      onDismiss: (() -> Void)? = nil,
      onEscape: (() -> Void)? = nil,
      onOutsideClick: (() -> Void)? = nil,
      anchoredTo anchor: NSView? = nil
    ) {
      present(
        contentView: controller.view,
        controller: controller,
        in: window,
        configuration: configuration,
        anchor: anchor,
        onDismiss: onDismiss,
        onEscape: onEscape,
        onOutsideClick: onOutsideClick)
    }

    func presentOverlay(
      _ contentView: NSView,
      in window: NSWindow,
      configuration: PresentationConfiguration = .confirmation,
      onDismiss: (() -> Void)? = nil,
      onEscape: (() -> Void)? = nil,
      onOutsideClick: (() -> Void)? = nil,
      anchoredTo anchor: NSView? = nil
    ) {
      presentOverlay(
        contentView: contentView,
        controller: nil,
        in: window,
        configuration: configuration,
        anchor: anchor,
        onDismiss: onDismiss,
        onEscape: onEscape,
        onOutsideClick: onOutsideClick)
    }

    func presentOverlay(
      _ controller: NSViewController,
      in window: NSWindow,
      configuration: PresentationConfiguration = .confirmation,
      onDismiss: (() -> Void)? = nil,
      onEscape: (() -> Void)? = nil,
      onOutsideClick: (() -> Void)? = nil,
      anchoredTo anchor: NSView? = nil
    ) {
      presentOverlay(
        contentView: controller.view,
        controller: controller,
        in: window,
        configuration: configuration,
        anchor: anchor,
        onDismiss: onDismiss,
        onEscape: onEscape,
        onOutsideClick: onOutsideClick)
    }

    // MARK: - Dismissal

    /// Dismisses every surface owned by this host. Single surfaces fade out first when animated.
    func dismiss(animated: Bool = true, completion: (() -> Void)? = nil) {
      guard !entries.isEmpty else {
        completion?()
        return
      }
      if entries.count == 1, let only = entries.first {
        remove(only, animated: animated, completion: completion)
        return
      }
      for entry in entries.reversed() {
        remove(entry, animated: false, completion: nil)
      }
      completion?()
    }

    /// Dismisses the top surface only, preserving a base presentation underneath.
    func dismissOverlay(completion: (() -> Void)? = nil) {
      guard let top = entries.last else {
        completion?()
        return
      }
      remove(top, animated: true, completion: completion)
    }

    /// Recomputes content sizing and card placement for every mounted surface.
    func invalidateLayout() {
      for entry in entries where entry.surface.window != nil {
        entry.surface.needsLayout = true
        entry.surface.layoutSubtreeIfNeeded()
      }
    }

    // MARK: - Internals

    private func present(
      contentView: NSView,
      controller: NSViewController?,
      in window: NSWindow,
      configuration: PresentationConfiguration,
      anchor: NSView?,
      onDismiss: (() -> Void)?,
      onEscape: (() -> Void)?,
      onOutsideClick: (() -> Void)?
    ) {
      if let base = entries.first {
        replace(
          base,
          contentView: contentView,
          controller: controller,
          configuration: configuration,
          anchor: anchor,
          onDismiss: onDismiss,
          onEscape: onEscape,
          onOutsideClick: onOutsideClick)
        return
      }
      mount(
        contentView: contentView,
        controller: controller,
        in: window,
        configuration: configuration,
        isBase: true,
        anchor: anchor,
        onDismiss: onDismiss,
        onEscape: onEscape,
        onOutsideClick: onOutsideClick)
    }

    private func presentOverlay(
      contentView: NSView,
      controller: NSViewController?,
      in window: NSWindow,
      configuration: PresentationConfiguration,
      anchor: NSView?,
      onDismiss: (() -> Void)?,
      onEscape: (() -> Void)?,
      onOutsideClick: (() -> Void)?
    ) {
      if let top = entries.last, !top.isBase, top.configuration.kind == configuration.kind {
        replace(
          top,
          contentView: contentView,
          controller: controller,
          configuration: configuration,
          anchor: anchor ?? top.anchor,
          onDismiss: onDismiss,
          onEscape: onEscape,
          onOutsideClick: onOutsideClick)
        return
      }
      mount(
        contentView: contentView,
        controller: controller,
        in: window,
        configuration: configuration,
        isBase: false,
        anchor: anchor,
        onDismiss: onDismiss,
        onEscape: onEscape,
        onOutsideClick: onOutsideClick)
    }

    private func mount(
      contentView: NSView,
      controller: NSViewController?,
      in window: NSWindow,
      configuration: PresentationConfiguration,
      isBase: Bool,
      anchor: NSView?,
      onDismiss: (() -> Void)?,
      onEscape: (() -> Void)?,
      onOutsideClick: (() -> Void)?
    ) {
      guard let container = window.contentView else { return }
      window.existingPresentations?.closeAll()
      let surface = NativeModalSurface(frame: container.bounds)
      surface.autoresizingMask = [.width, .height]
      surface.wantsLayer = true
      surface.layer?.zPosition = 2000
      surface.configuration = configuration
      surface.cardView.apply(configuration.chrome)
      surface.applyBackdrop()

      let token = window.interaction.begin(surface)
      let entry = Entry(
        surface: surface,
        token: token,
        isBase: isBase,
        window: window,
        configuration: configuration,
        contentView: contentView,
        controller: controller,
        anchor: anchor,
        onDismiss: onDismiss,
        onEscape: onEscape,
        onOutsideClick: onOutsideClick)
      entries.append(entry)
      configure(entry)
      container.addSubview(surface, positioned: .above, relativeTo: nil)
      surface.needsLayout = true
      surface.layoutSubtreeIfNeeded()
      window.interaction.didPresent(token)
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        fade(surface, from: 0, to: 1)
      }
    }

    private func replace(
      _ entry: Entry,
      contentView: NSView,
      controller: NSViewController?,
      configuration: PresentationConfiguration,
      anchor: NSView?,
      onDismiss: (() -> Void)?,
      onEscape: (() -> Void)?,
      onOutsideClick: (() -> Void)?
    ) {
      removeObservers(for: entry)
      entry.configuration = configuration
      entry.contentView = contentView
      entry.controller = controller
      entry.anchor = anchor
      entry.onDismiss = onDismiss
      entry.onEscape = onEscape
      entry.onOutsideClick = onOutsideClick
      entry.surface.configuration = configuration
      entry.surface.cardView.apply(configuration.chrome)
      configure(entry)
      invalidateLayout()
    }

    private func configure(_ entry: Entry) {
      let content = entry.contentView
      (content as? NativePresentationHosted)?.isHostedInNativePresentation = true
      entry.surface.cardView.setContent(content)
      entry.surface.onLayout = { [weak self, weak entry] bounds in
        guard let self, let entry, self.entries.contains(where: { $0 === entry }) else { return }
        self.layout(entry, in: bounds)
      }
      entry.surface.onOutsideClick = { [weak self, weak entry] in
        guard let self, let entry else { return }
        if let handler = entry.onOutsideClick {
          handler()
          return
        }
        guard self.allowsOutsideClick(entry.configuration.dismissal) else { return }
        self.dismissOverlay()
      }
      entry.surface.onEscape = { [weak self, weak entry] in
        guard let self, let entry else { return }
        if let handler = entry.onEscape {
          handler()
          return
        }
        guard self.allowsEscape(entry.configuration.dismissal) else { return }
        self.dismissOverlay()
      }
      observeSizeChanges(for: entry)
    }

    private func observeSizeChanges(for entry: Entry) {
      let names: [Notification.Name] = [.nativePresentationContentSizeDidChange]
      var objects: [Any] = [entry.contentView]
      if let controller = entry.controller { objects.append(controller) }
      for name in names {
        for object in objects {
          let token = NotificationCenter.default.addObserver(
            forName: name, object: object, queue: .main
          ) { [weak self] _ in
            MainActor.assumeIsolated {
              self?.invalidateLayout()
            }
          }
          entry.observers.append(token)
        }
      }
    }

    private func removeObservers(for entry: Entry) {
      for observer in entry.observers {
        NotificationCenter.default.removeObserver(observer)
      }
      entry.observers.removeAll()
    }

    private func allowsEscape(_ policy: PresentationDismissalPolicy) -> Bool {
      switch policy {
      case .escapeAndOutsideClick, .escapeOnly: true
      case .outsideClickOnly, .none: false
      }
    }

    private func allowsOutsideClick(_ policy: PresentationDismissalPolicy) -> Bool {
      switch policy {
      case .escapeAndOutsideClick, .outsideClickOnly: true
      case .escapeOnly, .none: false
      }
    }

    private func layout(_ entry: Entry, in bounds: CGRect) {
      let configuration = entry.configuration
      let card = entry.surface.cardView
      let content = entry.contentView
      let availableWidth = max(1, bounds.width - 2 * configuration.horizontalInset)
      let availableHeight = max(
        1,
        min(bounds.height - 2 * configuration.verticalInset, bounds.height * configuration.maxHeightFraction))
      var width: CGFloat
      var height: CGFloat
      var cardOrigin = CGPoint.zero

      switch configuration.sizing {
      case .fixed(let size):
        width = min(max(1, size.width), max(1, bounds.width - 2 * configuration.horizontalInset))
        height = min(max(1, size.height), availableHeight)
        cardOrigin = position(
          configuration.position, size: CGSize(width: width, height: height), in: bounds,
          entry: entry, surface: entry.surface)
      case .fill(let inset):
        width = max(1, bounds.width - 2 * inset)
        height = max(1, bounds.height - 2 * inset)
        cardOrigin = CGPoint(x: inset, y: inset)
      case .intrinsic(let minWidth, let maxWidth, let minHeight, let maxHeight):
        let cap = maxWidth.isFinite ? min(maxWidth, availableWidth) : availableWidth
        width = min(availableWidth, max(minWidth, cap))
        let heightCap = min(maxHeight, availableHeight)
        var measured: CGFloat = 0
        if let sized = content as? NativePresentationSized {
          measured = sized.presentationSize(forWidth: width, maxHeight: heightCap).height
        } else if let controller = entry.controller, controller.preferredContentSize.height > 0 {
          measured = controller.preferredContentSize.height
        } else {
          content.frame.size.width = width
          content.layoutSubtreeIfNeeded()
          let fitting = content.fittingSize
          measured = fitting.height > 0 ? fitting.height : content.intrinsicContentSize.height
        }
        if measured <= 0 { measured = min(44, heightCap) }
        height = min(heightCap, max(minHeight, measured))
        cardOrigin = position(
          configuration.position, size: CGSize(width: width, height: height), in: bounds,
          entry: entry, surface: entry.surface)
      }

      let frame = CGRect(
        x: round(cardOrigin.x), y: round(cardOrigin.y),
        width: max(1, round(width)), height: max(1, round(height)))
      if card.frame != frame {
        card.frame = frame
        card.layoutSubtreeIfNeeded()
      }
      if content.frame != card.contentBounds {
        content.frame = card.contentBounds
      }
    }

    private func position(
      _ position: PresentationPosition,
      size: CGSize,
      in bounds: CGRect,
      entry: Entry,
      surface: NativeModalSurface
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
        guard let anchor = entry.anchor, anchor.window === surface.window else {
          let y = bounds.height - 64 - size.height
          return CGPoint(x: (bounds.width - size.width) / 2, y: max(safe.minY, min(y, bounds.height - size.height)))
        }
        let anchorRect = surface.convert(anchor.bounds, from: anchor)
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

    private func remove(_ entry: Entry, animated: Bool, completion: (() -> Void)?) {
      guard let index = entries.firstIndex(where: { $0 === entry }) else {
        completion?()
        return
      }
      entries.remove(at: index)
      removeObservers(for: entry)
      let surface = entry.surface
      let token = entry.token
      let policy = surface.window?.interaction ?? entry.window?.existingInteraction
      let done = entry.onDismiss
      entry.onDismiss = nil
      entry.onEscape = nil
      entry.onOutsideClick = nil
      policy?.beginDismissal(token)
      let finish: () -> Void = {
        surface.removeFromSuperview()
        policy?.didDismiss(token)
        done?()
        completion?()
      }
      if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, surface.window?.isVisible == true {
        let opacity = Float(surface.layer?.presentation()?.opacity ?? 1)
        fade(surface, from: opacity, to: 0, completion: finish)
      } else {
        finish()
      }
    }

    private func fade(
      _ surface: NativeModalSurface,
      from: Float,
      to: Float,
      completion: (() -> Void)? = nil
    ) {
      let animation = CABasicAnimation(keyPath: "opacity")
      animation.fromValue = from
      animation.toValue = to
      animation.duration = 0.14
      animation.fillMode = .forwards
      animation.isRemovedOnCompletion = false
      CATransaction.begin()
      CATransaction.setCompletionBlock(completion)
      surface.layer?.add(animation, forKey: "presentation")
      CATransaction.commit()
    }
  }

  /// Transparent region that displays a horizontal resize cursor when permitted by `InteractionContext`.
  @MainActor final class HorizontalResizeCursor: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func resetCursorRects() {
      if window?.interaction.permits(.cursor, self) == true {
        addCursorRect(bounds, cursor: .resizeLeftRight)
      }
    }
  }
#endif
