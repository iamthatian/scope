import CoreGraphics
import Foundation
#if os(macOS)
import AppKit
import QuartzCore
#else
import UIKit
#endif

struct GraphMemory: Codable {
  var camera: GraphCamera?
  var selection: Set<String> = []
  var positions: [String: CGRect] = [:]
}

enum GraphAction {
  case open(String)
  case menu(String, CGPoint)
  case connect(String, String?, Bool, CGPoint)
  case remove(Int)
  case save
}

@MainActor final class GraphInteraction {
  #if os(macOS)
    weak var surface: GraphPointer.Surface?
    private var reportedSelection = Set<String>()
  #endif
  var onRedraw: (() -> Void)?
  var onSelectionChange: ((Set<String>) -> Void)?
  private var lastNotifiedSelection = Set<String>()

  var geometry = GraphGeometry(GraphLayout())
  var layout: GraphLayout { geometry.layout }
  var size = CGSize.zero
  var camera = GraphCamera()
  var selection: Set<String> = []
  var edge: Int?
  var hover: String?
  var matches = Set<String>()
  var critical = Set<String>()
  var pins: [String: CGPoint] = [:]
  var overview = false
  var midpoint: CGPoint { CGPoint(x: size.width / 2, y: size.height / 2) }
  var revision = 0
  var scope = ""
  var dragging: Bool { gesture != nil }
  private enum Gesture {
    case pan(CGPoint)
    case move([String: CGPoint])
    case marquee(Set<String>)
    case link(String, Bool)
    case edge
  }
  private var gesture: Gesture?
  private var movedNodes = false
  private var start = CGPoint.zero
  private var cursor = CGPoint.zero
  private var refinement: Task<Void, Never>?
  var marquee: CGRect? {
    guard case .marquee = gesture else { return nil }
    return CGRect(x: start.x, y: start.y, width: cursor.x - start.x, height: cursor.y - start.y)
      .standardized
  }
  var cable: (CGPoint, CGPoint)? {
    guard case .link(let key, let input) = gesture, let r = layout.boxes[key] else { return nil }
    return (CGPoint(x: input ? r.minX : r.maxX, y: r.midY), camera.world(cursor))
  }

  func notifyChange() {
    if lastNotifiedSelection != selection {
      lastNotifiedSelection = selection
      onSelectionChange?(selection)
    }
    onRedraw?()
  }

  func redraw() {
    overview = camera.scale < (overview ? 0.37 : 0.31)
    #if os(macOS)
      if let surface, surface.accelerated {
        surface.requestFrame()
        // Keep camera and drag events out of fallback redraws. Details and accessibility
        // only need selection changes. The optional map follows the camera.
        if reportedSelection == selection && !surface.minimap { return }
        reportedSelection = selection
      }
    #endif
    notifyChange()
  }

  func fit() {
    let r = layout.bounds
    guard !r.isNull else { return }
    camera.scale = max(0.001, min(1, (size.width - 72) / r.width, (size.height - 72) / r.height))
    camera.center(CGPoint(x: r.midX, y: r.midY), at: midpoint)
    redraw()
  }

  func locate(_ key: String) {
    guard let r = layout.boxes[key] else { return }
    selection = [key]
    edge = nil
    camera.scale = max(0.85, camera.scale)
    camera.center(CGPoint(x: r.midX, y: r.midY), at: midpoint)
    redraw()
  }

  func hit(_ point: CGPoint, padding: CGFloat = 0) -> String? {
    GraphTrace.measure("Hit test") {
      let p = camera.world(point)
      if overview {
        var nearest: String?
        var radius = max(6, padding) / camera.scale
        for (key, box) in layout.boxes {
          let distance = hypot(box.midX - p.x, box.midY - p.y)
          if distance < radius {
            nearest = key
            radius = distance
          }
        }
        return nearest
      }
      return layout.keys.last {
        layout.boxes[$0]!.insetBy(dx: -padding / camera.scale, dy: -padding / camera.scale)
          .contains(p)
      }
    }
  }

  func hoverAt(_ point: CGPoint?) {
    let key = point.flatMap { hit($0, padding: 8) }
    if hover != key {
      hover = key
      redraw()
    }
  }

  func begin(_ point: CGPoint, shift: Bool = false, pan: Bool = false) {
    movedNodes = false
    start = point
    cursor = point
    let p = camera.world(point)
    edge = nil
    if pan {
      gesture = .pan(camera.offset)
    } else if let key = hit(point, padding: 7), let r = layout.boxes[key] {
      #if TASKS
        #if os(macOS)
          let handles = key == hover
        #else
          let handles = selection.contains(key)
        #endif
        if !overview, handles, layout.nodes[key]?.revision != nil,
          abs(p.y - r.midY) * camera.scale < 9,
          min(abs(p.x - r.minX), abs(p.x - r.maxX)) * camera.scale < 9
        {
          gesture = .link(key, p.x < r.midX)
          redraw()
          return
        }
      #endif
      if shift {
        if selection.contains(key) { selection.remove(key) } else { selection.insert(key) }
      } else if !selection.contains(key) {
        selection = [key]
      }
      gesture = .move(
        Dictionary(
          uniqueKeysWithValues: selection.compactMap { k in layout.boxes[k].map { (k, $0.origin) } }
        ))
    } else if shift {
      gesture = .marquee(selection)
    } else if let index = geometry.routes.indices.reversed().first(where: {
      geometry.routes[$0].hit(p, scale: camera.scale)
    }) {
      selection = []
      edge = index
      gesture = .edge
    } else {
      gesture = .pan(camera.offset)
    }
    redraw()
  }

  func drag(_ point: CGPoint) {
    cursor = point
    let dx = point.x - start.x
    let dy = point.y - start.y
    switch gesture {
    case .move(let origins):
      guard hypot(dx, dy) > 2 || movedNodes else { return }
      movedNodes = true
      geometry.move(origins, by: CGPoint(x: dx / camera.scale, y: dy / camera.scale))
    case .pan(let offset):
      camera.offset = CGPoint(x: offset.x + dx, y: offset.y + dy)
    case .marquee(let prior):
      let r = marquee!
      let region = CGRect(
        origin: camera.world(r.origin),
        size: CGSize(width: r.width / camera.scale, height: r.height / camera.scale))
      selection = prior.union(layout.keys.filter { layout.boxes[$0]!.intersects(region) })
    default:
      break
    }
    redraw()
  }

  func finish(
    _ point: CGPoint, shift: Bool = false, pan: Bool = false, action: (GraphAction) -> Void
  ) {
    guard let current = gesture else { return }
    let moved = hypot(point.x - start.x, point.y - start.y) > 2
    if moved { drag(point) }
    gesture = nil
    switch current {
    case .link(let key, let input):
      let target = hit(point)
      if target != key { action(.connect(key, target, input, point)) }
    case .pan:
      if !moved && !pan { selection = [] }
    case .move(let origins):
      if moved {
        for k in origins.keys { pins[k] = layout.boxes[k]?.origin }
        revision += 1
        refine()
        action(.save)
      } else {
        if movedNodes {
          geometry.move(origins, by: .zero)
          refine()
        }
        if !shift, let key = hit(start) { selection = [key] }
      }
    default:
      break
    }
    redraw()
  }

  func cancel() {
    switch gesture {
    case .move(let origins):
      geometry.move(origins, by: .zero)
      refine()
    case .pan(let offset):
      camera.offset = offset
    case .marquee(let prior):
      selection = prior
    case nil:
      selection = []
      edge = nil
    default:
      break
    }
    gesture = nil
    redraw()
  }

  func refine() {
    refinement?.cancel()
    let version = revision
    let snapshot = layout
    refinement = Task { [weak self] in
      let refined = await Task.detached { GraphGeometry(snapshot) }.value
      guard let self, !Task.isCancelled, version == revision, !dragging else { return }
      geometry = refined
      redraw()
    }
  }

  func navigate(_ dx: CGFloat, _ dy: CGFloat) {
    guard let key = selection.sorted().first, let origin = layout.boxes[key] else {
      if let first = layout.keys.first { locate(first) }
      return
    }
    var best = CGFloat.infinity
    var target: String?
    for (k, r) in layout.boxes {
      let x = r.midX - origin.midX
      let y = r.midY - origin.midY
      let forward = dx * x + dy * y
      let score = forward + 2 * abs(dx * y - dy * x)
      if forward > 0 && score < best {
        best = score
        target = k
      }
    }
    if let target { locate(target) }
  }
}

#if os(macOS)
  enum GraphPointer {
    final class Surface: NSView, CAMetalDisplayLinkDelegate {
      private var clock: CAMetalDisplayLink?
      weak var scene: GraphInteraction?
      var action: (GraphAction) -> Void = { _ in }
      private var space = false
      var minimap = false
      private var renderer: GraphMetal?
      private var attempted = false
      private var pending = false
      private var settlingFrames = 0
      private var dark = false
      private var tint: NSColor = HaruColors.accent
      private var rawTint: NSColor = HaruColors.accent
      var accelerated: Bool { renderer != nil }

      init(
        scene: GraphInteraction,
        action: @escaping (GraphAction) -> Void,
        tint: NSColor,
        minimap: Bool
      ) {
        self.scene = scene
        self.action = action
        self.minimap = minimap
        self.rawTint = tint
        super.init(frame: .zero)
        scene.surface = self
        refreshAppearanceStyle()
        #if GRAPH_PROFILE
          GraphAppProfile.shared.surface = self
        #endif
      }

      required init?(coder: NSCoder) { nil }

      func update(tint: NSColor, minimap: Bool) {
        self.minimap = minimap
        self.rawTint = tint
        refreshAppearanceStyle()
      }

      func setStyle(_ dark: Bool, _ tint: NSColor) {
        guard self.dark != dark || self.tint != tint else { return }
        self.dark = dark
        self.tint = tint
        requestFrame()
      }

      private func refreshAppearanceStyle() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var resolved = HaruColors.accent
        effectiveAppearance.performAsCurrentDrawingAppearance {
          resolved = rawTint.usingColorSpace(.sRGB) ?? HaruColors.accent
        }
        setStyle(isDark, resolved)
      }

      override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearanceStyle()
      }

      override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(
          self, name: InteractionContext.interrupted, object: nil)
        if let window {
          NotificationCenter.default.addObserver(
            self, selector: #selector(clearSceneHover),
            name: InteractionContext.interrupted, object: window)
        } else {
          clearSceneHover()
        }
        NotificationCenter.default.removeObserver(
          self, name: NSWindow.didChangeScreenNotification, object: nil)
        guard let window else {
          clock?.invalidate()
          clock = nil
          pending = false
          return
        }
        refreshAppearanceStyle()
        // Offscreen cacheDisplay snapshots omit drawable layers.
        #if !HARU_BENCH
          if !attempted {
            attempted = true
            #if GRAPH_PROFILE
              if ProcessInfo.processInfo.environment["GRAPH_BASELINE"] != nil { return }
            #endif
            guard let metal = GraphMetal() else { return }
            wantsLayer = true
            layer?.addSublayer(metal.layer)
            renderer = metal
            DispatchQueue.main.async { [weak self] in self?.scene?.notifyChange() }
          }
          if let renderer, clock == nil {
            let driver = CAMetalDisplayLink(metalLayer: renderer.layer)
            driver.delegate = self
            driver.preferredFrameLatency = 1
            driver.isPaused = true
            driver.add(to: .main, forMode: .common)
            clock = driver
          }
          NotificationCenter.default.addObserver(
            self, selector: #selector(displayChanged), name: NSWindow.didChangeScreenNotification,
            object: window)
          displayChanged()
        #endif
      }

      @objc private func displayChanged() {
        guard let clock else { return }
        // Request the display's native cadence while interacting. The link
        // pauses after the last drawable settles, including on ProMotion.
        let rate = Float(max(1, window?.screen?.maximumFramesPerSecond ?? 60))
        clock.preferredFrameRateRange = CAFrameRateRange(
          minimum: rate, maximum: rate, preferred: rate)
        requestFrame()
      }

      override func layout() {
        super.layout()
        requestFrame()
      }

      override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        requestFrame()
      }

      func requestFrame() {
        guard let clock, let renderer, let window, !bounds.isEmpty else { return }
        let scale = window.backingScaleFactor
        if renderer.layer.frame != bounds || renderer.layer.contentsScale != scale {
          renderer.layer.frame = bounds
          renderer.layer.contentsScale = scale
          renderer.layer.drawableSize = CGSize(
            width: bounds.width * scale, height: bounds.height * scale)
        }
        pending = true
        if clock.isPaused { clock.isPaused = false }
      }

      #if GRAPH_PROFILE
        func profileRate(_ range: CAFrameRateRange) {
          clock?.preferredFrameRateRange = range
          clock?.isPaused = false
        }
      #endif

      // Pull the latest camera and geometry once a drawable is ready. Event
      // callbacks never wait for a free texture or queue obsolete frames.
      func metalDisplayLink(
        _ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update
      ) {
        #if GRAPH_PROFILE
          if GraphAppProfile.shared.running {
            GraphAppProfile.shared.tick()
            if !pending { return }
          }
        #endif
        // Keep presenting the final geometry until it has traversed the
        // drawable queue, including after an isolated click or zoom step.
        if pending {
          settlingFrames = renderer?.layer.maximumDrawableCount ?? 0
        } else if settlingFrames > 0 {
          settlingFrames -= 1
        } else {
          link.isPaused = true
          return
        }
        pending = false
        guard let scene, let renderer, !bounds.isEmpty else { return }
        if !renderer.render(
          scene, update: update, size: bounds.size, dark: dark, tint: tint)
        {
          link.invalidate()
          clock = nil
          renderer.layer.removeFromSuperlayer()
          self.renderer = nil
          scene.notifyChange()
        }
      }

      override var isFlipped: Bool { true }
      override var acceptsFirstResponder: Bool { true }
      override func resignFirstResponder() -> Bool {
        space = false
        return super.resignFirstResponder()
      }

      override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
          NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self))
      }

      func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
      @objc private func clearSceneHover() { scene?.hoverAt(nil) }
      override func mouseMoved(with e: NSEvent) {
        guard window?.interaction.permits(.hover, self) == true else { return clearSceneHover() }
        scene?.hoverAt(point(e))
      }
      override func mouseExited(with e: NSEvent) { scene?.hoverAt(nil) }
      override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        if e.modifierFlags.contains(.control) {
          rightMouseDown(with: e)
          return
        }
        if e.clickCount == 2, let k = scene?.hit(point(e)) {
          action(.open(k))
          return
        }
        scene?.begin(point(e), shift: e.modifierFlags.contains(.shift), pan: space)
      }
      override func mouseDragged(with e: NSEvent) { scene?.drag(point(e)) }
      override func mouseUp(with e: NSEvent) {
        scene?.finish(point(e), shift: e.modifierFlags.contains(.shift), pan: space, action: action)
      }
      override func rightMouseDown(with e: NSEvent) {
        if let key = scene?.hit(point(e)) { action(.menu(key, point(e))) }
      }
      override func scrollWheel(with e: NSEvent) {
        guard let scene, !scene.dragging else { return }
        let factor: CGFloat = e.hasPreciseScrollingDeltas ? 1 : 14
        scene.camera.offset.x += e.scrollingDeltaX * factor
        scene.camera.offset.y += e.scrollingDeltaY * factor
        scene.redraw()
      }
      override func magnify(with e: NSEvent) {
        magnify(by: e.magnification, at: point(e))
      }
      func magnify(by delta: CGFloat, at anchor: CGPoint) {
        guard let scene, !scene.dragging else { return }
        scene.camera.zoom(scene.camera.scale * (1 + delta), at: anchor)
        scene.redraw()
      }
      override func keyDown(with e: NSEvent) {
        guard let scene else { return }
        switch e.keyCode {
        case 49: space = true
        case 53: scene.cancel()
        case 51, 117: if let edge = scene.edge { action(.remove(edge)) }
        case 123: scene.navigate(-1, 0)
        case 124: scene.navigate(1, 0)
        case 125: scene.navigate(0, 1)
        case 126: scene.navigate(0, -1)
        case 36: if let key = scene.selection.first { action(.open(key)) }
        default: super.keyDown(with: e)
        }
      }
      override func keyUp(with e: NSEvent) {
        if e.keyCode == 49 { space = false } else { super.keyUp(with: e) }
      }
    }
  }
#endif
