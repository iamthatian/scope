import SwiftUI

// Resolved text uses the canvas environment. Reuse it during pan and drag, and
// discard the cache when typography, appearance, or the projection changes.
private final class GraphTextCache {
  var titles: [String: GraphicsContext.ResolvedText] = [:]
  var icons: [String: GraphicsContext.ResolvedText] = [:]
  var scheme: ColorScheme?
  var version = -1

  func prepare(_ appearance: ColorScheme, _ revision: Int) {
    if scheme != appearance || version != revision {
      scheme = appearance
      version = revision
      titles.removeAll(keepingCapacity: true)
      icons.removeAll(keepingCapacity: true)
    }
  }
}

struct GraphCanvas: View {
  @ObservedObject var scene: GraphInteraction
  let tint: Color
  let minimap: Bool
  let action: (GraphAction) -> Void
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.colorScheme) private var scheme
  @GraphState private var pinch: CGFloat?
  @GraphState private var cache = GraphTextCache()

  var body: some View {
    Canvas { context, size in
      #if os(macOS)
        if scene.surface?.accelerated == true { return }
      #endif
      #if GRAPH_PROFILE
        let started = CACurrentMediaTime()
        defer { GraphAppProfile.shared.drawn(started) }
      #endif
      GraphTrace.measure("Render") { draw(&context, size) }
    }
    .contentShape(Rectangle())
    #if os(macOS)
      .overlay {
        GraphPointer(scene: scene, action: action, tint: tint, minimap: minimap)
        .accessibilityHidden(true)
      }
    #else
      .gesture(
        DragGesture(minimumDistance: 0).onChanged { v in
          guard pinch == nil else { return }
          if !scene.dragging { scene.begin(v.startLocation) }
          scene.drag(v.location)
        }.onEnded { scene.finish($0.location, action: action) }
      )
      .simultaneousGesture(
        MagnifyGesture().onChanged { v in
          if pinch == nil {
            if scene.dragging { scene.cancel() }
            pinch = scene.camera.scale
          }
          scene.camera.zoom((pinch ?? 1) * v.magnification, at: v.startLocation)
          scene.redraw()
        }.onEnded { _ in pinch = nil }
      )
      .simultaneousGesture(
        SpatialTapGesture(count: 2).onEnded {
          if let key = scene.hit($0.location) { action(.open(key)) }
        }
      )
      .contextMenu {
        if let k = scene.selection.first {
          Button("Task actions") { action(.menu(k, scene.midpoint)) }
        }
      }
    #endif
    .accessibilityRepresentation {
      if voiceOver {
        VStack {
          ForEach(scene.layout.keys, id: \.self) { key in
            if let node = scene.layout.nodes[key] {
              Button(node.title) { scene.locate(key) }
                .accessibilityValue(description(node))
                .accessibilityAddTraits(scene.selection.contains(key) ? .isSelected : [])
                .accessibilityAction(named: "Open") { action(.open(key)) }
                .accessibilityAction(named: "Actions") { action(.menu(key, scene.midpoint)) }
            }
          }
        }
      }
    }
    .overlay(alignment: .bottomTrailing) { if minimap { map.padding(12) } }
    .onChange(of: scene.selection) {
      #if TASKS
        selectionChanged(scene.selection)
      #endif
    }
    .transaction { $0.animation = nil }
  }

  var selectionChanged: (Set<String>) -> Void = { _ in }

  private func description(_ node: GraphSnapshot.Node) -> String {
    let g = scene.layout
    let links = (g.incident[node.key] ?? []).map { i in
      let e = g.edges[i]
      return e.label(from: node.key) + " " + (g.nodes[e.other(node.key)]?.title ?? "")
    }
    return ([node.state] + links).joined(separator: ", ")
  }

  private func draw(_ ctx: inout GraphicsContext, _ size: CGSize) {
    let camera = scene.camera
    let s = camera.scale
    let g = scene.layout
    let visible = CGRect(
      origin: camera.world(.zero), size: CGSize(width: size.width / s, height: size.height / s)
    )
    .insetBy(dx: -90 / s, dy: -48 / s)
    ctx.translateBy(x: camera.offset.x, y: camera.offset.y)
    ctx.scaleBy(x: s, y: s)
    var normal = Path()
    var subtle = Path()
    var active = Path()
    for (i, route) in scene.geometry.routes.enumerated() {
      guard route.bounds.insetBy(dx: -8 / s, dy: -8 / s).intersects(visible) else { continue }
      let e = g.edges[i]
      let lit =
        scene.edge == i || scene.selection.contains(e.source) || scene.selection.contains(e.target)
        || e.source == scene.hover || e.target == scene.hover
        || (scene.critical.contains(e.source) && scene.critical.contains(e.target))
      if !lit && !e.dependency && !e.hierarchy && scene.overview && route.bounds.width * s > 400 {
        continue
      }
      var line = Path(route.path)
      if scene.overview, let source = g.boxes[e.source], let target = g.boxes[e.target] {
        // Dots replace cards at this level. Continue the port segments to the dot centers.
        line.move(to: route.origin)
        line.addLine(to: CGPoint(x: source.midX, y: source.midY))
        line.move(to: route.tip)
        line.addLine(to: CGPoint(x: target.midX, y: target.midY))
      }
      if e.directed && (!scene.overview || lit) {
        let length: CGFloat = (e.dependency ? 7 : 5) / s
        for delta: CGFloat in [-0.49, 0.49] {
          line.move(to: route.tip)
          line.addLine(
            to: CGPoint(
              x: route.tip.x - length * cos(route.angle + delta),
              y: route.tip.y - length * sin(route.angle + delta)))
        }
      }
      if lit {
        active.addPath(line)
      } else if e.dependency || e.hierarchy {
        normal.addPath(line)
      } else {
        subtle.addPath(line)
      }
    }
    let fade: Double = scene.overview ? 0.55 : 1
    ctx.stroke(subtle, with: .color(HaruColors.secondaryTone(opacity: 0.36 * fade)), lineWidth: 1 / s)
    ctx.stroke(
      normal, with: .color(HaruColors.secondaryTone(opacity: 0.68 * fade)),
      style: StrokeStyle(lineWidth: 1.35 / s, lineCap: .round, lineJoin: .round))
    ctx.stroke(
      active, with: .color(tint.opacity(0.85)),
      style: StrokeStyle(lineWidth: 1.9 / s, lineCap: .round, lineJoin: .round))
    if let (p, q) = scene.cable {
      var path = Path()
      path.move(to: p)
      path.addCurve(
        to: q, control1: CGPoint(x: (p.x + q.x) / 2, y: p.y),
        control2: CGPoint(x: (p.x + q.x) / 2, y: q.y))
      ctx.stroke(path, with: .color(tint), lineWidth: 2 / s)
    }
    let fill = HaruColors.graphSurface
    var labels: [String] = []
    var dots = Path()
    var activeDots = Path()
    var completed = Path()
    var blocked = Path()
    var highlighted = Path()
    let font: CGFloat = 13
    cache.prepare(scheme, scene.revision)
    for key in g.keys {
      guard let r = g.boxes[key], visible.intersects(r), let n = g.nodes[key] else { continue }
      let chosen = scene.selection.contains(key)
      let hot = scene.hover == key
      let match = scene.matches.contains(key)
      let appearance = n.graphAppearance
      let color: Color = chosen || match ? tint : appearance.color
      if scene.overview {
        let d = max(3, min(10, 36 * s))
        let rect = CGRect(
          x: r.midX - d / (2 * s), y: r.midY - d / (2 * s), width: d / s, height: d / s)
        if chosen || hot || match {
          highlighted.addEllipse(in: rect)
        } else if n.state == "completed" {
          completed.addEllipse(in: rect)
        } else if n.state == "blocked" {
          blocked.addEllipse(in: rect)
        } else if n.state == "inProgress" {
          activeDots.addEllipse(in: rect)
        } else {
          dots.addEllipse(in: rect)
        }
        if chosen || hot || match { labels.append(key) }
        continue
      }
      let border = Path(roundedRect: r, cornerRadius: 7)
      ctx.fill(border, with: .color(fill))
      if chosen || match { ctx.fill(border, with: .color(tint.opacity(0.09))) }
      ctx.stroke(
        border, with: .color(chosen || match ? tint : HaruColors.secondaryTone(opacity: hot ? 0.65 : 0.28)),
        lineWidth: (chosen ? 1.8 : 1) / s)
      let symbol = appearance.symbol
      let iconKey = (chosen || match ? "selected." : n.state + ".") + symbol
      if cache.icons[iconKey] == nil {
        cache.icons[iconKey] = ctx.resolve(
          Text(Image(systemName: symbol)).font(.system(size: font)).foregroundColor(color))
      }
      ctx.draw(cache.icons[iconKey]!, at: CGPoint(x: r.minX + 19, y: r.midY))
      if cache.titles[key] == nil {
        cache.titles[key] = ctx.resolve(
          Text(n.title).font(.system(size: font, weight: .medium))
            .strikethrough(n.state == "completed").foregroundColor(
              n.state == "completed" ? .secondary : .primary))
      }
      ctx.draw(
        cache.titles[key]!,
        in: CGRect(
          x: r.minX + 36, y: r.midY - font * 0.64, width: r.width - 46, height: font * 1.28))
      if g.hiddenPrerequisites.contains(key) {
        ctx.draw(
          Text(Image(systemName: "checkmark.circle.fill")).font(.system(size: 11))
            .foregroundColor(.secondary),
          at: CGPoint(x: r.minX, y: r.minY))
      }
      #if TASKS
        #if os(macOS)
          let handles = hot
        #else
          let handles = chosen
        #endif
        if handles && n.revision != nil {
          for x in [r.minX, r.maxX] {
            ctx.fill(
              Path(ellipseIn: CGRect(x: x - 4 / s, y: r.midY - 4 / s, width: 8 / s, height: 8 / s)),
              with: .color(tint))
          }
        }
      #endif
    }
    if scene.overview {
      ctx.fill(dots, with: .color(.secondary))
      ctx.fill(activeDots, with: .color(HaruColors.statusActive))
      ctx.stroke(completed, with: .color(HaruColors.statusDone), lineWidth: 1 / s)
      ctx.fill(blocked, with: .color(HaruColors.statusBlocked))
      ctx.fill(highlighted, with: .color(tint))
    }
    for key in labels {
      let r = g.boxes[key]!
      let text = ctx.resolve(
        Text(String(g.nodes[key]!.title.prefix(32))).font(.system(size: 12 / s, weight: .medium)))
      let size = text.measure(in: CGSize(width: 260 / s, height: 18 / s))
      let box = CGRect(
        x: r.midX - size.width / 2, y: r.maxY + 6 / s, width: size.width, height: size.height)
      ctx.fill(
        Path(roundedRect: box.insetBy(dx: -4 / s, dy: -2 / s), cornerRadius: 4 / s),
        with: .color(fill))
      ctx.draw(text, in: box)
    }
    if let r = scene.marquee {
      let region = Path(
        CGRect(
          origin: camera.world(r.origin), size: CGSize(width: r.width / s, height: r.height / s)))
      ctx.fill(region, with: .color(tint.opacity(0.09)))
      ctx.stroke(region, with: .color(tint), lineWidth: 1 / s)
    }
  }

  private var map: some View {
    let r = scene.layout.bounds
    let scale = min(144 / max(1, r.width), 92 / max(1, r.height))
    let origin = CGPoint(x: 76 - r.midX * scale, y: 50 - r.midY * scale)
    return Canvas { c, _ in
      c.translateBy(x: origin.x, y: origin.y)
      c.scaleBy(x: scale, y: scale)
      for (key, box) in scene.layout.boxes {
        c.fill(Path(box), with: .color(scene.selection.contains(key) ? tint : .secondary))
      }
      let camera = scene.camera
      c.stroke(
        Path(
          CGRect(
            origin: camera.world(.zero),
            size: CGSize(
              width: scene.size.width / camera.scale,
              height: scene.size.height / camera.scale))), with: .color(tint),
        lineWidth: 1.5 / scale)
    }
    .frame(width: 152, height: 100).background(.regularMaterial, in: .rect(cornerRadius: 8))
    .clipped()
    .contentShape(Rectangle()).gesture(
      DragGesture(minimumDistance: 0).onChanged {
        scene.camera.center(
          CGPoint(x: ($0.location.x - origin.x) / scale, y: ($0.location.y - origin.y) / scale),
          at: scene.midpoint)
        scene.redraw()
      }
    ).accessibilityLabel("Graph overview")
  }
}
