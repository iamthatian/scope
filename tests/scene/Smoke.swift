import SwiftUI

@MainActor func checkDrawing(_ fixture: GraphSnapshot) {
  let size = CGSize(width: 256, height: 128)
  let camera = CanvasCamera(origin: CGPoint(x: 10, y: 12), zoom: 0.25)
  precondition(camera.world(CGPoint(x: 20, y: 17)) == CGPoint(x: 40, y: 20))
  let ctx = CGContext(data: nil, width: 256, height: 128, bitsPerComponent: 8, bytesPerRow: 1024,
    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  let bytes = ctx.data!.assumingMemoryBound(to: UInt8.self)
  func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(127-y)*1024 + x*4 + 3] }
  var scene = fixture
  scene.nodes[1].x = 600
  scene.edges[0] = .init(source: "a", target: "b", kind: "blocks", context: nil,
                         blocking: false, points: [[220, 76], [600, 76]])
  scene.nodes.append(.init(key: "ink", id: "ink", title: "", state: "ink", domain: .notes,
    revision: nil, x: 0, y: 200, objectWidth: 200, objectHeight: 60, weight: 16,
    ink: [[4, 12], [100, 12], [196, 12]], pigment: "blue", pressure: [0, 0, 1]))
  let cache = OverviewInk()
  for overview in [true, true, false] {
    ctx.clear(CGRect(origin: .zero, size: size))
    let surface = CanvasSurface(graph: scene, visible: scene.nodes, edges: scene.edges,
      selectedKeys: ["b"], overview: overview, selection: nil,
      highlight: [:], tint: .blue, camera: camera)
    surface.draw(in: ctx, size: size, ink: cache, displayScale: 1, scheme: .light)
    precondition(alpha(100, 31) > 0 && alpha(0, 0) == 0)
    if overview {
      precondition(alpha(30, 30) > 0 && alpha(180, 30) > alpha(30, 30))
      precondition(alpha(50, 65) > 0 && alpha(50, 74) == 0)
    } else {
      precondition(alpha(30, 30) == 0 && alpha(50, 65) == 0)
    }
  }
  print("PASS native overview, selected silhouette, cached ink, camera and detail connectors")
}
