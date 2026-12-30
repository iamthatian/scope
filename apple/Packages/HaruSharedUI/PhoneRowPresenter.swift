#if os(iOS)
import SwiftUI
import UIKit

/// Native cells only need a host while an existing editor or action list is open.
@MainActor final class PhoneRowPresenter {
  private weak var controller: UIViewController?
  private var closed: (() -> Void)?
  private var token: UUID?
  var isPresented: Bool { controller != nil }

  func show<Panel: View>(from anchor: UIView, rect: CGRect, environment: EnvironmentValues,
            allowNesting: Bool = false, nativePopover: Bool = false, onDismiss: @escaping () -> Void = {},
            content: @escaping (Binding<Bool>) -> Panel) {
    guard anchor.window != nil else { return }
    dismiss()
    var next: UIResponder? = anchor
    while next != nil && !(next is UIViewController) { next = next?.next }
    guard let parent = next as? UIViewController else { return }
    let id = UUID()
    token = id
    closed = onDismiss
    let presenter = Anchor(id: id.uuidString, nesting: allowNesting, nativePopover: nativePopover, panel: content) { [weak self] in
      guard self?.token == id else { return }
      self?.detach()
    }
    let host = UIHostingController(rootView: presenter.environment(\.self, environment))
    controller = host
    host.view.backgroundColor = .clear
    host.view.isUserInteractionEnabled = false
    host.view.frame = rect
    parent.addChild(host)
    anchor.addSubview(host.view)
    host.didMove(toParent: parent)
  }

  func dismiss() {
    controller?.presentedViewController?.dismiss(animated: false)
    detach()
  }

  private func detach() {
    token = nil
    let host = controller
    controller = nil
    host?.willMove(toParent: nil)
    host?.view.removeFromSuperview()
    host?.removeFromParent()
    let callback = closed
    closed = nil
    callback?()
  }

  private struct Anchor<Panel: View>: View {
    let id: String
    let nesting: Bool
    let nativePopover: Bool
    let panel: (Binding<Bool>) -> Panel
    let done: () -> Void
    @SwiftUI.State private var shown = false
    var body: some View {
      Group {
        if nativePopover {
          Color.clear.popover(isPresented: $shown) { panel($shown) }
        } else {
          Color.clear.haruAnchoredPopover(id: id, isPresented: $shown, allowNesting: nesting) { panel($shown) }
        }
      }
        .onAppear { shown = true }
        .onChange(of: shown) {
          if !shown { DispatchQueue.main.async { done() } }
        }
    }
  }
}
#endif
