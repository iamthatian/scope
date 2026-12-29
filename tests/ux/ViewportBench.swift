import SwiftUI
import AppKit

@MainActor final class AppModel: ObservableObject {
  struct Row: Identifiable { let id = UUID() }
  enum Kind { case notes, tasks, journal }
  let kind = Kind.notes
  @Published var visible = (0..<10_000).map { _ in Row() }
  @Published var libraryRevision = UUID()
  var selected: UUID?
  var restoredOffset: CGFloat?
  var viewportRevision = 0
  var visitNumber = 0
  var writes = 0
  var listOffset: CGFloat = 0 { didSet { writes += 1 } }
  var readListOffset: (() -> CGFloat?)?
}

@main @MainActor struct ViewportBench {
  struct ListFixture: View {
    @ObservedObject var model: AppModel
    var body: some View {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(model.visible) { row in
              Text(row.id.uuidString).frame(height: 32)
            }
          }
          #if !BASELINE
          .modifier(ListContentViewport(w: model))
          #endif
        }.modifier(ListViewport(w: model, proxy: proxy))
      }
    }
  }

  static func find(_ view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView { return scroll }
    return view.subviews.lazy.compactMap { find($0) }.first
  }

  static func main() {
    _ = NSApplication.shared
    let model = AppModel()
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 480),
      styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let view = NSHostingView(rootView: ListFixture(model: model))
    window.contentView = view
    window.orderBack(nil)
    func settle(_ seconds: Double) {
      RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }
    settle(0.3)
    let scroll = find(view)!
    for i in 1...120 {
      scroll.contentView.scroll(to: CGPoint(x: 0, y: CGFloat(i * 12)))
      settle(0.009)
    }
    settle(0.15)
    let y = scroll.contentView.bounds.minY
    let saved = model.readListOffset?() ?? model.listOffset
    print("offset", y, "saved", saved, "writes", model.writes)
    precondition(y > 1000 && abs(y - saved) < 1)
    model.visible.insert(contentsOf: (0..<5).map { _ in AppModel.Row() }, at: 0)
    model.libraryRevision = UUID()
    settle(0.4)
    let drift = y + 160 - scroll.contentView.bounds.minY
    print("insertion drift pt", drift)
    precondition(abs(drift) < 1)
    #if !BASELINE
    precondition(model.writes == 0)
    #endif
    window.close()
  }
}
