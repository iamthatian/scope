import SwiftUI
#if os(macOS)
import AppKit
private typealias GraphImage = NSImage
#else
import UIKit
private typealias GraphImage = UIImage
#endif

/// Share Core Graphics drawing between the UIKit surface and AppKit fallback.
/// The accelerated Mac renderer still owns its display link.
struct GraphPaint {
  let context: CGContext
  func fill(_ path: Path, _ color: Color) {
    context.setFillColor(ChartColor(color).cgColor)
    context.addPath(path.cgPath)
    context.fillPath()
  }
  func stroke(_ path: Path, _ color: Color, width: CGFloat, dash: [CGFloat] = []) {
    context.setStrokeColor(ChartColor(color).cgColor)
    context.setLineWidth(width)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineDash(phase: 0, lengths: dash)
    context.addPath(path.cgPath)
    context.strokePath()
  }
}

@MainActor private final class GraphTextCache {
  private var titles: [String: NSAttributedString] = [:]
  private var icons: [String: GraphImage] = [:]
  private var scheme: ColorScheme?
  private var tint: Color?
  private var version = -1

  func prepare(_ appearance: ColorScheme, _ revision: Int, _ color: Color) {
    if scheme != appearance || version != revision || tint != color {
      scheme = appearance
      version = revision
      tint = color
      titles.removeAll(keepingCapacity: true)
      icons.removeAll(keepingCapacity: true)
    }
  }

  func title(_ node: GraphSnapshot.Node) -> NSAttributedString {
    if let title = titles[node.key] { return title }
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    let done = node.state == "completed"
    let title = NSAttributedString(string: node.title, attributes: [
      .paragraphStyle: style, .font: ChartFont.systemFont(ofSize: 13, weight: .medium),
      .foregroundColor: ChartColor(done ? Color.secondary : Color.primary),
      .strikethroughStyle: done ? NSUnderlineStyle.single.rawValue : 0
    ])
    titles[node.key] = title
    return title
  }

  func icon(_ symbol: String, key: String, color: Color, size: CGFloat, center: CGPoint) {
    if icons[key] == nil {
      #if os(macOS)
      let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
        .applying(.init(paletteColors: [NSColor(color)]))
      icons[key] = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
      #else
      icons[key] = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size))?
        .withTintColor(UIColor(color), renderingMode: .alwaysOriginal)
      #endif
    }
    guard let icon = icons[key] else { return }
    let rect = CGRect(x: center.x - icon.size.width / 2, y: center.y - icon.size.height / 2,
                      width: icon.size.width, height: icon.size.height)
    #if os(macOS)
    icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    #else
    icon.draw(in: rect)
    #endif
  }
}

struct GraphCanvas: View {
  @ObservedObject var scene: GraphInteraction
  let tint: Color
  let minimap: Bool
  let action: (GraphAction) -> Void
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.colorScheme) private var scheme
  @GraphState private var cache = GraphTextCache()

  var body: some View {
    NativeDrawing { context, size, _ in
      #if os(macOS)
        if scene.surface?.accelerated == true { return }
      #endif
      #if GRAPH_PROFILE
        let started = CACurrentMediaTime()
        defer { GraphAppProfile.shared.drawn(started) }
      #endif
      GraphTrace.measure("Render") { draw(context, size) }
    }
    .contentShape(Rectangle())
    #if os(macOS)
      .overlay {
        GraphPointer(scene: scene, action: action, tint: tint, minimap: minimap)
        .accessibilityHidden(true)
      }
    #else
      .overlay { GraphTouch(scene: scene, action: action).accessibilityHidden(true) }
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

  private func draw(_ context: CGContext, _ size: CGSize) {
    let ctx = GraphPaint(context: context)
    let camera = scene.camera
    let s = camera.scale
    let g = scene.layout
    let visible = CGRect(
      origin: camera.world(.zero), size: CGSize(width: size.width / s, height: size.height / s)
    )
    .insetBy(dx: -90 / s, dy: -48 / s)
    context.translateBy(x: camera.offset.x, y: camera.offset.y)
    context.scaleBy(x: s, y: s)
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
    ctx.stroke(subtle, HaruColors.secondaryTone(opacity: 0.36 * fade), width: 1 / s)
    ctx.stroke(normal, HaruColors.secondaryTone(opacity: 0.68 * fade), width: 1.35 / s)
    ctx.stroke(active, tint.opacity(0.85), width: 1.9 / s)
    if let (p, q) = scene.cable {
      var path = Path()
      path.move(to: p)
      path.addCurve(
        to: q, control1: CGPoint(x: (p.x + q.x) / 2, y: p.y),
        control2: CGPoint(x: (p.x + q.x) / 2, y: q.y))
      ctx.stroke(path, tint, width: 2 / s)
    }
    let fill = HaruColors.graphSurface
    var labels: [String] = []
    var dots = Path()
    var activeDots = Path()
    var completed = Path()
    var blocked = Path()
    var highlighted = Path()
    let font: CGFloat = 13
    cache.prepare(scheme, scene.revision, tint)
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
      ctx.fill(border, fill)
      if chosen || match { ctx.fill(border, tint.opacity(0.09)) }
      ctx.stroke(
        border, chosen || match ? tint : HaruColors.secondaryTone(opacity: hot ? 0.65 : 0.28),
        width: (chosen ? 1.8 : 1) / s)
      let symbol = appearance.symbol
      let iconKey = (chosen || match ? "selected." : n.state + ".") + symbol
      cache.icon(symbol, key: iconKey, color: color, size: font, center: CGPoint(x: r.minX + 19, y: r.midY))
      let title = cache.title(n)
      let h = ceil(title.size().height)
      title.draw(in: CGRect(x: r.minX + 36, y: r.midY - h / 2, width: max(0, r.width - 46), height: h))
      if g.hiddenPrerequisites.contains(key) {
        cache.icon("checkmark.circle.fill", key: "prerequisite", color: .secondary, size: 11, center: r.origin)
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
              tint)
          }
        }
      #endif
    }
    if scene.overview {
      ctx.fill(dots, .secondary)
      ctx.fill(activeDots, HaruColors.statusActive)
      ctx.stroke(completed, HaruColors.statusDone, width: 1 / s)
      ctx.fill(blocked, HaruColors.statusBlocked)
      ctx.fill(highlighted, tint)
    }
    for key in labels {
      let r = g.boxes[key]!
      let text = NSAttributedString(string: String(g.nodes[key]!.title.prefix(32)),
        attributes: [.font: ChartFont.systemFont(ofSize: 12 / s, weight: .medium),
                     .foregroundColor: ChartColor(Color.primary)])
      let size = CGSize(width: min(260 / s, ceil(text.size().width)), height: ceil(text.size().height))
      let box = CGRect(
        x: r.midX - size.width / 2, y: r.maxY + 6 / s, width: size.width, height: size.height)
      ctx.fill(
        Path(roundedRect: box.insetBy(dx: -4 / s, dy: -2 / s), cornerRadius: 4 / s),
        fill)
      text.draw(in: box)
    }
    if let r = scene.marquee {
      let region = Path(
        CGRect(
          origin: camera.world(r.origin), size: CGSize(width: r.width / s, height: r.height / s)))
      ctx.fill(region, tint.opacity(0.09))
      ctx.stroke(region, tint, width: 1 / s)
    }
  }

  private var map: some View {
    let r = scene.layout.bounds
    let scale = min(144 / max(1, r.width), 92 / max(1, r.height))
    let origin = CGPoint(x: 76 - r.midX * scale, y: 50 - r.midY * scale)
    return NativeDrawing { context, _, _ in
      let c = GraphPaint(context: context)
      context.translateBy(x: origin.x, y: origin.y)
      context.scaleBy(x: scale, y: scale)
      for (key, box) in scene.layout.boxes {
        c.fill(Path(box), scene.selection.contains(key) ? tint : .secondary)
      }
      let camera = scene.camera
      c.stroke(
        Path(
          CGRect(
            origin: camera.world(.zero),
            size: CGSize(
              width: scene.size.width / camera.scale,
              height: scene.size.height / camera.scale))), tint,
        width: 1.5 / scale)
    }
    .frame(width: 152, height: 100).background(.regularMaterial, in: .rect(cornerRadius: 8))
    .clipped()
    .overlay {
      GraphMapInput { point in
        scene.camera.center(CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale),
          at: scene.midpoint)
        scene.redraw()
      }
    }.accessibilityLabel("Graph overview")
  }
}
