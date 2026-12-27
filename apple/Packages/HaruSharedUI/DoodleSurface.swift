#if canImport(HaruScene)
import HaruScene
import SwiftUI
import QuartzCore

private extension HaruColor {
  init(_ color: Color, in environment: EnvironmentValues) {
    let resolved = color.resolve(in: environment)
    func byte(_ value: Float) -> UInt8 {
      UInt8((min(1, max(0, value)) * 255).rounded())
    }
    self.init(r: byte(resolved.red), g: byte(resolved.green), b: byte(resolved.blue),
              a: byte(resolved.opacity))
  }
}

#if os(macOS)
private typealias SurfaceBase = NSView
#else
private typealias SurfaceBase = UIView
#endif

private final class MetalCanvas: SurfaceBase {
  private let metal = CAMetalLayer()
  private var scene: OpaquePointer?
  private var segments = [HaruSegment]()
  private var previous: DoodleSurface?
  private var lastSize = CGSize.zero
  private var failed = false
  private var colors = (HaruColor(), HaruColor())

  deinit { haru_scene_destroy(scene) }

  func update(_ input: DoodleSurface, environment: EnvironmentValues) {
    guard !failed else { return }
    if scene == nil {
      metal.isOpaque = false
      #if os(macOS)
      wantsLayer = true
      layer?.addSublayer(metal)
      #else
      isOpaque = false
      layer.addSublayer(metal)
      #endif
      scene = haru_scene_create(Unmanaged.passUnretained(metal).toOpaque())
    }
    if previous?.id != input.id || previous?.selection != input.selection
      || previous?.highlight != input.highlight {
      segments.removeAll(keepingCapacity: true)
      for edge in input.edges {
        let active = input.highlight.isEmpty
          ? edge.blocking || edge.source == input.selection || edge.target == input.selection
          : input.highlight[edge.source] == edge.target
        for i in edge.points.indices.dropFirst() {
          let a = edge.points[i-1], b = edge.points[i]
          guard a.count == 2, b.count == 2, a != b else { continue }
          segments.append(HaruSegment(x: Float(a[0]), y: Float(a[1]), endX: Float(b[0]),
            endY: Float(b[1]), dashed: edge.kind != "blocks", head: i == edge.points.count-1,
            active: active))
        }
      }
    }
    previous = input
    colors = (HaruColor(input.tint, in: environment),
              HaruColor(.secondary.opacity(input.selection == nil ? 0.6 : 0.32), in: environment))
    render()
  }

  #if os(macOS)
  override func layout() {
    super.layout()
    if lastSize != bounds.size { render() }
  }
  #else
  override func layoutSubviews() {
    super.layoutSubviews()
    if lastSize != bounds.size { render() }
  }
  #endif

  private func render() {
    guard !failed, let input = previous, bounds.width > 0, bounds.height > 0 else { return }
    lastSize = bounds.size
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    metal.frame = bounds
    metal.contentsScale = input.scale
    CATransaction.commit()
    guard let scene, haru_scene_draw(scene, bounds.width, bounds.height, input.scale,
      Float(input.origin.x), Float(input.origin.y), Float(input.zoom), colors.0, colors.1,
      segments, segments.count) else {
      failed = true
      DispatchQueue.main.async { input.fallback() }
      return
    }
  }
}

struct DoodleSurface {
  let id: UUID
  let edges: [GraphSnapshot.Edge]
  let selection: String?
  let highlight: [String: String]
  let tint: Color
  let origin: CGPoint
  let zoom: CGFloat
  let scale: CGFloat
  let fallback: () -> Void
}

#if os(macOS)
extension DoodleSurface: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { MetalCanvas(frame: .zero) }
  func updateNSView(_ view: NSView, context: Context) {
    (view as? MetalCanvas)?.update(self, environment: context.environment)
  }
}
#else
extension DoodleSurface: UIViewRepresentable {
  func makeUIView(context: Context) -> UIView { MetalCanvas(frame: .zero) }
  func updateUIView(_ view: UIView, context: Context) {
    (view as? MetalCanvas)?.update(self, environment: context.environment)
  }
}
#endif
#endif
