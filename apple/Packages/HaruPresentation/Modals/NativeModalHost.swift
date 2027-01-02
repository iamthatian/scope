#if os(macOS)
  import AppKit

  /// Mounts a native AppKit view above the entire workspace, including sibling native panes,
  /// coordinating ownership and focus restoration with `InteractionContext`.
  /// Owns surface lifecycle and observers; card geometry is resolved by `PresentationLayout`,
  /// chrome by `PresentationCard`, and transitions by `PresentationTransition`.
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
        PresentationTransition.fade(surface, from: 0, to: 1)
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

    private func anchorRect(for entry: Entry) -> CGRect? {
      guard let anchor = entry.anchor, anchor.window === entry.surface.window else { return nil }
      return entry.surface.convert(anchor.bounds, from: anchor)
    }

    private func layout(_ entry: Entry, in bounds: CGRect) {
      let configuration = entry.configuration
      let card = entry.surface.cardView
      let content = entry.contentView
      let frame = PresentationLayout.cardFrame(
        configuration: configuration,
        bounds: bounds,
        anchorRect: anchorRect(for: entry)
      ) { width, heightCap in
        if let sized = content as? NativePresentationSized {
          return sized.presentationSize(forWidth: width, maxHeight: heightCap).height
        }
        if let controller = entry.controller, controller.preferredContentSize.height > 0 {
          return controller.preferredContentSize.height
        }
        content.frame.size.width = width
        content.layoutSubtreeIfNeeded()
        let fitting = content.fittingSize
        return fitting.height > 0 ? fitting.height : content.intrinsicContentSize.height
      }
      if card.frame != frame {
        card.frame = frame
        card.layoutSubtreeIfNeeded()
      }
      if content.frame != card.contentBounds {
        content.frame = card.contentBounds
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
      if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
        surface.window?.isVisible == true
      {
        let opacity = Float(surface.layer?.presentation()?.opacity ?? 1)
        PresentationTransition.fade(surface, from: opacity, to: 0, completion: finish)
      } else {
        finish()
      }
    }
  }
#endif
