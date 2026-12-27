import SwiftUI
import UIKit

// A row gives us the enclosing scroll view on iOS 17 as well as newer List
// implementations. Keep the scroll view weak and read it only at navigation.
struct PhoneListViewport: UIViewRepresentable {
  let library: AppModel
  let visit: Int

  final class Marker: UIView {
    weak var library: AppModel?
    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil { attach() }
    }
    func attach() {
      guard let library else { return }
      var ancestor = superview
      while let node = ancestor {
        if let scroll = node as? UIScrollView {
          library.readListOffset = { [weak scroll] in
            guard let scroll, scroll.window != nil else { return nil }
            return scroll.contentOffset.y + scroll.adjustedContentInset.top
          }
          guard let offset = library.takeListOffset() else { return }
          let visit = library.visitNumber
          DispatchQueue.main.async { [weak library, weak scroll] in
            guard let library, library.visitNumber == visit, let scroll,
              !scroll.isDragging, scroll.window != nil
            else { return }
            scroll.layoutIfNeeded()
            let top = -scroll.adjustedContentInset.top
            let bottom =
              scroll.contentSize.height - scroll.bounds.height + scroll.adjustedContentInset.bottom
            let y = max(top, min(bottom, top + offset))
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
          }
          return
        }
        ancestor = node.superview
      }
    }
  }

  func makeUIView(context: Context) -> Marker {
    let view = Marker()
    view.library = library
    view.isUserInteractionEnabled = false
    view.accessibilityElementsHidden = true
    return view
  }
  func updateUIView(_ view: Marker, context: Context) {
    if view.window != nil { view.attach() }
  }
}
