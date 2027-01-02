#if os(macOS)
  import AppKit

  /// AppKit modal overlay surface that coordinates with `InteractionContext`.
  /// Owns the shared card chrome and routes backdrop clicks and Escape.
  @MainActor final class NativeModalSurface: NSView {
    let cardView = PresentationCard()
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
      if cardView.frame.contains(point) {
        super.mouseDown(with: event)
        return
      }
      onOutsideClick?()
    }

    override func rightMouseDown(with event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      if cardView.frame.contains(point) {
        super.rightMouseDown(with: event)
        return
      }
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
      if event.type == .keyDown, event.charactersIgnoringModifiers == "\u{1b}",
        window?.firstResponder === self
      {
        onEscape?()
        return true
      }
      return super.performKeyEquivalent(with: event)
    }
  }
#endif
