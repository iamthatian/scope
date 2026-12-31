import SwiftUI

typealias GraphState<T> = SwiftUI.State<T>
enum Kind: String, Decodable, Sendable { case notes }
struct EntityRef { let domain: Kind; let id: UUID }

@main struct GeometryTests {
  static func main() {
    checkSpatial()
    let scene = GraphSnapshot(nodes: [
      .init(key:"a",id:"a",title:"A",state:"linked",domain:.notes,revision:nil,x:0,y:0),
      .init(key:"b",id:"b",title:"B",state:"linked",domain:.notes,revision:nil,x:100,y:0)
    ], edges:[.init(source:"a",target:"b",kind:"related",context:nil,blocking:false,points:[])],
      conflicts:[],width:1600,height:1200,cardWidth:220,cardHeight:154,
      ready:[],order:[],criticalPath:[],criticalMinutes:nil,truncated:false)
    checkDrawing(scene)
    checkManipulation(scene)
    let index = CanvasGeometry(scene)
    let rect = CGRect(x:450,y:10,width:20,height:10)
    precondition(index.nodes.query(rect).isEmpty)
    let (cards,edges) = index.visible(scene,in:rect,motion:BoardMotion(keys:["b"],dx:350,dy:0))
    precondition(cards.map(\.key) == ["b"] && cards.first?.x == 450)
    precondition(edges.first?.points == [[220,77],[450,77]])
    let (group,links) = index.visible(scene,in:rect,motion:BoardMotion(keys:["a","b"],dx:450,dy:0))
    precondition(group.map(\.x) == [450,550] && links.first?.points.isEmpty == true)
    precondition(index.visible(scene,in:rect,motion:nil).0.isEmpty)
    precondition(scene.nodes[1].x == 100)
    print("PASS drag into viewport, connector rerouting, group motion and cancellation")
  }
}

private func checkSpatial() {
  let boxes = (0..<10000).map { i in
    CGRect(x: i % 100 * 256, y: i / 100 * 180, width: 220, height: 154)
  }
  let tree = CanvasIndex(boxes)
  precondition(tree.query(.infinite) == Array(boxes.indices))
  precondition(CanvasIndex([]).query(.zero).isEmpty)
  precondition(tree.query(CGRect(x: 220, y: 154, width: 0, height: 0)) == [0])
  for q in 0..<500 {
    let rect = CGRect(x: CGFloat(q * 239 % 27000 - 60), y: CGFloat(q * 367 % 19000 - 90),
                      width: CGFloat(q % 10 * 257) + 0.1, height: CGFloat(q % 7 * 173) + 0.1)
    let expected = boxes.indices.filter { boxes[$0].maxX >= rect.minX && boxes[$0].minX <= rect.maxX && boxes[$0].maxY >= rect.minY && boxes[$0].minY <= rect.maxY }
    precondition(tree.query(rect) == expected)
  }
  let start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
  var hits = 0
  for q in 0..<100000 {
    let rect = CGRect(x: q * 239 % 24000, y: q * 367 % 16000, width: 1440, height: 1680)
    hits += tree.query(rect).count
  }
  let elapsed = Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start) / 1e8
  precondition(hits == 6614674)
  print("PASS 500 brute-force comparisons, 10000 objects, \(hits) hits, \(elapsed) us/query")
}

private func checkManipulation(_ scene: GraphSnapshot) {
  var graph = scene
  graph.nodes[1].x = 600
  graph.nodes[0].scale = 2
  graph.nodes[0].rotation = .pi/2
  let a = graph.placement(graph.nodes[0])
  let b = graph.placement(graph.nodes[1])
  precondition(abs(a.bounds.width - 308) < 1e-6 && abs(a.bounds.height - 440) < 1e-6)
  let route = BoardMotion.route(a, b)
  precondition(abs(route[0][0] - 264) < 1e-6 && abs(route[1][0] - 600) < 1e-6)
  precondition(CanvasGeometry(graph).nodes.query(CGRect(x: -20, y: 5, width: 1, height: 1)) == [0])
  graph.nodes[0].rotation = .pi/4
  let bounds = graph.box(graph.nodes[0])
  precondition(!graph.placement(graph.nodes[0]).intersects(CGRect(origin: bounds.origin,
    size: CGSize(width: 2, height: 2))))
  let localResize = CanvasDelta.gesture(a.rect, resize: true,
    drag: CGSize(width: -85, height: 118), zoom: 1, snap: false, limits: 0.1...10, axis: .pi/2)
  precondition(abs(localResize.factor - 2) < 0.0001)
  precondition(!graph.hit(graph.nodes[0], at: bounds.origin, zoom: 1))
  precondition(graph.hit(graph.nodes[0], at: a.center, zoom: 1))

  let delta = CanvasDelta(pivot: CGPoint(x: 410, y: 77), factor: 0.5, angle: .pi/2)
  let rotated = BoardMotion(keys: ["a","b"], dx: 0, dy: 0, delta: delta)
  let (nodes, edges) = CanvasGeometry(graph).visible(graph, in: .zero, motion: rotated)
  let next = nodes.map(graph.placement)
  precondition(abs(next[0].center.x - next[1].center.x) < 1e-6)
  precondition(abs(next[1].center.y - next[0].center.y - 300) < 1e-6)
  precondition(edges.first?.points == BoardMotion.route(next[0], next[1]))
  precondition(graph.nodes[0].scale == 2 && graph.nodes[1].x == 600)
  let targets = CanvasAlignment.Targets([b.rect])
  for zoom: CGFloat in [0.25, 1, 2, 8] {
    let dx = b.rect.minX - a.rect.maxX
    let hit = targets.align(a.rect, dx: dx-5/zoom, dy: 0, zoom: zoom)
    precondition(hit.guideX == b.rect.minX && hit.dx == dx)
    precondition(targets.align(a.rect, dx: dx-7/zoom, dy: 0, zoom: zoom).guideX == nil)
    let limit = CanvasDelta.gesture(a.rect, resize: true, drag: CGSize(width: 5000, height: 5000),
                                    zoom: zoom, snap: true, limits: 0.5...2)
    precondition(limit.factor == 2)
    let turn = CanvasDelta.gesture(a.rect, resize: false,
      drag: CGSize(width: 100, height: 77*zoom + 35), zoom: zoom, snap: true, limits: 0.5...2)
    precondition(abs(turn.angle - .pi/2) < 1e-6)
  }
  print("PASS group pivot, scale limits, rotated hits, boundary routing and zoom-independent snapping")
}
