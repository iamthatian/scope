#if os(macOS)
  import AppKit
  import SwiftUI

  extension View {
    /// Suppress automatic focus decoration without changing the key-view loop.
    func haruKeyboardFocus(accent: Color, eligible: @escaping @MainActor (NSView) -> Bool = { _ in true }) -> some View {
      focusEffectDisabled()
        .overlay {
          HaruFocusOverlay(accent: accent, eligible: eligible)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
  }

  private struct HaruFocusOverlay: NSViewRepresentable {
    let accent: Color
    let eligible: @MainActor (NSView) -> Bool

    func makeNSView(context: Context) -> HaruFocusView { HaruFocusView() }

    func updateNSView(_ view: HaruFocusView, context: Context) {
      view.accent = NSColor(accent)
      view.eligible = eligible
    }
  }

  /// A single indicator follows the Tab destination in the active Haru window.
  /// AppKit still handles traversal, shortcuts, editing, and accessibility.
  private final class HaruFocusView: NSView {
    private static weak var active: HaruFocusView?
    private weak var target: NSView?
    var eligible: @MainActor (NSView) -> Bool = { _ in true }
    private var monitor: Any?
    private var ring = NSRect.zero
    var accent = NSColor.labelColor

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      clear()
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      NotificationCenter.default.removeObserver(self)
      guard let window else { return }
      let center = NotificationCenter.default
      center.addObserver(self, selector: #selector(clear), name: NSWindow.didResignKeyNotification, object: window)
      center.addObserver(self, selector: #selector(refresh), name: NSWindow.didUpdateNotification, object: window)
      monitor = NSEvent.addLocalMonitorForEvents(
        matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
      ) { [weak self] event in
        guard let self else { return event }
        guard event.window === self.window else { return event }
        if event.type != .keyDown || !self.eligible(self) {
          self.clear()
        } else if event.window === self.window, event.keyCode == 48,
          event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        {
          // Read the destination after AppKit has processed Tab or Shift-Tab.
          let origin = event.window?.firstResponder
          DispatchQueue.main.async { [weak self, weak origin] in
            guard self?.window?.firstResponder !== origin else { self?.clear(); return }
            self?.showDestination()
          }
        }
        return event
      }
    }

    private func showDestination() {
      guard let window, eligible(self), window.isKeyWindow, let view = window.firstResponder as? NSView,
        view.window === window, bounds.intersects(convert(view.bounds, from: view))
      else { return }
      Self.active?.clear()
      Self.active = self
      target = view
      refresh()
    }

    @objc private func clear() {
      target = nil
      if Self.active === self { Self.active = nil }
      if ring != .zero {
        ring = .zero
        needsDisplay = true
      }
    }

    @objc private func refresh() {
      guard Self.active === self else { return }
      guard let target, let window, window.isKeyWindow, window.firstResponder === target,
        eligible(target), target.window === window
      else { return clear() }
      let rect = convert(target.bounds, from: target).insetBy(dx: -2, dy: -2).intersection(bounds)
      if ring != rect {
        ring = rect
        needsDisplay = true
      }
    }

    override func draw(_ dirtyRect: NSRect) {
      guard !ring.isEmpty else { return }
      let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      let width: CGFloat = contrast ? 2 : 1.5
      let path = NSBezierPath(roundedRect: ring.insetBy(dx: width / 2, dy: width / 2), xRadius: 6, yRadius: 6)
      path.lineWidth = width
      accent.withAlphaComponent(contrast ? 1 : 0.8).setStroke()
      path.stroke()
    }
  }
#endif
