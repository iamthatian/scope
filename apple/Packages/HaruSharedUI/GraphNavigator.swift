import SwiftUI

// Keep traversal order and readiness in Rust. Search only the visible projection.
struct GraphNavigator: View {
  enum Scope: String, CaseIterable {
    case all = "All", order = "Order", ready = "Ready", critical = "Critical"
  }
  let graph: GraphSnapshot
  var title = "Find in graph"
  var accepts: (GraphSnapshot.Node) -> Bool = { _ in true }
  let select: (GraphSnapshot.Node) -> Void
  @GraphState private var query = ""
  @GraphState private var scope = Scope.all
  @Environment(\.dismiss) private var dismiss

  private var matches: [GraphSnapshot.Node] {
    let keys: [String]
    switch scope {
    case .all: keys = graph.nodes.map(\.key)
    case .order: keys = graph.order
    case .ready: keys = graph.ready
    case .critical: keys = graph.criticalPath
    }
    let lookup = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.key, $0) })
    return keys.compactMap { lookup[$0] }.filter {
      accepts($0) && (query.isEmpty || $0.title.localizedStandardContains(query) ||
      $0.state.localizedStandardContains(query) || $0.id.localizedStandardContains(query))
    }
  }

  var body: some View {
    NavigationStack {
      VStack {
        if !graph.order.isEmpty {
          HaruSegmentedControl(
            segments: Scope.allCases.filter { $0 != .critical || !graph.criticalPath.isEmpty }.map { .init($0, title: $0.rawValue) },
            selection: $scope,
            expand: true
          )
          .accessibilityElement(children: .contain)
          .accessibilityLabel("Task sequence").padding(.horizontal)
        }
        if scope == .order {
          Text("Prerequisites appear before the tasks they block.").font(.caption)
        }
        let nodes = matches
        List(nodes, id: \.key) { node in
          Button {
            select(node)
            dismiss()
          } label: {
            HStack {
              if scope == .order, let i = graph.order.firstIndex(of: node.key) {
                Text("\(i+1)").monospacedDigit().foregroundStyle(.secondary)
              }
              Text(node.title).lineLimit(2)
              Spacer()
              Text(node.state == "inProgress" ? "In progress" : node.state.capitalized)
                .font(.caption).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
          }.buttonStyle(.plain)
          .haruTooltip(node.title)
        }
        .overlay { if nodes.isEmpty { ContentUnavailableView("No matches", systemImage: "magnifyingglass") } }
      }
      .navigationTitle(title)
      .searchable(text: $query, prompt: "Title, status or ID")
      .toolbar { HaruButton("Close") { dismiss() } }
    }
    #if os(macOS)
    .frame(minWidth: 460, minHeight: 420)
    #endif
  }
}

struct GraphMinimap: View {
  let graph: GraphSnapshot
  let viewport: CGRect
  let selection: String?
  let scroll: (CGPoint) -> Void

  var body: some View {
    let scale = min(146 / max(1,graph.width), 96 / max(1,graph.height))
    let width = graph.width * scale, height = graph.height * scale
    let inset = CGPoint(x: (148-width)/2, y: (98-height)/2)
    Canvas { ctx, _ in
      ctx.translateBy(x: inset.x, y: inset.y)
      for node in graph.nodes {
        let box = graph.box(node)
        let rect = CGRect(x: box.minX*scale, y: box.minY*scale,
                          width: max(1,box.width*scale), height: max(1,box.height*scale))
        ctx.fill(Path(rect), with: .color(node.key == selection ? .accentColor : .secondary))
      }
      let visible = viewport.intersection(CGRect(x:0,y:0,width:graph.width,height:graph.height))
      if !visible.isNull {
        ctx.stroke(Path(CGRect(x:visible.minX*scale,y:visible.minY*scale,
                               width:max(2,visible.width*scale),height:max(2,visible.height*scale))),
                   with: .color(.accentColor), lineWidth: 2)
      }
    }
    .frame(width:148,height:98).contentShape(Rectangle())
    .gesture(DragGesture(minimumDistance:0).onChanged {
      scroll(CGPoint(x: ($0.location.x-inset.x)/scale, y: ($0.location.y-inset.y)/scale))
    })
    .padding(6).background(.regularMaterial, in: .rect(cornerRadius: 10))
    .accessibilityLabel("Graph overview")
  }
}
