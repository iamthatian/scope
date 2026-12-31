import SwiftUI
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
  var handles: ((CanvasCamera) -> CanvasHandles?)?
  @StateObject private var cache = CanvasGeometryCache()
  let card: (GraphSnapshot.Node) -> Card
  @GraphState private var compact: Bool?
  @GraphState private var origin = CGPoint.zero
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

  var body: some View {
    GeometryReader { frame in
      let overview = !voiceOver && (compact ?? (zoom < 0.4))
      let geometry = cache.resolve(graph)
      let anchor = selection ?? focus ?? (boardMode ? nil : graph.nodes.first?.key)
      let size = frame.size
      let width = max(size.width, graph.width * zoom)
      let height = max(size.height, graph.height * zoom)
      let padding = CGPoint(
        x: (width - graph.width * zoom) / 2, y: (height - graph.height * zoom) / 2)
      let offset = CGPoint(x: origin.x + padding.x, y: origin.y + padding.y)
      let camera = CanvasCamera(origin: offset, zoom: zoom)
      let world = camera.viewport(size).insetBy(dx: -220 / zoom, dy: -150 / zoom)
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
                  if let i = geometry.nodes.query(CGRect(x: x, y: y, width: 0.1, height: 0.1)).last(where: {
                    !boardMode || graph.hit(graph.nodes[$0], at: CGPoint(x: x, y: y), zoom: zoom)
                  })
                  {
                    select(graph.nodes[i].key)
                  }
                }
            } else {
              ForEach(visible, id: \.key) { node in
                let box = graph.placement(node).rect
                card(node)
                  .frame(width: box.width, height: box.height)
                  .scaleEffect(zoom * (node.scale ?? 1))
                  .rotationEffect(.radians(Double(node.rotation ?? 0)))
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
        .overlay {
          if let motion, motion.guideX != nil || motion.guideY != nil {
            CanvasGuides(camera: camera, x: motion.guideX, y: motion.guideY)
          }
          if let handles { handles(camera) }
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
          CanvasSurface(graph: graph, visible: visible, edges: edges, selectedKeys: selectionSet,
                        overview: overview, selection: selection, highlight: highlight,
                        tint: tint, camera: camera)
        }
      }
    }
    .onChange(of: zoom, initial: true) {
      if compact == nil || zoom <= 0.38 || zoom >= 0.42 { compact = zoom < 0.4 }
    }
    .background(Paper(sidebar: true)).clipShape(.rect(cornerRadius: 14))
  }
}
