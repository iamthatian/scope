import SwiftUI

/// Selection changes from traversal reveal the destination. Back and Forward
/// restore the actual list viewport, including rows above the selected item.
struct ListViewport: ViewModifier {
  private typealias LocalState<T> = SwiftUI.State<T>
  @ObservedObject var w: AppModel
  let proxy: ScrollViewProxy
  @LocalState private var position = ScrollPosition()
  func body(content: Content) -> some View {
    content
      .scrollPosition($position)
      .onScrollGeometryChange(for: CGFloat.self) { geometry in
        geometry.contentOffset.y + geometry.contentInsets.top
      } action: { _, value in
        w.listOffset = value
      }
      .onChange(of: w.selected) {
        if w.restoredOffset == nil, let id = w.selected {
          proxy.scrollTo(id, anchor: w.kind == .tasks ? .center : nil)
        }
      }
      .onChange(of: w.visitNumber, initial: true) {
        if let y = w.restoredOffset {
          position.scrollTo(y: y)
        } else if w.kind == .journal, let id = w.selected {
          proxy.scrollTo(id)
        }
      }
  }
}
