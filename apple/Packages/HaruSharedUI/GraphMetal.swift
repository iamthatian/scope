#if os(macOS)
  import AppKit
  import Metal
  import QuartzCore
  import SwiftUI

  // A frame is a single ordered stream of quads. All distances entering the shader
  // are screen points, including line thickness and the signed distance AA fringe.
  @MainActor final class GraphMetal {
    private typealias V = SIMD4<Float>
    private struct Quad {
      var rect: V
      var color: V
      var detail: V
      var uv: V = .zero
    }

    private static let source = """
      #include <metal_stdlib>
      using namespace metal;
      struct Quad { float4 rect, color, detail, uv; };
      struct Output {
        float4 position [[position]];
        float2 point;
        float4 color [[flat]];
        float4 shape [[flat]];
        float2 tex;
      };
      vertex Output graphVertex(const device Quad *items [[buffer(0)]],
          constant float2 &viewport [[buffer(1)]], uint id [[vertex_id]], uint index [[instance_id]]) {
        Quad q = items[index];
        float2 corner = float2(id & 1, id >> 1);
        float2 axis = q.detail.zw;
        float2 local = (corner - 0.5) * q.rect.zw;
        float2 p = q.rect.xy + float2(axis.x*local.x-axis.y*local.y,axis.y*local.x+axis.x*local.y);
        Output out;
        out.position = float4(p/viewport*float2(2,-2)+float2(-1,1),0,1);
        out.point = local;
        out.color = q.color;
        out.shape = float4(q.rect.zw*0.5-1,q.detail.xy);
        out.tex = q.uv.xy + corner*q.uv.zw;
        return out;
      }
      fragment float4 graphFragment(Output in [[stage_in]], texture2d<float> atlas [[texture(0)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float alpha;
        if (in.shape.z < 0) {
          // Average the pixel footprint when reducing a glyph. This keeps
          // thin strokes from flickering as the camera crosses a pixel.
          float2 dx = dfdx(in.tex)*0.25, dy = dfdy(in.tex)*0.25;
          if (abs(dx.x)*4096 > 0.25) {
            alpha = (atlas.sample(s,in.tex-dx-dy).r + atlas.sample(s,in.tex-dx+dy).r
                   + atlas.sample(s,in.tex+dx-dy).r + atlas.sample(s,in.tex+dx+dy).r)*0.25;
          } else {
            alpha = atlas.sample(s,in.tex).r;
          }
        } else {
          float radius = in.shape.z;
          float2 d = abs(in.point) - in.shape.xy + radius;
          float distance = length(max(d,0.0)) + min(max(d.x,d.y),0.0) - radius;
          if (in.shape.w > 0) distance = abs(distance + in.shape.w*0.5) - in.shape.w*0.5;
          alpha = saturate(0.5-distance/max(fwidth(distance),0.001));
        }
        return float4(in.color.rgb,in.color.a*alpha);
      }
      """

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    // Allocate 4 MiB pages on demand. A changed projection gets fresh pages,
    // so uploads never overwrite a tile that an earlier command still samples.
    private static let tilesPerPage = 8 * 21
    private var pages: [MTLTexture] = []
    private var batches: [(offset: Int, page: Int)] = []
    private var slots: [String: Int] = [:]
    private var quads: [Quad] = []
    private var projection: UUID?
    private var orderedNodes: [GraphSnapshot.Node] = []
    let layer = CAMetalLayer()
    private var camera = GraphCamera()
    private func screen(_ p: CGPoint) -> CGPoint {
      CGPoint(x: p.x * camera.scale + camera.offset.x, y: p.y * camera.scale + camera.offset.y)
    }

    init?() {
      guard let gpu = MTLCreateSystemDefaultDevice(), let commands = gpu.makeCommandQueue(),
        let lib = try? gpu.makeLibrary(source: Self.source, options: nil)
      else { return nil }
      let desc = MTLRenderPipelineDescriptor()
      desc.vertexFunction = lib.makeFunction(name: "graphVertex")
      desc.fragmentFunction = lib.makeFunction(name: "graphFragment")
      let color = desc.colorAttachments[0]!
      color.pixelFormat = .bgra8Unorm
      color.isBlendingEnabled = true
      color.sourceRGBBlendFactor = .sourceAlpha
      color.destinationRGBBlendFactor = .oneMinusSourceAlpha
      color.sourceAlphaBlendFactor = .one
      color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
      guard let state = try? gpu.makeRenderPipelineState(descriptor: desc) else { return nil }
      device = gpu
      queue = commands
      pipeline = state
      layer.device = gpu
      layer.pixelFormat = .bgra8Unorm
      layer.isOpaque = false
      layer.framebufferOnly = true
      layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
      layer.actions = ["bounds": NSNull(), "position": NSNull(), "contents": NSNull()]
    }

    private func shape(
      _ p: CGPoint, _ w: CGFloat, _ h: CGFloat, _ radius: CGFloat, _ color: V, _ stroke: CGFloat = 0
    ) {
      quads.append(
        Quad(
          rect: V(Float(p.x), Float(p.y), Float(w + 2), Float(h + 2)),
          color: color, detail: V(Float(radius), Float(stroke), 1, 0)))
    }
    private func segment(_ a: CGPoint, _ b: CGPoint, _ width: CGFloat, _ color: V) {
      let dx = b.x - a.x
      let dy = b.y - a.y
      let length = hypot(dx, dy)
      guard length > 0.001 else { return }
      quads.append(
        Quad(
          rect: V(
            Float((a.x + b.x) / 2), Float((a.y + b.y) / 2), Float(length + width + 2),
            Float(width + 2)),
          color: color, detail: V(Float(width / 2), 0, Float(dx / length), Float(dy / length))))
    }

    // Subdivide in screen space. The same routine handles cubic dependencies,
    // rounded obstacle detours, and the temporary connection under the pointer.
    private func stroke(_ path: CGPath, _ width: CGFloat, _ color: V) {
      var p = CGPoint.zero
      path.applyWithBlock { raw in
        let element = raw.pointee
        let points = element.points
        switch element.type {
        case .moveToPoint: p = self.screen(points[0])
        case .addLineToPoint:
          let q = self.screen(points[0])
          self.segment(p, q, width, color)
          p = q
        case .addCurveToPoint, .addQuadCurveToPoint:
          let cubic = element.type == .addCurveToPoint
          let a = p
          let b = self.screen(points[0])
          let c = cubic ? self.screen(points[1]) : b
          let d = self.screen(points[cubic ? 2 : 1])
          self.curve(a, b, c, d, cubic, width, color)
          p = d
        default: break
        }
      }
    }

    private func curve(
      _ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint,
      _ cubic: Bool, _ width: CGFloat, _ color: V
    ) {
      var p = a
      let bend = max(
        abs(a.x - 2 * b.x + c.x), abs(a.y - 2 * b.y + c.y), abs(b.x - 2 * c.x + d.x),
        abs(b.y - 2 * c.y + d.y))
      let steps = max(3, min(80, Int(ceil(sqrt(4 * bend)))))
      for i in 1...steps {
        let t = CGFloat(i) / CGFloat(steps)
        let u = 1 - t
        let f = cubic ? u * u * u : u * u
        let g = cubic ? 3 * u * u * t : 2 * u * t
        let h = cubic ? 3 * u * t * t : 0
        let j = cubic ? t * t * t : t * t
        let q = CGPoint(
          x: a.x * f + b.x * g + c.x * h + d.x * j, y: a.y * f + b.y * g + c.y * h + d.y * j)
        self.segment(p, q, width, color)
        p = q
      }
    }

    private func addPage() -> Bool {
      let texture = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .r8Unorm, width: 4096, height: 1024, mipmapped: false)
      texture.usage = .shaderRead
      texture.storageMode = .shared
      guard let page = device.makeTexture(descriptor: texture) else { return false }
      pages.append(page)
      return true
    }

    // Each 512x48 tile is a 2x alpha mask. Scaling and tinting happen on the GPU.
    private func label(
      _ key: String, _ value: String, icon: Bool = false, at p: CGPoint,
      width: CGFloat, scale: CGFloat, color: V
    ) {
      guard width > 0 else { return }
      let slot: Int
      if let found = slots[key] {
        slot = found
      } else {
        slot = slots.count
        guard slot / Self.tilesPerPage < pages.count || addPage(),
          let context = CGContext(
            data: nil, width: 512, height: 48, bitsPerComponent: 8, bytesPerRow: 2048,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return }
        context.scaleBy(x: 2, y: 2)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        if icon {
          NSImage(systemSymbolName: value, accessibilityDescription: nil)?.draw(
            in: CGRect(x: 0, y: 5, width: 14, height: 14))
        } else {
          let style = NSMutableParagraphStyle()
          style.lineBreakMode = .byTruncatingTail
          (value as NSString).draw(
            in: CGRect(x: 0, y: 4, width: min(254, width), height: 16),
            withAttributes: [
              .font: NSFont.systemFont(ofSize: 13, weight: .medium),
              .foregroundColor: NSColor(HaruColors.onDarkSurface), .paragraphStyle: style,
            ])
        }
        NSGraphicsContext.restoreGraphicsState()
        guard let data = context.data else { return }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        for pixel in 0..<(512 * 48) { bytes[pixel] = bytes[pixel * 4 + 3] }
        let tile = slot % Self.tilesPerPage
        pages[slot / Self.tilesPerPage].replace(
          region: MTLRegionMake2D((tile % 8) * 512, (tile / 8) * 48, 512, 48), mipmapLevel: 0,
          withBytes: data, bytesPerRow: 512)
        slots[key] = slot
      }
      let tile = slot % Self.tilesPerPage
      let page = slot / Self.tilesPerPage
      if batches.last?.page != page { batches.append((quads.count, page)) }
      // The texture region is fixed in card coordinates. Only the quad scales.
      let maskWidth = min(width, 254)
      let w = maskWidth * scale
      quads.append(
        Quad(
          rect: V(Float(p.x + w / 2), Float(p.y), Float(w), Float(24 * scale)),
          color: color, detail: V(-1, 0, 1, 0),
          uv: V(
            Float(tile % 8) / 8, Float(tile / 8) * 48 / 1024, Float(maskWidth) * 2 / 4096, 48 / 1024
          )))
    }

    private func populate(_ scene: GraphInteraction, size: CGSize, dark: Bool, tint: NSColor) {
      camera = scene.camera
      let s = camera.scale
      let g = scene.layout
      let overview = scene.overview
      let visible = CGRect(
        origin: camera.world(.zero), size: CGSize(width: size.width / s, height: size.height / s)
      )
      .insetBy(dx: -12 / s, dy: -12 / s)
      let ink: Float = dark ? 0.94 : 0.09
      let neutral = V(ink, ink, ink, 0.6)
      let fill: V = dark ? V(0.165, 0.165, 0.165, 1) : V(1, 1, 1, 1)
      let rgb =
        tint.usingColorSpace(.sRGB) ?? NSColor(HaruColors.accent)
      let accent = V(
        Float(rgb.redComponent), Float(rgb.greenComponent), Float(rgb.blueComponent), 1)
      let text = V(ink, ink, ink, 1)
      let drawingAppearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      func semanticVector(_ color: Color) -> V {
        var out = neutral
        let resolve = {
          if let srgb = NSColor(color).usingColorSpace(.sRGB) {
            out = V(
              Float(srgb.redComponent), Float(srgb.greenComponent), Float(srgb.blueComponent),
              Float(srgb.alphaComponent))
          }
        }
        if let drawingAppearance {
          drawingAppearance.performAsCurrentDrawingAppearance(resolve)
        } else {
          resolve()
        }
        return out
      }
      quads.removeAll(keepingCapacity: true)
      batches = [(0, 0)]
      if projection != g.identity {
        slots.removeAll(keepingCapacity: true)
        pages.removeAll(keepingCapacity: true)
        orderedNodes = g.keys.compactMap { g.nodes[$0] }
        projection = g.identity
      }
      let selected = scene.selection
      let matches = scene.matches
      let critical = scene.critical
      let single = selected.count == 1 ? selected.first : nil
      func chosenKey(_ key: String) -> Bool {
        if let single { return key == single }
        return !selected.isEmpty && selected.contains(key)
      }
      for (i, route) in scene.geometry.routes.enumerated() {
        guard route.bounds.insetBy(dx: -8 / s, dy: -8 / s).intersects(visible) else { continue }
        let e = g.edges[i]
        let lit =
          scene.edge == i || chosenKey(e.source)
          || chosenKey(e.target)
          || e.source == scene.hover || e.target == scene.hover
          || (!critical.isEmpty && critical.contains(e.source) && critical.contains(e.target))
        let structural = e.dependency || e.hierarchy
        if !lit && !structural && overview && route.bounds.width * s > 400 { continue }
        let width: CGFloat = lit ? 1.9 : structural ? 1.35 : 1
        var color = lit ? accent : neutral
        color.w = lit ? 0.86 : (structural ? 0.52 : 0.29) * (overview ? 0.55 : 1)
        let tip = screen(route.tip)
        if let (a, b) = route.controls, route.origin.y == a.y, a.y == b.y, b.y == route.tip.y {
          segment(
            screen(overview ? route.sourceCenter : route.origin),
            overview ? screen(route.targetCenter) : tip, width, color)
        } else {
          if let (a, b) = route.controls {
            curve(screen(route.origin), screen(a), screen(b), tip, true, width, color)
          } else {
            stroke(route.path, width, color)
          }
          if overview {
            segment(screen(route.sourceCenter), screen(route.origin), width, color)
            segment(tip, screen(route.targetCenter), width, color)
          }
        }
        if e.directed && (!overview || lit) {
          let length: CGFloat = e.dependency ? 7 : 5
          for delta: CGFloat in [-0.49, 0.49] {
            segment(
              tip,
              CGPoint(
                x: tip.x - length * cos(route.angle + delta),
                y: tip.y - length * sin(route.angle + delta)), width, color)
          }
        }
      }
      if let (p, q) = scene.cable {
        let path = CGMutablePath()
        path.move(to: p)
        path.addCurve(
          to: q, control1: CGPoint(x: (p.x + q.x) / 2, y: p.y),
          control2: CGPoint(x: (p.x + q.x) / 2, y: q.y))
        stroke(path, 2, accent)
      }
      var captions: [String] = []
      for node in orderedNodes {
        let key = node.key
        guard let box = g.boxes[key], box.intersects(visible) else {
          continue
        }
        let mid = screen(CGPoint(x: box.midX, y: box.midY))
        let chosen = chosenKey(key)
        let hot = scene.hover == key
        let match = !matches.isEmpty && matches.contains(key)
        let appearance = node.graphAppearance
        let icon =
          chosen || match
          ? accent
          : (node.state == "default" || appearance.color == HaruColors.statusNeutral
            ? neutral : semanticVector(appearance.color))
        if overview {
          let d = max(3, min(10, 36 * s))
          shape(mid, d, d, d / 2, hot ? accent : icon, node.state == "completed" ? 1 : 0)
          if hot || chosen || match { captions.append(key) }
          continue
        }
        let w = box.width * s
        let h = box.height * s
        let left = mid.x - w / 2
        shape(mid, w, h, 7 * s, fill)
        var border = neutral
        border.w = hot ? 0.55 : 0.22
        if chosen || match {
          var wash = accent
          wash.w = 0.09
          shape(mid, w, h, 7 * s, wash)
          border = accent
        }
        shape(mid, w, h, 7 * s, border, chosen ? 1.8 : 1)
        label(
          "icon." + appearance.symbol, appearance.symbol, icon: true,
          at: CGPoint(x: left + 12 * s, y: mid.y), width: 14,
          scale: s, color: icon)
        let start = left + 36 * s
        label(
          "title." + key, node.title, at: CGPoint(x: start, y: mid.y),
          width: box.width - 46, scale: s, color: node.state == "completed" ? neutral : text)
        if node.state == "completed" {
          segment(CGPoint(x: start, y: mid.y), CGPoint(x: left + w - 12 * s, y: mid.y), 1, neutral)
        }
        if g.hiddenPrerequisites.contains(key) {
          label(
            "icon.checkmark.circle.fill", "checkmark.circle.fill", icon: true,
            at: CGPoint(x: left - 7 * s, y: mid.y - h / 2),
            width: 14, scale: s, color: neutral)
        }
        #if TASKS
          if hot && node.revision != nil {
            for x in [left, left + w] { shape(CGPoint(x: x, y: mid.y), 8, 8, 4, accent) }
          }
        #endif
      }
      for key in captions {
        let box = g.boxes[key]!
        let p = screen(CGPoint(x: box.midX, y: box.maxY))
        let width = box.width - 32
        shape(CGPoint(x: p.x, y: p.y + 16), width, 23, 4, fill)
        label(
          "caption." + key, g.nodes[key]!.title,
          at: CGPoint(x: p.x - width / 2 + 5, y: p.y + 16), width: width - 10, scale: 1, color: text
        )
      }
      if let r = scene.marquee {
        var wash = accent
        wash.w = 0.1
        let p = CGPoint(x: r.midX, y: r.midY)
        shape(p, r.width, r.height, 0, wash)
        shape(p, r.width, r.height, 0, accent, 1)
      }
    }

    func render(
      _ scene: GraphInteraction, update: CAMetalDisplayLink.Update, size: CGSize, dark: Bool,
      tint: NSColor
    ) -> Bool {
      guard size.width > 0, size.height > 0 else { return true }
      #if GRAPH_PROFILE
        let started = CACurrentMediaTime()
        defer { GraphAppProfile.shared.drawn(started) }
      #endif
      return GraphTrace.measure("Render") {
        let frame = update.drawable
        populate(scene, size: size, dark: dark, tint: tint)
        guard let command = queue.makeCommandBuffer() else { return false }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = frame.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        guard let encoder = command.makeRenderCommandEncoder(descriptor: pass) else { return false }
        encoder.setRenderPipelineState(pipeline)
        var viewport = SIMD2(Float(size.width), Float(size.height))
        encoder.setVertexBytes(&viewport, length: MemoryLayout.size(ofValue: viewport), index: 1)

        if !quads.isEmpty {
          guard
            let buffer = quads.withUnsafeBytes({ bytes in
              device.makeBuffer(
                bytes: bytes.baseAddress!, length: bytes.count, options: .storageModeShared)
            })
          else {
            encoder.endEncoding()
            return false
          }
          encoder.setVertexBuffer(buffer, offset: 0, index: 0)
          guard !pages.isEmpty || addPage() else {
            encoder.endEncoding()
            return false
          }
          for (i, batch) in batches.enumerated() {
            let end = i + 1 == batches.count ? quads.count : batches[i + 1].offset
            guard end > batch.offset else { continue }
            encoder.setFragmentTexture(pages[batch.page], index: 0)
            encoder.drawPrimitives(
              type: .triangleStrip, vertexStart: 0, vertexCount: 4,
              instanceCount: end - batch.offset, baseInstance: batch.offset)
          }
        }
        encoder.endEncoding()
        #if GRAPH_PROFILE
          GraphAppProfile.shared.track(update, command: command)
        #endif
        command.present(frame)
        command.commit()
        return true
      }
    }
  }
#endif
