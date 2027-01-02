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

  /// Presents a native context menu anchored at a point inside a view. The
  /// shared menu panel keeps interaction ownership, focus restoration, and
  /// animated resizing consistent with every other in-app menu.
  @MainActor final class HaruContextPopover: NSObject {
    private var panel: HaruMenuPanel?
    private var onClose: (() -> Void)?

    var isShown: Bool { panel?.isVisible ?? false }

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
      contentController.view.layer?.backgroundColor = HaruColors.menuSurface.cgColor
      _ = contentController.view
      let fitting = contentController.view.fittingSize
      let preferred = contentController.preferredContentSize
      let size = CGSize(
        width: max(1, ceil(fitting.width > 0 ? fitting.width : preferred.width)),
        height: max(1, ceil(fitting.height > 0 ? fitting.height : preferred.height)))
      let menu = HaruMenuPanel(controller: contentController)
      panel = menu
      self.onClose = onClose
      menu.didClose = { [weak self] in self?.finished() }
      let alignment: HaruMenuPanel.Alignment = preferredEdge == .minX ? .trailing : .leading
      menu.show(from: anchor, at: point, size: size, alignment: alignment)
      if !menu.isVisible { dismiss() }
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
      let menu = panel
      panel = nil
      onClose = nil
      menu?.didClose = nil
      menu?.close()
    }

    private func finished() {
      let done = onClose
      panel = nil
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
