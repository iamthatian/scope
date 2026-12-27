import SwiftUI

private struct GraphOrigin: PreferenceKey {
  static let defaultValue = CGPoint.zero
  static func reduce(value: inout CGPoint, nextValue: () -> CGPoint) { value = nextValue() }
}

struct GraphViewport<Card: View>: View {
  let graph: GraphSnapshot
  let selection: String?
  let focus: String?
  let zoom: CGFloat
  let highlight: [String: String]
  let tint: Color
  let card: (GraphSnapshot.Node) -> Card
  @GraphState private var fallback = false
  @Environment(\.displayScale) private var displayScale
  @GraphState private var origin = CGPoint.zero
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

  var body: some View {
    GeometryReader { frame in
      let anchor = selection ?? focus ?? graph.nodes.first?.key
      let size = frame.size
      let width = max(size.width, graph.width * zoom)
      let height = max(size.height, graph.height * zoom)
      let padding = CGPoint(
        x: (width - graph.width * zoom) / 2, y: (height - graph.height * zoom) / 2)
      let bounds = CGRect(origin: CGPoint(x: -origin.x, y: -origin.y), size: size)
        .insetBy(dx: -220, dy: -150)
      ScrollViewReader { reader in
        ScrollView([.horizontal, .vertical]) {
          ZStack(alignment: .topLeading) {
            Color.clear.frame(width: width, height: height)
            // Retain one scroll anchor even if the focused card is culled.
            if let center = graph.nodes.first(where: { $0.key == anchor }) {
              Color.clear.frame(width: 1, height: 1).id("graph-center")
                .position(
                  x: padding.x + (center.x + graph.cardWidth / 2) * zoom,
                  y: padding.y + (center.y + graph.cardHeight / 2) * zoom)

            }
            ForEach(graph.nodes, id: \.key) { node in
              let box = CGRect(
                x: padding.x + node.x * zoom, y: padding.y + node.y * zoom,
                width: graph.cardWidth * zoom, height: graph.cardHeight * zoom)
              if voiceOver || bounds.intersects(box) {
                card(node)
                  .frame(width: graph.cardWidth, height: graph.cardHeight)
                  .scaleEffect(zoom)
                  .position(x: box.midX, y: box.midY)
              }
            }
          }
          .background {
            GeometryReader { content in
              Color.clear.preference(
                key: GraphOrigin.self, value: content.frame(in: .named("graph")).origin)
            }
          }
        }
        .coordinateSpace(name: "graph")
        .onPreferenceChange(GraphOrigin.self) { origin = $0 }
        .onChange(of: anchor, initial: true) {
          if anchor != nil { reader.scrollTo("graph-center", anchor: .center) }
        }
        .onChange(of: graph.width) {
          if focus != nil { reader.scrollTo("graph-center", anchor: .center) }
        }
        .onChange(of: graph.height) {
          if focus != nil { reader.scrollTo("graph-center", anchor: .center) }
        }
        .background {
          // The canvas is always viewport-sized, even for very long chains.
          let offset = CGPoint(x: origin.x + padding.x, y: origin.y + padding.y)
          let canvas = GraphEdgeCanvas(edges: graph.edges, selection: selection,
            highlight: highlight, tint: tint, origin: offset, zoom: zoom)
          #if canImport(HaruScene)
          if fallback {
            canvas
          } else {
            DoodleSurface(id: graph.sceneID, edges: graph.edges, selection: selection,
              highlight: highlight, tint: tint, origin: offset, zoom: zoom,
              scale: displayScale) { fallback = true }
              .allowsHitTesting(false).accessibilityHidden(true)
          }
          #else
          canvas
          #endif
        }
      }
    }.background(Paper(sidebar: true)).clipShape(.rect(cornerRadius: 14))
  }
}

private struct GraphEdgeCanvas: View {
  let edges: [GraphSnapshot.Edge]
  let selection: String?
  let highlight: [String: String]
  let tint: Color
  let origin: CGPoint
  let zoom: CGFloat

  var body: some View {
    Canvas { context, size in
      context.translateBy(x: origin.x, y: origin.y)
      context.scaleBy(x: zoom, y: zoom)
      let visible = CGRect(
        x: -origin.x / zoom, y: -origin.y / zoom,
        width: size.width / zoom, height: size.height / zoom
      ).insetBy(dx: -10, dy: -10)
      for edge in edges {
        let points = edge.points.map { CGPoint(x: $0[0], y: $0[1]) }
        guard points.count >= 2 else { continue }
        var path = Path()
        path.addLines(points)
        guard path.boundingRect.insetBy(dx: -1, dy: -1).intersects(visible) else { continue }
        let active =
          highlight.isEmpty
          ? edge.blocking || edge.source == selection || edge.target == selection
          : highlight[edge.source] == edge.target
        let color: Color = active ? tint : .secondary.opacity(selection == nil ? 0.6 : 0.32)
        let style = StrokeStyle(
          lineWidth: active ? 2.4 : 1.5, lineCap: .round, lineJoin: .round,
          dash: edge.kind == "blocks" ? [] : [5, 4])
        context.stroke(path, with: .color(color), style: style)
        let tip = points[points.count - 1]
        let tail = points[points.count - 2]
        let angle = atan2(tip.y - tail.y, tip.x - tail.x)
        var arrow = Path()
        arrow.move(to: tip)
        for delta in [-0.48, 0.48] as [CGFloat] {
          arrow.addLine(
            to: CGPoint(x: tip.x - 9 * cos(angle + delta), y: tip.y - 9 * sin(angle + delta)))
        }
        arrow.closeSubpath()
        context.fill(arrow, with: .color(color))
      }
    }.allowsHitTesting(false).accessibilityHidden(true)
  }
}
