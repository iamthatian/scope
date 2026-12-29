import SwiftUI

/// Selection changes from traversal reveal the destination. Back and Forward
/// restore the actual list viewport, including rows above the selected item.
struct ListViewport: ViewModifier {
  private typealias LocalState<T> = SwiftUI.State<T>
  @ObservedObject var w: AppModel
  let proxy: ScrollViewProxy
  @LocalState private var hover = HoverScope()
  @LocalState private var position = ScrollPosition()
  func body(content: Content) -> some View {
    content
      .environment(\.haruHoverScope, hover)
      .onChange(of: w.libraryRevision) {
        hover.reconcile { id in w.visible.contains { AnyHashable($0.id) == id } }
      }
      .onChange(of: w.visitNumber) { hover.state.move(to: nil) }
      .scrollPosition($position)
      .onChange(of: w.selected) {
        if w.restoredOffset == nil, let id = w.selected {
          proxy.scrollTo(id, anchor: w.kind == .tasks ? .center : nil)
        }
      }
      .onChange(of: w.viewportRevision) {
        if let y = w.restoredOffset { position.scrollTo(y: y) }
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

// Sample the live clip only at a navigation checkpoint. SwiftUI's lazy
// layout remains responsible for keeping the visible item stable on insert.
struct ListContentViewport: ViewModifier {
  let w: AppModel
  func body(content: Content) -> some View {
    content.background(OffsetReader(w: w).allowsHitTesting(false).accessibilityHidden(true))
  }

  private struct OffsetReader: NSViewRepresentable {
    let w: AppModel
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
      w.readListOffset = { [weak view] in
        guard let view, view.window != nil, let scroll = view.enclosingScrollView else { return nil }
        return scroll.contentView.bounds.minY + scroll.contentInsets.top
      }
    }
  }
}
