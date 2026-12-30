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
          let scopes = Scope.allCases.filter { $0 != .critical || !graph.criticalPath.isEmpty }
          NativePanel([.segments("Task sequence", scopes.map(\.rawValue), scopes.firstIndex(of: scope) ?? 0) {
            scope = scopes[$0]
          }]).padding(.horizontal)
        }
        if scope == .order {
          Text("Prerequisites appear before the tasks they block.").font(.caption)
        }
        let nodes = matches
        let order = Dictionary(graph.order.enumerated().map { ($0.element, $0.offset + 1) }, uniquingKeysWith: min)
        let results = nodes.map { node in
          let prefix = scope == .order ? order[node.key].map { "\($0)  " } ?? "" : ""
          let status = node.state == "inProgress" ? "In progress" : node.state.capitalized
          return PickerResults.Result(id: node.key, title: prefix + node.title, detail: status)
        }
        PickerResults(results: results, placeholder: "Title, status or ID", empty: "No matches",
          query: $query, escape: { dismiss() }) { key in
            guard let node = nodes.first(where: { $0.key == key }) else { return }
            select(node)
            dismiss()
          }.padding(.horizontal, 12)
      }
      .navigationTitle(title)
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
    NativeDrawing { context, _, _ in
      let ctx = GraphPaint(context: context)
      context.translateBy(x: inset.x, y: inset.y)
      for node in graph.nodes {
        let box = graph.box(node)
        let rect = CGRect(x: box.minX*scale, y: box.minY*scale,
                          width: max(1,box.width*scale), height: max(1,box.height*scale))
        ctx.fill(Path(rect), node.key == selection ? .accentColor : .secondary)
      }
      let visible = viewport.intersection(CGRect(x:0,y:0,width:graph.width,height:graph.height))
      if !visible.isNull {
        ctx.stroke(Path(CGRect(x:visible.minX*scale,y:visible.minY*scale,
                               width:max(2,visible.width*scale),height:max(2,visible.height*scale))),
                   .accentColor, width: 2)
      }
    }
    .frame(width:148,height:98).contentShape(Rectangle())
    .overlay {
      GraphMapInput { point in
        scroll(CGPoint(x: (point.x - inset.x) / scale, y: (point.y - inset.y) / scale))
      }
    }
    .padding(6).background(.regularMaterial, in: .rect(cornerRadius: 10))
    .accessibilityLabel("Graph overview")
  }
}
