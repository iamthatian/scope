import CoreGraphics
import Foundation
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

  func fill(_ path: CGPath, _ color: ChartColor) {
    context.setFillColor(color.cgColor)
    context.addPath(path)
    context.fillPath()
  }

  func stroke(_ path: CGPath, _ color: ChartColor, width: CGFloat, dash: [CGFloat] = []) {
    context.setStrokeColor(color.cgColor)
    context.setLineWidth(width)
    context.setLineCap(.round)
    context.setLineJoin(.round)
    context.setLineDash(phase: 0, lengths: dash)
    context.addPath(path)
    context.strokePath()
  }
}

@MainActor private final class GraphTextCache {
  private var titles: [String: NSAttributedString] = [:]
  private var icons: [String: GraphImage] = [:]
  private var isDark: Bool?
  private var tint: ChartColor?
  private var version = -1

  func prepare(_ dark: Bool, _ revision: Int, _ color: ChartColor) {
    if isDark != dark || version != revision || tint != color {
      isDark = dark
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
    let title = NSAttributedString(
      string: node.title,
      attributes: [
        .paragraphStyle: style,
        .font: ChartFont.systemFont(ofSize: 13, weight: .medium),
        .foregroundColor: done ? HaruColors.textSecondary : HaruColors.textPrimary,
        .strikethroughStyle: done ? NSUnderlineStyle.single.rawValue : 0,
      ])
    titles[node.key] = title
    return title
  }

  func icon(_ symbol: String, key: String, color: ChartColor, size: CGFloat, center: CGPoint) {
    if icons[key] == nil {
      #if os(macOS)
        let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
          .applying(.init(paletteColors: [color]))
        icons[key] = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
          .withSymbolConfiguration(config)
      #else
        icons[key] = UIImage(
          systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size))?
          .withTintColor(color, renderingMode: .alwaysOriginal)
      #endif
    }
    guard let icon = icons[key] else { return }
    let rect = CGRect(
      x: center.x - icon.size.width / 2, y: center.y - icon.size.height / 2,
      width: icon.size.width, height: icon.size.height)
    #if os(macOS)
      icon.draw(
        in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
        hints: nil)
    #else
      icon.draw(in: rect)
    #endif
  }
}

final class GraphCanvas: ChartSurface {
  let scene: GraphInteraction
  var tint: ChartColor
  var minimap: Bool
  let action: (GraphAction) -> Void
  var selectionChanged: (Set<String>) -> Void

  private let cache = GraphTextCache()
  private var drawing: NativeDrawing!
  #if os(macOS)
    private var pointerSurface: GraphPointer.Surface!
    private var mapContainer: NSVisualEffectView!
  #else
    private var touchSurface: GraphTouch.Surface!
    private var mapContainer: UIVisualEffectView!
  #endif
  private var mapDrawing: NativeDrawing!
  private var mapInput: GraphMapInput.Surface!

  init(
    scene: GraphInteraction,
    tint: ChartColor,
    minimap: Bool,
    action: @escaping (GraphAction) -> Void,
    selectionChanged: @escaping (Set<String>) -> Void = { _ in }
  ) {
    self.scene = scene
    self.tint = tint
    self.minimap = minimap
    self.action = action
    self.selectionChanged = selectionChanged
    super.init(frame: .zero)
    setup()
  }

  required init?(coder: NSCoder) { nil }

  func update(tint: ChartColor, minimap: Bool) {
    self.tint = tint
    self.minimap = minimap
    #if os(macOS)
      pointerSurface.update(tint: tint, minimap: minimap)
    #endif
    mapContainer.isHidden = !minimap
    redrawSurfaces()
  }

  private func setup() {
    drawing = NativeDrawing { [weak self] context, size, _ in
      guard let self else { return }
      #if os(macOS)
        if self.scene.surface?.accelerated == true { return }
      #endif
      #if GRAPH_PROFILE
        let started = CACurrentMediaTime()
        defer { GraphAppProfile.shared.drawn(started) }
      #endif
      GraphTrace.measure("Render") { self.draw(context, size) }
    }
    addSubview(drawing)

    #if os(macOS)
      pointerSurface = GraphPointer.Surface(
        scene: scene, action: action, tint: tint, minimap: minimap)
      pointerSurface.setAccessibilityElement(false)
      addSubview(pointerSurface)

      mapContainer = NSVisualEffectView()
      mapContainer.material = .popover
      mapContainer.blendingMode = .withinWindow
      mapContainer.state = .followsWindowActiveState
      mapContainer.wantsLayer = true
      mapContainer.layer?.cornerRadius = 8
      mapContainer.layer?.masksToBounds = true
      mapContainer.setAccessibilityLabel("Graph overview")
    #else
      touchSurface = GraphTouch.Surface(scene: scene, action: action)
      touchSurface.isAccessibilityElement = false
      touchSurface.accessibilityElementsHidden = true
      addSubview(touchSurface)

      mapContainer = UIVisualEffectView(effect: UIBlurEffect(style: .systemMaterial))
      mapContainer.layer.cornerRadius = 8
      mapContainer.clipsToBounds = true
      mapContainer.accessibilityLabel = "Graph overview"
    #endif

    mapDrawing = NativeDrawing { [weak self] context, _, _ in
      self?.drawMinimap(context)
    }
    mapInput = GraphMapInput.Surface { [weak self] point in
      self?.handleMinimapPoint(point)
    }

    #if os(macOS)
      mapContainer.addSubview(mapDrawing)
      mapContainer.addSubview(mapInput)
    #else
      mapContainer.contentView.addSubview(mapDrawing)
      mapContainer.contentView.addSubview(mapInput)
    #endif
    mapContainer.isHidden = !minimap
    addSubview(mapContainer)

    scene.onRedraw = { [weak self] in
      self?.redrawSurfaces()
    }
    scene.onSelectionChange = { [weak self] selection in
      #if TASKS
        self?.selectionChanged(selection)
      #endif
    }
  }

  private func redrawSurfaces() {
    #if os(macOS)
      drawing.needsDisplay = true
      if !mapContainer.isHidden { mapDrawing.needsDisplay = true }
    #else
      drawing.setNeedsDisplay()
      if !mapContainer.isHidden { mapDrawing.setNeedsDisplay() }
    #endif
  }

  private func minimapTransform() -> (scale: CGFloat, origin: CGPoint) {
    let r = scene.layout.bounds
    let scale = min(144 / max(1, r.width), 92 / max(1, r.height))
    let origin = CGPoint(x: 76 - r.midX * scale, y: 50 - r.midY * scale)
    return (scale, origin)
  }

  private func drawMinimap(_ context: CGContext) {
    let (scale, origin) = minimapTransform()
    let c = GraphPaint(context: context)
    context.translateBy(x: origin.x, y: origin.y)
    context.scaleBy(x: scale, y: scale)
    for (key, box) in scene.layout.boxes {
      c.fill(CGPath(rect: box, transform: nil), scene.selection.contains(key) ? tint : HaruColors.textSecondary)
    }
    let camera = scene.camera
    let viewRect = CGRect(
      origin: camera.world(.zero),
      size: CGSize(
        width: scene.size.width / camera.scale,
        height: scene.size.height / camera.scale))
    c.stroke(CGPath(rect: viewRect, transform: nil), tint, width: 1.5 / scale)
  }

  private func handleMinimapPoint(_ point: CGPoint) {
    let (scale, origin) = minimapTransform()
    scene.camera.center(
      CGPoint(x: (point.x - origin.x) / scale, y: (point.y - origin.y) / scale),
      at: scene.midpoint)
    scene.redraw()
  }

  private func layoutChildren() {
    drawing.frame = bounds
    #if os(macOS)
      pointerSurface.frame = bounds
      let mapFrame = CGRect(x: bounds.width - 152 - 12, y: bounds.height - 100 - 12, width: 152, height: 100)
      mapContainer.frame = mapFrame
      mapDrawing.frame = mapContainer.bounds
      mapInput.frame = mapContainer.bounds
    #else
      touchSurface.frame = bounds
      let mapFrame = CGRect(x: bounds.width - 152 - 12, y: bounds.height - 100 - 12, width: 152, height: 100)
      mapContainer.frame = mapFrame
      mapDrawing.frame = mapContainer.contentView.bounds
      mapInput.frame = mapContainer.contentView.bounds
    #endif
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() {
      super.layout()
      layoutChildren()
    }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      redrawSurfaces()
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      layoutChildren()
    }

    override var accessibilityElements: [Any]? {
      get {
        guard UIAccessibility.isVoiceOverRunning else { return nil }
        var items: [Any] = scene.layout.keys.compactMap { key in
          guard let node = scene.layout.nodes[key], let box = scene.layout.boxes[key] else { return nil }
          let element = UIAccessibilityElement(accessibilityContainer: self)
          element.accessibilityLabel = node.title
          element.accessibilityValue = description(node)
          element.accessibilityTraits =
            scene.selection.contains(key) ? [.button, .selected] : .button
          let origin = CGPoint(
            x: box.minX * scene.camera.scale + scene.camera.offset.x,
            y: box.minY * scene.camera.scale + scene.camera.offset.y)
          let size = CGSize(
            width: box.width * scene.camera.scale, height: box.height * scene.camera.scale)
          element.accessibilityFrameInContainerSpace = CGRect(origin: origin, size: size)
          element.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: "Open") { [weak self] _ in
              self?.action(.open(key))
              return true
            },
            UIAccessibilityCustomAction(name: "Actions") { [weak self] _ in
              guard let self else { return false }
              self.action(.menu(key, self.scene.midpoint))
              return true
            },
          ]
          return element
        }
        if minimap { items.append(mapContainer!) }
        return items
      }
      set {}
    }
  #endif

  private var isDarkMode: Bool {
    #if os(macOS)
      effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    #else
      traitCollection.userInterfaceStyle == .dark
    #endif
  }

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
    let normal = CGMutablePath()
    let subtle = CGMutablePath()
    let active = CGMutablePath()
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
      let line = CGMutablePath()
      line.addPath(route.path)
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
    ctx.stroke(active, tint.withAlphaComponent(0.85), width: 1.9 / s)
    if let (p, q) = scene.cable {
      let path = CGMutablePath()
      path.move(to: p)
      path.addCurve(
        to: q, control1: CGPoint(x: (p.x + q.x) / 2, y: p.y),
        control2: CGPoint(x: (p.x + q.x) / 2, y: q.y))
      ctx.stroke(path, tint, width: 2 / s)
    }
    let fill = HaruColors.graphSurface
    var labels: [String] = []
    let dots = CGMutablePath()
    let activeDots = CGMutablePath()
    let completed = CGMutablePath()
    let blocked = CGMutablePath()
    let highlighted = CGMutablePath()
    let font: CGFloat = 13
    cache.prepare(isDarkMode, scene.revision, tint)
    for key in g.keys {
      guard let r = g.boxes[key], visible.intersects(r), let n = g.nodes[key] else { continue }
      let chosen = scene.selection.contains(key)
      let hot = scene.hover == key
      let match = scene.matches.contains(key)
      let appearance = n.graphAppearance
      let color: ChartColor = chosen || match ? tint : appearance.color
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
      let border = CGPath(roundedRect: r, cornerWidth: 7, cornerHeight: 7, transform: nil)
      ctx.fill(border, fill)
      if chosen || match { ctx.fill(border, tint.withAlphaComponent(0.09)) }
      ctx.stroke(
        border, chosen || match ? tint : HaruColors.secondaryTone(opacity: hot ? 0.65 : 0.28),
        width: (chosen ? 1.8 : 1) / s)
      let symbol = appearance.symbol
      let iconKey = (chosen || match ? "selected." : n.state + ".") + symbol
      cache.icon(
        symbol, key: iconKey, color: color, size: font, center: CGPoint(x: r.minX + 19, y: r.midY))
      let title = cache.title(n)
      let h = ceil(title.size().height)
      title.draw(
        in: CGRect(x: r.minX + 36, y: r.midY - h / 2, width: max(0, r.width - 46), height: h))
      if g.hiddenPrerequisites.contains(key) {
        cache.icon(
          "checkmark.circle.fill", key: "prerequisite", color: HaruColors.textSecondary, size: 11,
          center: r.origin)
      }
      #if TASKS
        #if os(macOS)
          let handles = hot
        #else
          let handles = chosen
        #endif
        if handles && n.revision != nil {
          for x in [r.minX, r.maxX] {
            let dotRect = CGRect(x: x - 4 / s, y: r.midY - 4 / s, width: 8 / s, height: 8 / s)
            ctx.fill(CGPath(ellipseIn: dotRect, transform: nil), tint)
          }
        }
      #endif
    }
    if scene.overview {
      ctx.fill(dots, HaruColors.textSecondary)
      ctx.fill(activeDots, HaruColors.statusActive)
      ctx.stroke(completed, HaruColors.statusDone, width: 1 / s)
      ctx.fill(blocked, HaruColors.statusBlocked)
      ctx.fill(highlighted, tint)
    }
    for key in labels {
      let r = g.boxes[key]!
      let text = NSAttributedString(
        string: String(g.nodes[key]!.title.prefix(32)),
        attributes: [
          .font: ChartFont.systemFont(ofSize: 12 / s, weight: .medium),
          .foregroundColor: HaruColors.textPrimary,
        ])
      let textSize = CGSize(
        width: min(260 / s, ceil(text.size().width)), height: ceil(text.size().height))
      let box = CGRect(
        x: r.midX - textSize.width / 2, y: r.maxY + 6 / s, width: textSize.width,
        height: textSize.height)
      ctx.fill(
        CGPath(
          roundedRect: box.insetBy(dx: -4 / s, dy: -2 / s), cornerWidth: 4 / s,
          cornerHeight: 4 / s, transform: nil),
        fill)
      text.draw(in: box)
    }
    if let r = scene.marquee {
      let region = CGPath(
        rect: CGRect(
          origin: camera.world(r.origin),
          size: CGSize(width: r.width / s, height: r.height / s)),
        transform: nil)
      ctx.fill(region, tint.withAlphaComponent(0.09))
      ctx.stroke(region, tint, width: 1 / s)
    }
  }
}
