import Foundation
#if os(macOS)
  import AppKit

  /// Only allocate the panel while open. Keep the anchor in the original
  /// window so canvas coordinates, split resizing and scrolling stay aligned.
  @MainActor final class NativePopoverAnchor: NSView {
    final class ContentController: NSViewController {
      weak var presentation: NSPopover?
      private let content: NSView

      init(content: NSView) {
        self.content = content
        super.init(nibName: nil, bundle: nil)
      }

      @available(*, unavailable)
      required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

      override func loadView() {
        view = content
      }

      override func cancelOperation(_ sender: Any?) {
        guard let presentation, presentation.isShown else { super.cancelOperation(sender); return }
        presentation.performClose(sender)
      }
    }

    var popup: NSPopover?
    var preferredEdge: NSRectEdge = .minY
    var dismissed: (() -> Void)?
    private let presentation = WindowPopoverHandle(peerID: "popoverAnchor.\(UUID().uuidString)")

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let window, window !== newWindow { close() }
      super.viewWillMove(toWindow: newWindow)
    }

    func show(_ controller: NSViewController, preferredEdge: NSRectEdge = .minY, onDismiss: (() -> Void)? = nil) {
      close()
      haruDismissTooltips()
      self.preferredEdge = preferredEdge
      self.dismissed = onDismiss
      let popover = NSPopover()
      if let content = controller as? ContentController {
        content.presentation = popover
      }
      popover.contentViewController = controller
      let fitting = controller.view.fittingSize
      if fitting.width > 0, fitting.height > 0 {
        popover.contentSize = fitting
      }
      popover.behavior = .transient
      popover.animates = false
      popup = popover
      needsLayout = true
      if let window, !bounds.isEmpty {
        track(popover, in: window)
        popover.show(relativeTo: bounds, of: self, preferredEdge: preferredEdge)
      }
    }

    private func track(_ popover: NSPopover, in window: NSWindow) {
      presentation.track(popover, in: window) { [weak self, weak popover] in
        guard let self, let popover, self.popup === popover else { return }
        self.popup = nil
        let callback = self.dismissed
        self.dismissed = nil
        callback?()
      }
    }

    func show(view: NSView, preferredEdge: NSRectEdge = .minY, onDismiss: (() -> Void)? = nil) {
      show(ContentController(content: view), preferredEdge: preferredEdge, onDismiss: onDismiss)
    }

    override func layout() {
      super.layout()
      if let popup, let window, !bounds.isEmpty {
        if !presentation.isTracking { track(popup, in: window) }
        if popup.isShown {
          popup.positioningRect = bounds
        } else {
          popup.show(relativeTo: bounds, of: self, preferredEdge: preferredEdge)
        }
      }
    }

    func close() {
      presentation.close()
      dismissed = nil
      popup = nil
    }
  }
#else
  import UIKit

  /// Only allocate the panel while open. Keep the anchor in the original
  /// window so canvas coordinates, split resizing and scrolling stay aligned.
  @MainActor final class NativePopoverAnchor: UIView, UIPopoverPresentationControllerDelegate {
    var presentedController: UIViewController?
    var dismissed: (() -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ controller: UIViewController, onDismiss: (() -> Void)? = nil) {
      close()
      dismissed = onDismiss
      controller.modalPresentationStyle = .popover
      controller.popoverPresentationController?.sourceView = self
      controller.popoverPresentationController?.delegate = self
      presentedController = controller
      setNeedsLayout()
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard window != nil, !bounds.isEmpty, let controller = presentedController else { return }
      controller.popoverPresentationController?.sourceRect = bounds
      guard controller.presentingViewController == nil else { return }
      var parent: UIResponder? = next
      while parent != nil && !(parent is UIViewController) { parent = parent?.next }
      guard let presenter = parent as? UIViewController, presenter.presentedViewController == nil else {
        finish()
        return
      }
      presenter.present(controller, animated: true)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      if presentationController.presentedViewController === presentedController { finish() }
    }

    func finish() {
      presentedController = nil
      let callback = dismissed
      dismissed = nil
      DispatchQueue.main.async { callback?() }
    }

    func close() {
      dismissed = nil
      presentedController?.dismiss(animated: false)
      presentedController = nil
    }
  }
#endif
