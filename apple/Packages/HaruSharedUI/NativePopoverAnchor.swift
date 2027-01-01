import SwiftUI

/// Only allocate the panel while open. Keep the anchor in the original
/// window so canvas coordinates, split resizing and scrolling stay aligned.
struct NativePopoverAnchor {
  @Binding var shown: Bool
  let panel: () -> AnyView
}

#if os(macOS)
extension NativePopoverAnchor: NSViewRepresentable {
  final class Host: NSHostingController<AnyView> {
    weak var presentation: NSPopover?
    override func cancelOperation(_ sender: Any?) {
      guard let presentation, presentation.isShown else { super.cancelOperation(sender); return }
      presentation.performClose(sender)
    }
  }

  final class Anchor: NSView, NSPopoverDelegate {
    var popup: NSPopover?
    var dismissed: (() -> Void)?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
      super.layout()
      if let popup, window != nil, !bounds.isEmpty {
        if popup.isShown { popup.positioningRect = bounds }
        else { popup.show(relativeTo: bounds, of: self, preferredEdge: .minY) }
      }
    }
    func popoverDidClose(_ notification: Notification) {
      guard let closed = notification.object as? NSPopover, closed === popup else { return }
      popup = nil
      dismissed?()
      dismissed = nil
    }
    func close() {
      dismissed = nil
      popup?.delegate = nil
      popup?.close()
      popup = nil
    }
  }

  func makeNSView(context: Context) -> Anchor { Anchor() }
  func updateNSView(_ anchor: Anchor, context: Context) {
    guard shown else { anchor.close(); return }
    let root = AnyView(panel().environment(\.self, context.environment))
    anchor.dismissed = { shown = false }
    if let host = anchor.popup?.contentViewController as? NSHostingController<AnyView> {
      host.rootView = root
      return
    }
    let popup = NSPopover()
    let host = Host(rootView: root)
    host.presentation = popup
    host.sizingOptions = [.preferredContentSize]
    popup.contentViewController = host
    popup.contentSize = host.view.fittingSize
    popup.behavior = .transient
    popup.animates = false
    popup.delegate = anchor
    anchor.popup = popup
    anchor.needsLayout = true
  }
  static func dismantleNSView(_ anchor: Anchor, coordinator: ()) { anchor.close() }
}
#else
extension NativePopoverAnchor: UIViewRepresentable {
  final class Anchor: UIView, UIPopoverPresentationControllerDelegate {
    var host: UIHostingController<AnyView>?
    var dismissed: (() -> Void)?
    override func layoutSubviews() {
      super.layoutSubviews()
      guard window != nil, !bounds.isEmpty, let host else { return }
      host.popoverPresentationController?.sourceRect = bounds
      guard host.presentingViewController == nil else { return }
      var parent = next
      while parent != nil && !(parent is UIViewController) { parent = parent?.next }
      guard let presenter = parent as? UIViewController, presenter.presentedViewController == nil else {
        finish()
        return
      }
      presenter.present(host, animated: true)
    }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      if presentationController.presentedViewController === host { finish() }
    }
    func finish() {
      host = nil
      let callback = dismissed
      dismissed = nil
      DispatchQueue.main.async { callback?() }
    }
    func close() {
      dismissed = nil
      host?.dismiss(animated: false)
      host = nil
    }
  }
  func makeUIView(context: Context) -> Anchor {
    let anchor = Anchor()
    anchor.isUserInteractionEnabled = false
    return anchor
  }
  func updateUIView(_ anchor: Anchor, context: Context) {
    guard shown else { anchor.close(); return }
    let root = AnyView(panel().environment(\.self, context.environment))
    anchor.dismissed = { shown = false }
    if let host = anchor.host { host.rootView = root; return }
    let host = UIHostingController(rootView: root)
    host.sizingOptions = [.preferredContentSize]
    host.modalPresentationStyle = .popover
    host.popoverPresentationController?.sourceView = anchor
    host.popoverPresentationController?.delegate = anchor
    anchor.host = host
    anchor.setNeedsLayout()
  }
  static func dismantleUIView(_ anchor: Anchor, coordinator: ()) { anchor.close() }
}
#endif
