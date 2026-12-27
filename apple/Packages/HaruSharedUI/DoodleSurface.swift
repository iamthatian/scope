#if canImport(HaruScene)
  import HaruScene
  import SwiftUI
  import QuartzCore

  extension HaruColor {
    fileprivate init(_ color: Color, in environment: EnvironmentValues) {
      let resolved = color.resolve(in: environment)
      func byte(_ value: Float) -> UInt8 {
        UInt8((min(1, max(0, value)) * 255).rounded())
      }
      self.init(
        r: byte(resolved.red), g: byte(resolved.green), b: byte(resolved.blue),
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
    private var boxes = [HaruBox]()
    private var segments = [HaruSegment]()
    private var previous: DoodleSurface?
    private var lastSize = CGSize.zero
    private var scheme: ColorScheme?
    private var failed = false
    private var colors = (HaruColor(), HaruColor())

    deinit { haru_scene_destroy(scene) }

    func update(_ input: DoodleSurface, environment: EnvironmentValues) {
      guard !failed else { return }
      #if SCENE_BENCH
        let started = CACurrentMediaTime()
      #endif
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
      // Coordinates stay in world space. Only rebuild buffers when the visible
      // objects change, including pans between equal-sized sets.
      let changed = previous?.id != input.id || previous?.overview != input.overview
        || previous?.selection != input.selection
      let cardsChanged = changed || (input.overview &&
        previous?.visible.elementsEqual(input.visible, by: { $0.key == $1.key }) != true)
      if cardsChanged || previous?.highlight != input.highlight
        || previous?.edges != input.edges || scheme != environment.colorScheme {
        scheme = environment.colorScheme
        segments.removeAll(keepingCapacity: true)
        for edge in input.edges {
          let active =
            input.highlight.isEmpty
            ? edge.blocking || edge.source == input.selection || edge.target == input.selection
            : input.highlight[edge.source] == edge.target
          for i in edge.points.indices.dropFirst() {
            let a = edge.points[i - 1]
            let b = edge.points[i]
            guard a.count == 2, b.count == 2, a != b else { continue }
            segments.append(
              HaruSegment(
                x: Float(a[0]), y: Float(a[1]), endX: Float(b[0]),
                endY: Float(b[1]), dashed: edge.kind != "blocks", head: i == edge.points.count - 1,
                active: active, stroke: 0, r: 0, g: 0, b: 0, a: 0))
          }
        }
        if input.overview {
          for node in input.visible {
            guard let ink = node.ink else { continue }
            let color: Color
            switch node.pigment {
            case "blue": color = .blue
            case "red": color = .red
            case "green": color = .green
            default: color = .primary
            }
            let c = HaruColor(color, in: environment)
            for (i, pair) in zip(ink, ink.dropFirst()).enumerated() {
              let (a,b) = pair
              segments.append(
                HaruSegment(
                  x: Float(node.x + a[0]), y: Float(node.y + a[1]),
                  endX: Float(node.x + b[0]), endY: Float(node.y + b[1]), dashed: false,
                  head: false,
                  active: false, stroke: Float(InkDynamics.width(node.weight ?? 3, node.pressure, i)), r: c.r, g: c.g, b: c.b, a: c.a))
            }
          }
        }
      }
      if cardsChanged || previous?.selectedKeys != input.selectedKeys {
        boxes =
          input.overview
          ? input.visible.filter { $0.ink == nil }.map {
            HaruBox(
              x: Float($0.x), y: Float($0.y), width: Float($0.objectWidth ?? input.graph.cardWidth),
              height: Float($0.objectHeight ?? input.graph.cardHeight),
              active: $0.key == input.selection || input.selectedKeys.contains($0.key))
          } : []
      }
      previous = input
      colors = (
        HaruColor(input.tint, in: environment),
        HaruColor(.secondary.opacity(input.selection == nil ? 0.6 : 0.32), in: environment)
      )
      render()
      #if SCENE_BENCH
        if let scene, !failed, lastSize != .zero {
          SceneSamples.shared.record(
            id: input.id, cpu: CACurrentMediaTime() - started,
            gpu: haru_scene_gpu_ns(scene), count: 1)
        }
      #endif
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
      if metal.frame != bounds || metal.contentsScale != input.scale {
        CATransaction.begin()
      CATransaction.setDisableActions(true)
      metal.frame = bounds
      metal.contentsScale = input.scale
        CATransaction.commit()
      }
      guard let scene,
        haru_scene_draw(
          scene, bounds.width, bounds.height, input.scale,
          Float(input.origin.x), Float(input.origin.y), Float(input.zoom), colors.0, colors.1,
          segments, segments.count, boxes, boxes.count)
      else {
        failed = true
        DispatchQueue.main.async { input.fallback() }
        return
      }
    }
  }

  struct DoodleSurface {
    let graph: GraphSnapshot
    let visible: [GraphSnapshot.Node]
    let edges: [GraphSnapshot.Edge]
    let selectedKeys: Set<String>
    let overview: Bool
    var id: UUID { graph.sceneID }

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
