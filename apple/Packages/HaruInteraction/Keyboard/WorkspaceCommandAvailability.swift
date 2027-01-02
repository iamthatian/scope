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
#endif
