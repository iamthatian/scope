#if os(macOS)
  import AppKit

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

  /// AppKit modal overlay surface that coordinates with `InteractionContext`.
  @MainActor final class NativeModalSurface: NSView {
    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard frame.contains(point) else { return nil }
      guard window?.interaction.permits(.activate, self) == true else { return self }
      return super.hitTest(point) ?? self
    }
  }

  /// Mounts a native AppKit view above the entire workspace, including sibling native panes,
  /// coordinating ownership and focus restoration with `InteractionContext`.
  @MainActor final class NativeModalHost {
    private var mounted: (NativeModalSurface, PresentationToken)?
    var isPresented: Bool { mounted != nil }

    func present(_ contentView: NSView, in window: NSWindow) {
      guard let container = window.contentView else { return }
      if let (surface, _) = mounted {
        replaceContent(contentView, in: surface)
        return
      }
      let surface = NativeModalSurface(frame: container.bounds)
      surface.autoresizingMask = [.width, .height]
      surface.wantsLayer = true
      replaceContent(contentView, in: surface)

      let token = window.interaction.begin(surface)
      mounted = (surface, token)
      container.addSubview(surface, positioned: .above, relativeTo: nil)
      window.interaction.didPresent(token)
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        fade(surface, from: 0, to: 1)
      }
    }

    func dismiss() {
      guard let (surface, token) = mounted, let window = surface.window else {
        mounted = nil
        return
      }
      mounted = nil
      let policy = window.interaction
      policy.beginDismissal(token)
      let finish = {
        surface.removeFromSuperview()
        policy.didDismiss(token)
      }
      if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && window.isVisible {
        fade(surface, from: surface.layer?.presentation()?.opacity ?? 1, to: 0, completion: finish)
      } else {
        finish()
      }
    }

    private func replaceContent(_ contentView: NSView, in surface: NativeModalSurface) {
      for child in surface.subviews { child.removeFromSuperview() }
      contentView.frame = surface.bounds
      contentView.autoresizingMask = [.width, .height]
      surface.addSubview(contentView)
    }

    private func fade(_ surface: NativeModalSurface, from: Float, to: Float, completion: (() -> Void)? = nil) {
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
