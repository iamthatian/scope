#if os(iOS)
import UIKit

/// iPad pointer help follows the native view through scrolling and reuse.
@MainActor private final class TooltipHover: UIHoverGestureRecognizer {
  private weak var coordinator: TooltipCoordinator?
  private let id = UUID()
  var content: HaruTooltipContent? { didSet { if oldValue != content { invalidate() } } }
  var group: String?

  init() {
    super.init(target: nil, action: nil)
    cancelsTouchesInView = false
    addTarget(self, action: #selector(moved))
  }
  func invalidate() {
    coordinator?.invalidateTrigger(id: id)
    coordinator = nil
  }
  @objc private func moved() {
    guard let content, let view, let window = view.window, view.traitCollection.userInterfaceIdiom == .pad else {
      invalidate()
      return
    }
    switch state {
    case .began:
      let owner = installHaruTooltips(in: window)
      coordinator = owner
      owner.request(id: id, content: content, anchorRect: view.convert(view.bounds, to: window), groupID: group)
    case .changed: coordinator?.updateAnchor(id: id, rect: view.convert(view.bounds, to: window))
    case .ended: coordinator?.pointerExited(id: id)
    default: invalidate()
    }
  }
}

extension UIView {
  func setHaruTooltip(_ content: HaruTooltipContent?, group: String? = nil) {
    let existing = gestureRecognizers?.compactMap { $0 as? TooltipHover }.first
    guard let content, !content.isEmpty, UIDevice.current.userInterfaceIdiom == .pad else {
      if let existing { existing.invalidate(); removeGestureRecognizer(existing) }
      return
    }
    let hover = existing ?? TooltipHover()
    hover.content = content
    hover.group = group
    if existing == nil { addGestureRecognizer(hover) }
  }
}
#endif
