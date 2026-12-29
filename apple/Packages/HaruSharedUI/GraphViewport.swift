import SwiftUI
#if canImport(HaruScene)
  import Metal
  // A linked renderer can still run without a GPU. Draw the first frame
  // in Canvas instead of waiting for a failed Metal layer submission.
  private let needsGraphCanvas = MTLCreateSystemDefaultDevice() == nil
#endif

private struct ScrollTarget: Equatable { let key: String?; let jump: Int; let scene: UUID? }

struct GraphViewport<Card: View>: View {
  let graph: GraphSnapshot
  let selection: String?
  let focus: String?
  let zoom: CGFloat
  let highlight: [String: String]
  let tint: Color
  let select: (String) -> Void
  var initialPoint: UnitPoint?
  var savePoint: ((UnitPoint) -> Void)?
  @GraphState private var hasPositioned = false
  var boardMode = false
  var minimap = false
  var jump = 0
  var tool: CanvasTool? = nil
  var motion: BoardMotion? = nil
  var selectionSet: Set<String> = []
  @StateObject private var cache = CanvasGeometryCache()
  let card: (GraphSnapshot.Node) -> Card
  #if canImport(HaruScene)
    @GraphState private var fallback = needsGraphCanvas
  #endif
  @Environment(\.displayScale) private var displayScale
  @GraphState private var origin = CGPoint.zero
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

  var body: some View {
    GeometryReader { frame in
      #if canImport(HaruScene)
        let overview = zoom < 0.4 && !voiceOver && !fallback
      #else
        let overview = false
      #endif
      let geometry = cache.resolve(graph)
      let anchor = selection ?? focus ?? (boardMode ? nil : graph.nodes.first?.key)
      let size = frame.size
      let width = max(size.width, graph.width * zoom)
      let height = max(size.height, graph.height * zoom)
      let padding = CGPoint(
        x: (width - graph.width * zoom) / 2, y: (height - graph.height * zoom) / 2)
      let bounds = CGRect(origin: CGPoint(x: -origin.x, y: -origin.y), size: size)
        .insetBy(dx: -220, dy: -150)
      let offset = CGPoint(x: origin.x + padding.x, y: origin.y + padding.y)
      let world = CGRect(
        x: (bounds.minX - padding.x) / zoom, y: (bounds.minY - padding.y) / zoom,
        width: bounds.width / zoom, height: bounds.height / zoom)
      let (visible, edges) = geometry.visible(graph, in: world, motion: motion, all: voiceOver)
      ScrollViewReader { reader in
        ScrollView([.horizontal, .vertical]) {
          ZStack(alignment: .topLeading) {
            Color.clear.frame(width: width, height: height)
            if overview {
              Color.clear.frame(width: width, height: height).contentShape(Rectangle())
                .onTapGesture { point in
                  let x = (point.x - padding.x) / zoom
                  let y = (point.y - padding.y) / zoom
                  if let i = geometry.nodes.query(CGRect(x: x, y: y, width: 0.1, height: 0.1)).last
                  {
                    select(graph.nodes[i].key)
                  }
                }
            } else {
              ForEach(visible, id: \.key) { node in
                let box = graph.box(node)
                card(node)
                  .frame(width: box.width, height: box.height)
                  .scaleEffect(zoom)
                  .position(x: padding.x + box.midX * zoom, y: padding.y + box.midY * zoom)
              }
            }
          }
          .frame(width: width, height: height, alignment: .topLeading)
          .id("graph-content")
          .onGeometryChange(for: CGPoint.self) { proxy in
            proxy.frame(in: .scrollView).origin
          } action: {
            origin = $0
          }
        }
        .overlay {
          if let tool {
            CanvasInput(tool: tool, offset: offset, zoom: zoom, scene: graph, geometry: geometry)
          }
        }
        .overlay(alignment: .bottomTrailing) {
          if minimap && !voiceOver {
            GraphMinimap(graph: graph,
              viewport: CGRect(x: -offset.x/zoom, y: -offset.y/zoom,
                               width: size.width/zoom, height: size.height/zoom),
              selection: selection) { point in
                let x = (padding.x + point.x*zoom - size.width/2) / max(1,width-size.width)
                let y = (padding.y + point.y*zoom - size.height/2) / max(1,height-size.height)
                reader.scrollTo("graph-content", anchor: UnitPoint(x: min(1,max(0,x)),y: min(1,max(0,y))))
              }.padding(8)
          }
        }
        .onChange(of: ScrollTarget(key: anchor, jump: jump, scene: boardMode ? nil : graph.sceneID), initial: true) {
          if !hasPositioned, let initialPoint {
            hasPositioned = true
            reader.scrollTo("graph-content", anchor: initialPoint)
            return
          }
          hasPositioned = true
          guard let anchor, let index = geometry.byKey[anchor] else { return }
          let box = graph.box(graph.nodes[index])
          // Scroll to a fraction of the entire document. A positioned child can
          // report the entire ZStack as its scroll target on macOS.
          let x = (padding.x + box.midX * zoom - size.width / 2) / max(1, width - size.width)
          let y = (padding.y + box.midY * zoom - size.height / 2) / max(1, height - size.height)
          reader.scrollTo(
            "graph-content", anchor: UnitPoint(x: min(1, max(0, x)), y: min(1, max(0, y))))
        }
        .onDisappear {
          savePoint?(UnitPoint(x: min(1, max(0, -origin.x / max(1, width - size.width))),
                               y: min(1, max(0, -origin.y / max(1, height - size.height)))))
        }
        .background {
          // The canvas is always viewport-sized, even for very long chains.
          let canvas = GraphEdgeCanvas(
            edges: edges, selection: selection,
            highlight: highlight, tint: tint, origin: offset, zoom: zoom)
          #if canImport(HaruScene)
            if fallback {
              canvas
            } else {
              DoodleSurface(
                graph: graph, visible: visible, edges: edges, selectedKeys: selectionSet,
                overview: overview, selection: selection,
                highlight: highlight, tint: tint, origin: offset, zoom: zoom,
                scale: displayScale
              ) { fallback = true }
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
        let color: Color = active ? tint : HaruColors.secondaryTone(opacity: selection == nil ? 0.6 : 0.32)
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
