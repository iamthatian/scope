import Foundation
#if os(macOS)
  import AppKit

  /// Accept only secondary clicks. Primary buttons, text selection, dragging and
  /// scrolling must reach the underlying row just as they do without a menu.
  @MainActor final class HaruSecondaryClickView: NSView {
    var isEnabled = true
    var onOpen: ((CGPoint) -> Void)?
    private weak var lastControlClick: NSEvent?

    override var isFlipped: Bool { true }

    init(onOpen: ((CGPoint) -> Void)? = nil) {
      self.onOpen = onOpen
      super.init(frame: .zero)
      setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func hitTest(_ point: NSPoint) -> NSView? {
      guard isEnabled, let event = NSApp.currentEvent,
        event.type == .rightMouseDown
          || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
      else { return nil }
      guard let hit = super.hitTest(point) else { return nil }
      if event.type == .leftMouseDown, lastControlClick !== event {
        lastControlClick = event
        DispatchQueue.main.async { [weak self] in self?.show(event) }
      }
      return hit
    }

    override func rightMouseDown(with event: NSEvent) { show(event) }
    override func mouseDown(with event: NSEvent) {}

    private func show(_ event: NSEvent) {
      guard isEnabled, bounds.width > 0, bounds.height > 0 else { return }
      let point = convert(event.locationInWindow, from: nil)
      onOpen?(point)
    }
  }

  /// Presents a native context popover or menu anchored at a point inside a view.
  @MainActor final class HaruContextPopover: NSObject, NSPopoverDelegate {
    private var popover: NSPopover?
    private var onClose: (() -> Void)?

    var isShown: Bool { popover?.isShown ?? false }

    func present(
      _ contentController: NSViewController,
      at point: CGPoint,
      in anchor: NSView,
      preferredEdge: NSRectEdge = .maxY,
      onClose: (() -> Void)? = nil
    ) {
      dismiss()
      anchor.window?.interaction.help?.suspendHelp()
      contentController.view.wantsLayer = true
      contentController.view.layer?.backgroundColor = HaruColors.surfacePopover.cgColor

      let panel = NSPopover()
      panel.delegate = self
      panel.behavior = .transient
      panel.animates = false
      panel.contentViewController = contentController
      let fitting = contentController.view.fittingSize
      if fitting.width > 0, fitting.height > 0 {
        panel.contentSize = fitting
      }
      self.popover = panel
      self.onClose = onClose
      panel.show(
        relativeTo: NSRect(x: point.x, y: point.y, width: 1, height: 1),
        of: anchor,
        preferredEdge: preferredEdge
      )
    }

    func presentMenu(
      label: String,
      items: [NativeChoice.Item],
      at point: CGPoint,
      in anchor: NSView
    ) {
      guard !items.isEmpty else { return }
      anchor.window?.interaction.help?.suspendHelp()
      let menu = NativeChoice(label: label, title: "", items: items).makeMenu()
      menu.popUp(positioning: nil, at: point, in: anchor)
    }

    func dismiss() {
      let panel = popover
      popover = nil
      onClose = nil
      panel?.delegate = nil
      panel?.close()
    }

    func popoverDidClose(_ notification: Notification) {
      let done = onClose
      popover?.delegate = nil
      popover = nil
      onClose = nil
      done?()
    }
  }
#elseif os(iOS)
  import UIKit

  /// Installs native long-press and secondary pointer-click recognizers on a view.
  @MainActor final class HaruContextMenuGesture: NSObject {
    private weak var hostView: UIView?
    private var longPress: UILongPressGestureRecognizer?
    private var secondaryTap: UITapGestureRecognizer?
    var isEnabled = true {
      didSet {
        longPress?.isEnabled = isEnabled
        secondaryTap?.isEnabled = isEnabled
      }
    }
    var onOpen: ((CGPoint) -> Void)?

    func attach(to view: UIView, onOpen: @escaping (CGPoint) -> Void) {
      detach()
      self.hostView = view
      self.onOpen = onOpen

      let press = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
      press.minimumPressDuration = 0.5
      press.isEnabled = isEnabled
      view.addGestureRecognizer(press)
      self.longPress = press

      let tap = UITapGestureRecognizer(target: self, action: #selector(handleSecondaryTap(_:)))
      tap.buttonMaskRequired = .secondary
      tap.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
      tap.isEnabled = isEnabled
      view.addGestureRecognizer(tap)
      self.secondaryTap = tap
    }

    func detach() {
      if let view = hostView {
        if let longPress { view.removeGestureRecognizer(longPress) }
        if let secondaryTap { view.removeGestureRecognizer(secondaryTap) }
      }
      longPress = nil
      secondaryTap = nil
      hostView = nil
      onOpen = nil
    }

    @objc private func handleLongPress(_ recognizer: UILongPressGestureRecognizer) {
      guard isEnabled, recognizer.state == .began, let view = hostView else { return }
      onOpen?(recognizer.location(in: view))
    }

    @objc private func handleSecondaryTap(_ recognizer: UITapGestureRecognizer) {
      guard isEnabled, recognizer.state == .ended, let view = hostView else { return }
      onOpen?(recognizer.location(in: view))
    }
  }
#endif
