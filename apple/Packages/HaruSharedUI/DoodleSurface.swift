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

  // The queue owns all submissions. An outstanding job retains the surface
  // (and Doodle retains its layer) even when SwiftUI removes the view.
  private final class Renderer: @unchecked Sendable {
    let handle: OpaquePointer
    let queue = DispatchQueue(label: "Haru.Doodle", qos: .userInteractive)
    init?(_ layer: CAMetalLayer) {
      guard let scene = haru_scene_create(Unmanaged.passUnretained(layer).toOpaque()) else { return nil }
      handle = scene
    }
    deinit { haru_scene_destroy(handle) }
  }

  private final class MetalCanvas: SurfaceBase {
    private let metal = CAMetalLayer()
    private var scene: Renderer?
    #if os(macOS)
      private var submitting = false
      private var pending = false
    #endif
    private var boxes = [HaruBox]()
    private var segments = [HaruSegment]()
    private var previous: DoodleSurface?
    private var lastSize = CGSize.zero
    private var scheme: ColorScheme?
    private var failed = false
    private var colors = (HaruColor(), HaruColor())



    func update(_ input: DoodleSurface, environment: EnvironmentValues) {
      guard !failed else { return }
      let started = CACurrentMediaTime()
      if scene == nil {
        metal.isOpaque = false
        #if os(macOS)
          wantsLayer = true
          layer?.addSublayer(metal)
        #else
          isOpaque = false
          layer.addSublayer(metal)
        #endif
        scene = Renderer(metal)
      }
      // Coordinates stay in world space. Only rebuild buffers when the visible
      // objects change, including pans between equal-sized sets.
      let changed = previous?.id != input.id || previous?.overview != input.overview
        || previous?.selection != input.selection
      let cardsChanged = changed || (input.overview &&
        previous?.visible.elementsEqual(input.visible, by: { $0.key == $1.key && $0.x == $1.x && $0.y == $1.y }) != true)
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
            case "blue": color = HaruColors.namedColor("blue") ?? .primary
            case "red": color = HaruColors.namedColor("red") ?? .primary
            case "green": color = HaruColors.namedColor("green") ?? .primary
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
        HaruColor(HaruColors.secondaryTone(opacity: input.selection == nil ? 0.6 : 0.32), in: environment)
      )
      render(preparation: CACurrentMediaTime() - started)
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

    private func render(preparation: Double = 0) {
      guard !failed, let input = previous, bounds.width > 0, bounds.height > 0 else { return }
      guard let scene else { fail(input); return }
      #if os(macOS)
        // Never queue a backlog of stale camera positions behind nextDrawable.
        if submitting { pending = true; pendingPreparation = preparation; return }
        submitting = true
      #endif
      lastSize = bounds.size
      if metal.frame != bounds || metal.contentsScale != input.scale {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metal.frame = bounds
        metal.contentsScale = input.scale
        CATransaction.commit()
      }
      let size = lastSize, origin = input.origin, zoom = input.zoom, scale = input.scale
      let id = input.id
      let draw: @Sendable () -> Bool = { [segments, boxes, colors] in
        haru_scene_draw(scene.handle, size.width, size.height, scale,
          Float(origin.x), Float(origin.y), Float(zoom), colors.0, colors.1,
          segments, segments.count, boxes, boxes.count)
      }
      #if os(macOS)
        scene.queue.async { [weak self] in
          let start = CACurrentMediaTime()
          let ok = draw()
          let elapsed = CACurrentMediaTime() - start
          DispatchQueue.main.async { [weak self] in
            guard let self, let latest = self.previous else { return }
            self.submitting = false
            guard ok else { self.fail(latest); return }
            #if SCENE_BENCH
              SceneSamples.shared.record(id: id, cpu: preparation + elapsed,
                gpu: haru_scene_gpu_ns(scene.handle), count: 1)
            #endif
            if self.pending {
              self.pending = false
              self.render(preparation: self.pendingPreparation)
            }
          }
        }
      #else
        let start = CACurrentMediaTime()
        guard draw() else { fail(input); return }
        #if SCENE_BENCH
          SceneSamples.shared.record(id: id, cpu: preparation + CACurrentMediaTime() - start,
            gpu: haru_scene_gpu_ns(scene.handle), count: 1)
        #endif
      #endif
    }
    private var pendingPreparation = 0.0
    private func fail(_ input: DoodleSurface) {
      failed = true
      DispatchQueue.main.async { input.fallback() }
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
