import CoreGraphics
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private struct ScrollTarget: Equatable {
  let key: String?
  let jump: Int
  let scene: UUID?
}

final class GraphViewport: ChartSurface {
  var graph: GraphSnapshot
  var selection: String?
  var focus: String?
  var zoom: CGFloat
  var highlight: [String: String]
  var tint: ChartColor
  var select: (String) -> Void
  var initialPoint: CGPoint?
  var savePoint: ((CGPoint) -> Void)?
  var boardMode: Bool
  var minimap: Bool
  var jump: Int
  var tool: CanvasTool?
  var motion: BoardMotion?
  var selectionSet: Set<String>
  var handles: ((CanvasCamera) -> CanvasHandles?)?
  let card: (GraphSnapshot.Node) -> ChartSurface

  private let cache = CanvasGeometryCache()
  private var hasPositioned = false
  private var compact: Bool?
  private var origin = CGPoint.zero
  private var lastScrollTarget: ScrollTarget?

  private var surface: CanvasSurface!
  #if os(macOS)
    private let scrollView = NSScrollView()
    private let documentView = FlippedDocumentView()
  #else
    private let scrollView = UIScrollView()
    private let documentView = UIView()
    private var scrollDelegate: ScrollDelegate?
  #endif
  private var mountedCards: [String: ChartSurface] = [:]
  private var inputOverlay: CanvasInput?
  private var guidesOverlay: CanvasGuides?
  private var handlesOverlay: CanvasHandles?
  private var minimapOverlay: GraphMinimap?

  #if os(macOS)
    private final class FlippedDocumentView: NSView {
      var onTap: ((CGPoint) -> Void)?
      override var isFlipped: Bool { true }
      override func mouseDown(with event: NSEvent) {
        if let onTap {
          onTap(convert(event.locationInWindow, from: nil))
        } else {
          super.mouseDown(with: event)
        }
      }
    }
  #else
    private final class ScrollDelegate: NSObject, UIScrollViewDelegate {
      weak var owner: GraphViewport?
      init(_ owner: GraphViewport) { self.owner = owner }
      func scrollViewDidScroll(_ scrollView: UIScrollView) {
        owner?.handleScrollOrigin(
          CGPoint(x: -scrollView.contentOffset.x, y: -scrollView.contentOffset.y))
      }
    }
  #endif

  init(
    graph: GraphSnapshot,
    selection: String?,
    focus: String?,
    zoom: CGFloat,
    highlight: [String: String],
    tint: ChartColor,
    select: @escaping (String) -> Void,
    initialPoint: CGPoint? = nil,
    savePoint: ((CGPoint) -> Void)? = nil,
    boardMode: Bool = false,
    minimap: Bool = false,
    jump: Int = 0,
    tool: CanvasTool? = nil,
    motion: BoardMotion? = nil,
    selectionSet: Set<String> = [],
    handles: ((CanvasCamera) -> CanvasHandles?)? = nil,
    card: @escaping (GraphSnapshot.Node) -> ChartSurface
  ) {
    self.graph = graph
    self.selection = selection
    self.focus = focus
    self.zoom = zoom
    self.highlight = highlight
    self.tint = tint
    self.select = select
    self.initialPoint = initialPoint
    self.savePoint = savePoint
    self.boardMode = boardMode
    self.minimap = minimap
    self.jump = jump
    self.tool = tool
    self.motion = motion
    self.selectionSet = selectionSet
    self.handles = handles
    self.card = card
    super.init(frame: .zero)
    setup()
  }

  required init?(coder: NSCoder) { nil }

  func update(
    graph: GraphSnapshot,
    selection: String?,
    focus: String?,
    zoom: CGFloat,
    highlight: [String: String],
    tint: ChartColor,
    boardMode: Bool,
    minimap: Bool,
    jump: Int,
    tool: CanvasTool?,
    motion: BoardMotion?,
    selectionSet: Set<String>,
    handles: ((CanvasCamera) -> CanvasHandles?)?
  ) {
    self.graph = graph
    self.selection = selection
    self.focus = focus
    self.zoom = zoom
    self.highlight = highlight
    self.tint = tint
    self.boardMode = boardMode
    self.minimap = minimap
    self.jump = jump
    self.tool = tool
    self.motion = motion
    self.selectionSet = selectionSet
    self.handles = handles
    if compact == nil || zoom <= 0.38 || zoom >= 0.42 { compact = zoom < 0.4 }
    refresh()
  }

  private func setup() {
    compact = zoom < 0.4
    surface = CanvasSurface(
      graph: graph, visible: [], edges: [], selectedKeys: selectionSet,
      overview: compact ?? false, selection: selection, highlight: highlight,
      tint: tint, camera: CanvasCamera(origin: .zero, zoom: zoom))

    #if os(macOS)
      wantsLayer = true
      layer?.backgroundColor = HaruColors.surfaceSidebar.cgColor
      layer?.cornerRadius = 14
      layer?.masksToBounds = true
      addSubview(surface)

      scrollView.hasHorizontalScroller = true
      scrollView.hasVerticalScroller = true
      scrollView.drawsBackground = false
      scrollView.contentView.postsBoundsChangedNotifications = true
      scrollView.documentView = documentView
      addSubview(scrollView)
      NotificationCenter.default.addObserver(
        self, selector: #selector(macScrollDidChange),
        name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
    #else
      backgroundColor = HaruColors.surfaceSidebar
      layer.cornerRadius = 14
      clipsToBounds = true
      addSubview(surface)

      scrollDelegate = ScrollDelegate(self)
      scrollView.delegate = scrollDelegate
      scrollView.backgroundColor = .clear
      scrollView.addSubview(documentView)
      addSubview(scrollView)

      let tap = UITapGestureRecognizer(target: self, action: #selector(overviewTapped(_:)))
      documentView.addGestureRecognizer(tap)
    #endif
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  private var isVoiceOverRunning: Bool {
    #if os(macOS)
      NSWorkspace.shared.isVoiceOverEnabled
    #else
      UIAccessibility.isVoiceOverRunning
    #endif
  }

  #if os(macOS)
    override var isFlipped: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      layer?.backgroundColor = HaruColors.surfaceSidebar.cgColor
      refresh()
    }
    override func layout() {
      super.layout()
      layoutAndRefresh()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      super.viewWillMove(toWindow: newWindow)
      if newWindow == nil { reportSavedPoint() }
    }
    @objc private func macScrollDidChange() {
      let pt = scrollView.contentView.bounds.origin
      handleScrollOrigin(CGPoint(x: -pt.x, y: -pt.y))
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      layoutAndRefresh()
    }
    override func willMove(toWindow newWindow: UIWindow?) {
      super.willMove(toWindow: newWindow)
      if newWindow == nil { reportSavedPoint() }
    }
    @objc private func overviewTapped(_ gesture: UITapGestureRecognizer) {
      let voiceOver = isVoiceOverRunning
      let overview = !voiceOver && (compact ?? (zoom < 0.4))
      guard overview else { return }
      handleOverviewTap(gesture.location(in: documentView))
    }
  #endif

  private func handleScrollOrigin(_ next: CGPoint) {
    guard origin != next else { return }
    origin = next
    refresh()
  }

  private func documentMetrics() -> (size: CGSize, width: CGFloat, height: CGFloat, padding: CGPoint) {
    let size = bounds.size
    let width = max(size.width, graph.width * zoom)
    let height = max(size.height, graph.height * zoom)
    let padding = CGPoint(
      x: (width - graph.width * zoom) / 2,
      y: (height - graph.height * zoom) / 2)
    return (size, width, height, padding)
  }

  private func reportSavedPoint() {
    let (size, width, height, _) = documentMetrics()
    savePoint?(
      CGPoint(
        x: min(1, max(0, -origin.x / max(1, width - size.width))),
        y: min(1, max(0, -origin.y / max(1, height - size.height)))))
  }

  private func scrollToAnchor(_ anchorPoint: CGPoint) {
    let (size, width, height, _) = documentMetrics()
    let maxX = max(0, width - size.width)
    let maxY = max(0, height - size.height)
    let targetX = min(maxX, max(0, anchorPoint.x * maxX))
    let targetY = min(maxY, max(0, anchorPoint.y * maxY))
    #if os(macOS)
      scrollView.contentView.scroll(to: CGPoint(x: targetX, y: targetY))
      scrollView.reflectScrolledClipView(scrollView.contentView)
      origin = CGPoint(x: -targetX, y: -targetY)
    #else
      scrollView.setContentOffset(CGPoint(x: targetX, y: targetY), animated: false)
      origin = CGPoint(x: -targetX, y: -targetY)
    #endif
  }

  private func handleOverviewTap(_ point: CGPoint) {
    let (_, _, _, padding) = documentMetrics()
    let geometry = cache.resolve(graph)
    let x = (point.x - padding.x) / zoom
    let y = (point.y - padding.y) / zoom
    if let i = geometry.nodes.query(CGRect(x: x, y: y, width: 0.1, height: 0.1)).last(where: {
      !boardMode || graph.hit(graph.nodes[$0], at: CGPoint(x: x, y: y), zoom: zoom)
    }) {
      select(graph.nodes[i].key)
    }
  }

  private func layoutAndRefresh() {
    surface.frame = bounds
    scrollView.frame = bounds
    refresh()
  }

  func refresh() {
    guard bounds.width > 0, bounds.height > 0 else { return }
    let voiceOver = isVoiceOverRunning
    let overview = !voiceOver && (compact ?? (zoom < 0.4))
    let geometry = cache.resolve(graph)
    let anchor = selection ?? focus ?? (boardMode ? nil : graph.nodes.first?.key)
    let (size, width, height, padding) = documentMetrics()

    #if os(macOS)
      if documentView.frame.size != CGSize(width: width, height: height) {
        documentView.frame = CGRect(x: 0, y: 0, width: width, height: height)
      }
      documentView.onTap = overview ? { [weak self] pt in self?.handleOverviewTap(pt) } : nil
    #else
      if documentView.frame.size != CGSize(width: width, height: height) {
        documentView.frame = CGRect(x: 0, y: 0, width: width, height: height)
        scrollView.contentSize = CGSize(width: width, height: height)
      }
    #endif

    let target = ScrollTarget(key: anchor, jump: jump, scene: boardMode ? nil : graph.sceneID)
    if target != lastScrollTarget {
      lastScrollTarget = target
      if !hasPositioned, let initialPoint {
        hasPositioned = true
        scrollToAnchor(initialPoint)
      } else {
        hasPositioned = true
        if let anchor, let index = geometry.byKey[anchor] {
          let box = graph.box(graph.nodes[index])
          let x = (padding.x + box.midX * zoom - size.width / 2) / max(1, width - size.width)
          let y = (padding.y + box.midY * zoom - size.height / 2) / max(1, height - size.height)
          scrollToAnchor(CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y))))
        }
      }
    }

    let offset = CGPoint(x: origin.x + padding.x, y: origin.y + padding.y)
    let camera = CanvasCamera(origin: offset, zoom: zoom)
    let world = camera.viewport(size).insetBy(dx: -220 / zoom, dy: -150 / zoom)
    let (visible, edges) = geometry.visible(graph, in: world, motion: motion, all: voiceOver)

    surface.update(
      graph: graph, visible: visible, edges: edges, selectedKeys: selectionSet,
      overview: overview, selection: selection, highlight: highlight, tint: tint, camera: camera)

    if overview {
      for view in mountedCards.values { view.removeFromSuperview() }
      mountedCards.removeAll(keepingCapacity: true)
    } else {
      let visibleKeys = Set(visible.map(\.key))
      for (key, view) in mountedCards where !visibleKeys.contains(key) {
        view.removeFromSuperview()
        mountedCards.removeValue(forKey: key)
      }
      for node in visible {
        let box = graph.placement(node).rect
        let child = mountedCards[node.key] ?? {
          let v = card(node)
          mountedCards[node.key] = v
          documentView.addSubview(v)
          return v
        }()
        let totalScale = zoom * (node.scale ?? 1)
        let angle = node.rotation ?? 0
        let centerX = padding.x + box.midX * zoom
        let centerY = padding.y + box.midY * zoom
        #if os(macOS)
          child.wantsLayer = true
          child.frame = CGRect(
            x: centerX - box.width / 2, y: centerY - box.height / 2,
            width: box.width, height: box.height)
          var t = CATransform3DIdentity
          t = CATransform3DTranslate(t, box.width / 2, box.height / 2, 0)
          t = CATransform3DRotate(t, angle, 0, 0, 1)
          t = CATransform3DScale(t, totalScale, totalScale, 1)
          t = CATransform3DTranslate(t, -box.width / 2, -box.height / 2, 0)
          child.layer?.transform = t
        #else
          child.transform = .identity
          child.bounds = CGRect(origin: .zero, size: box.size)
          child.center = CGPoint(x: centerX, y: centerY)
          child.transform = CGAffineTransform(rotationAngle: angle).scaledBy(
            x: totalScale, y: totalScale)
        #endif
      }
    }

    if let tool {
      if let existing = inputOverlay {
        existing.update(tool: tool, offset: offset, zoom: zoom, scene: graph, geometry: geometry)
        existing.frame = bounds
      } else {
        let overlay = CanvasInput(
          tool: tool, offset: offset, zoom: zoom, scene: graph, geometry: geometry)
        overlay.frame = bounds
        addSubview(overlay)
        inputOverlay = overlay
      }
    } else {
      inputOverlay?.removeFromSuperview()
      inputOverlay = nil
    }

    if let motion, motion.guideX != nil || motion.guideY != nil {
      if let existing = guidesOverlay {
        existing.update(camera: camera, x: motion.guideX, y: motion.guideY)
        existing.frame = bounds
      } else {
        let overlay = CanvasGuides(camera: camera, x: motion.guideX, y: motion.guideY)
        overlay.frame = bounds
        addSubview(overlay)
        guidesOverlay = overlay
      }
    } else {
      guidesOverlay?.removeFromSuperview()
      guidesOverlay = nil
    }

    handlesOverlay?.removeFromSuperview()
    handlesOverlay = nil
    if let nextHandles = handles?(camera) {
      nextHandles.frame = bounds
      addSubview(nextHandles)
      handlesOverlay = nextHandles
    }

    if minimap && !voiceOver {
      let viewRect = CGRect(
        x: -offset.x / zoom, y: -offset.y / zoom,
        width: size.width / zoom, height: size.height / zoom)
      let mapFrame = CGRect(x: size.width - 160 - 8, y: size.height - 110 - 8, width: 160, height: 110)
      if let existing = minimapOverlay {
        existing.update(graph: graph, viewport: viewRect, selection: selection)
        existing.frame = mapFrame
      } else {
        let overlay = GraphMinimap(graph: graph, viewport: viewRect, selection: selection) {
          [weak self] point in
          guard let self else { return }
          let (s, w, h, p) = self.documentMetrics()
          let x = (p.x + point.x * self.zoom - s.width / 2) / max(1, w - s.width)
          let y = (p.y + point.y * self.zoom - s.height / 2) / max(1, h - s.height)
          self.scrollToAnchor(CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y))))
        }
        overlay.frame = mapFrame
        addSubview(overlay)
        minimapOverlay = overlay
      }
    } else {
      minimapOverlay?.removeFromSuperview()
      minimapOverlay = nil
    }
  }
}
