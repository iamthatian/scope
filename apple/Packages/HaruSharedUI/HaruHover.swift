import SwiftUI

enum NavigationSource { case pointer, keyboard }

struct HoverState<ID: Hashable> {
  private(set) var hoveredID: ID?

  @discardableResult
  mutating func move(to target: ID?) -> Bool {
    guard hoveredID != target else { return false }
    hoveredID = target
    return true
  }

  mutating func invalidate(_ id: ID) {
    if hoveredID == id { hoveredID = nil }
  }
}

/// The viewport keeps just the ID while a lazy row is unmounted. Only
/// presentation callbacks for the current and previous regions are invoked.
final class HoverScope {
  var state = HoverState<AnyHashable>()

  func reconcile(_ contains: (AnyHashable) -> Bool) {
    if let id = state.hoveredID, !contains(id) { state.invalidate(id) }
  }
}

extension EnvironmentValues {
  @Entry var haruHoverScope: HoverScope? = nil
}

#if os(macOS)
import AppKit

/// One registration per native table or mounted SwiftUI region. None participates
/// in responder hit testing. Scroll and layout never invoke the resolver.
@MainActor protocol HoverTarget: NSView {
  var tooltip: Bool { get }
  func movePointer(to point: CGPoint)
  func clearHover()
  func exitTooltip()
}

extension HoverTarget {
  var tooltip: Bool { false }
  func exitTooltip() { clearHover() }
}

/// An opaque overlay surface that blocks hover targets layered behind it
/// without blocking its own descendants or higher overlays.
@MainActor protocol HoverBarrier: NSView {
  var blocksHover: Bool { get }
}

extension HoverBarrier {
  var blocksHover: Bool { true }
}

/// Direct window dispatch bypasses the application event monitor. Normal
/// moves arrive through both paths and share the router's point filter.
class HaruPointerWindow: NSWindow {
  override func sendEvent(_ event: NSEvent) {
    if event.type == .mouseMoved { WindowPointerRouter.windowMovedPointer(event, in: self) }
    super.sendEvent(event)
  }
}

@MainActor final class WindowPointerRouter: NSObject {
  private static var routers: [ObjectIdentifier: WindowPointerRouter] = [:]
  private static var monitor: Any?
  private weak var window: NSWindow?
  private weak var host: NSView?
  private var tracking: NSTrackingArea?
  private let targets = NSHashTable<NSView>.weakObjects()
  private let barriers = NSHashTable<NSView>.weakObjects()
  private weak var row: (any HoverTarget)?
  private weak var scope: HoverScope?
  private weak var tip: (any HoverTarget)?
  private var lastPoint: CGPoint?
  private let acceptedMoves: Bool
  private var trackingScroller = false
  private var tooltipPoint: CGPoint?

  fileprivate static func windowMovedPointer(_ event: NSEvent, in window: NSWindow) {
    routers[ObjectIdentifier(window)]?.route(event)
  }

  static func attach(_ target: any HoverTarget, to window: NSWindow) {
    let key = ObjectIdentifier(window)
    let router = routers[key] ?? WindowPointerRouter(window)
    routers[key] = router
    router.targets.add(target)
    // A tooltip installed by onHover missed the event that mounted it.
    // Replay that move after layout, unless a click, drag or scroll cancelled it.
    if let region = target as? HoverRegion, region.tooltip, region.replayEntry {
      DispatchQueue.main.async { [weak router, weak region] in
        guard let router, let region, let window = router.window,
          region.window === window, let point = router.tooltipPoint,
          region.visibleRect.contains(region.convert(point, from: nil)) else { return }
        guard !region.isHiddenOrHasHiddenAncestor,
          !router.isOccluded(region, at: point),
          router.preferred(region, than: router.tip) else { return }
        router.tip?.exitTooltip()
        router.tip = region
        region.movePointer(to: point)
      }
    }
    if let region = target as? HoverRegion, let id = region.itemID,
      let scope = router.scope, region.scope === scope, scope.state.hoveredID == id {
      // NSView attachment can happen inside a SwiftUI update. Recheck ownership
      // after that transaction, including rapid reuse and intervening input.
      DispatchQueue.main.async { [weak region, weak router, weak scope] in
        guard let region, let router, let scope, region.window === router.window,
          router.scope === scope, scope.state.hoveredID == id, region.itemID == id,
          router.row == nil else { return }
        router.row = region
        region.restore()
      }
    }
    if monitor == nil {
      monitor = NSEvent.addLocalMonitorForEvents(matching: [
        .mouseMoved, .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown,
        .leftMouseDragged, .rightMouseDragged, .otherMouseDragged
      ]) { event in
        if let window = event.window {
          routers[ObjectIdentifier(window)]?.route(event)
        }
        return event
      }
    }
  }

  static func detach(_ target: any HoverTarget, from window: NSWindow) {
    guard let router = routers[ObjectIdentifier(window)] else { return }
    router.targets.remove(target)
    if router.row === target { router.row = nil }
    if router.tip === target { router.tip = nil }
    target.clearHover()
    if router.targets.count == 0 && router.barriers.count == 0 { router.close() }
  }

  static func attachBarrier(_ barrier: any HoverBarrier, to window: NSWindow) {
    let key = ObjectIdentifier(window)
    let router = routers[key] ?? WindowPointerRouter(window)
    routers[key] = router
    router.barriers.add(barrier)
  }

  static func detachBarrier(_ barrier: any HoverBarrier, from window: NSWindow) {
    guard let router = routers[ObjectIdentifier(window)] else { return }
    router.barriers.remove(barrier)
    if router.targets.count == 0 && router.barriers.count == 0 { router.close() }
  }

  static func refresh(in window: NSWindow) {
    guard let router = routers[ObjectIdentifier(window)], let point = router.lastPoint else { return }
    router.resolve(point)
  }

  private init(_ window: NSWindow) {
    self.window = window
    acceptedMoves = window.acceptsMouseMovedEvents
    super.init()
    window.acceptsMouseMovedEvents = true
    host = window.contentView
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    tracking = area
    host?.addTrackingArea(area)
    let center = NotificationCenter.default
    center.addObserver(self, selector: #selector(clear), name: NSWindow.didResignKeyNotification, object: window)
    center.addObserver(self, selector: #selector(close), name: NSWindow.willCloseNotification, object: window)
    center.addObserver(self, selector: #selector(clear), name: NSMenu.didBeginTrackingNotification, object: nil)
    center.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: nil)
  }

  @objc private func boundsChanged(_ note: Notification) {
    guard let clip = note.object as? NSClipView else { return }
    // Scrolling can move the hovered row before its new markers attach.
    if tooltipPoint != nil, row?.isDescendant(of: clip) == true { tooltipPoint = nil }
    guard let tip, tip.isDescendant(of: clip) else { return }
    cancelTooltip()
  }

  @objc private func close() {
    clear()
    NotificationCenter.default.removeObserver(self)
    if let tracking { host?.removeTrackingArea(tracking) }
    if let window {
      window.acceptsMouseMovedEvents = acceptedMoves
      Self.routers.removeValue(forKey: ObjectIdentifier(window))
    }
    if Self.routers.isEmpty, let monitor = Self.monitor {
      NSEvent.removeMonitor(monitor)
      Self.monitor = nil
    }
  }

  static func dragBegan() {
    if let window = NSApp?.keyWindow { routers[ObjectIdentifier(window)]?.clear() }
  }

  /// Re-evaluates pointer hover after a drag ends so the row currently under
  /// the cursor immediately regains its hover state and selection checkbox.
  static func dragEnded() {
    DispatchQueue.main.async {
      guard NSEvent.pressedMouseButtons == 0,
        let window = NSApp?.keyWindow,
        let router = routers[ObjectIdentifier(window)] else { return }
      let point = window.mouseLocationOutsideOfEventStream
      if let content = window.contentView, content.bounds.contains(content.convert(point, from: nil)) {
        router.resolve(point)
      }
    }
  }

  // A window can open under a stationary pointer.
  @objc(mouseEntered:) func mouseEntered(with event: NSEvent) { resolve(event.locationInWindow) }
  @objc(mouseExited:) func mouseExited(with event: NSEvent) { clear() }

  private func cancelTooltip() {
    tooltipPoint = nil
    tip?.clearHover()
    tip = nil
  }

  @objc private func clear() {
    row?.clearHover()
    row = nil
    scope?.state.move(to: nil)
    scope = nil
    cancelTooltip()
    lastPoint = nil
  }

  private func route(_ event: NSEvent) {
    switch event.type {
    case .mouseMoved:
      trackingScroller = false
      guard let window, window.isKeyWindow || window.parent?.isKeyWindow == true,
        lastPoint != event.locationInWindow else { return }
      resolve(event.locationInWindow)
    case .leftMouseDown:
      // Scrollbar tracking is content motion, not a drag session.
      if let host {
        let point = host.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        trackingScroller = host.hitTest(point) is NSScroller
      }
      cancelTooltip()
    case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      if !trackingScroller { clear() }
    default:
      cancelTooltip()
    }
  }

  #if HARU_HOVER_PROFILE
  static var measurements: [(lookup: Double, mounted: Int)] = []
  #endif

  private func resolve(_ point: CGPoint) {
    lastPoint = point
    tooltipPoint = point
    #if HARU_HOVER_PROFILE
    let start = CACurrentMediaTime()
    #endif
    // NSHostingView.hitTest walks the entire SwiftUI hierarchy and can
    // force layout. Use the mounted regions and their native clipping instead.
    var activeBarriers: [NSView] = []
    for case let barrier as any HoverBarrier in barriers.allObjects {
      guard barrier.blocksHover, !barrier.isHiddenOrHasHiddenAncestor else { continue }
      let local = barrier.convert(point, from: nil)
      if barrier.bounds.contains(local), barrier.visibleRect.contains(local) {
        activeBarriers.append(barrier)
      }
    }
    var nextRow: (any HoverTarget)?
    var nextTip: (any HoverTarget)?
    for case let target as any HoverTarget in targets.allObjects {
      let local = target.convert(point, from: nil)
      guard target.bounds.contains(local), target.visibleRect.contains(local), !target.isHiddenOrHasHiddenAncestor else { continue }
      if !activeBarriers.isEmpty, activeBarriers.contains(where: { isInFront($0, of: target) }) { continue }
      // Prefer an embedded control to its containing row.
      if target.tooltip {
        if preferred(target, than: nextTip) { nextTip = target }
      } else if preferred(target, than: nextRow) { nextRow = target }
    }
    #if HARU_HOVER_PROFILE
    Self.measurements.append(((CACurrentMediaTime() - start) * 1000, targets.count))
    #endif
    if row !== nextRow || nextRow == nil {
      row?.clearHover()
      scope?.state.move(to: nil)
      scope = nil
      if let region = nextRow as? HoverRegion, let id = region.itemID {
        scope = region.scope
        scope?.state.move(to: id)
      }
    }
    if tip !== nextTip { tip?.exitTooltip() }
    row = nextRow
    tip = nextTip
    row?.movePointer(to: point)
    tip?.movePointer(to: point)
  }

  private func isOccluded(_ target: NSView, at point: CGPoint) -> Bool {
    for case let barrier as any HoverBarrier in barriers.allObjects {
      guard barrier.blocksHover, !barrier.isHiddenOrHasHiddenAncestor else { continue }
      let local = barrier.convert(point, from: nil)
      if barrier.bounds.contains(local), barrier.visibleRect.contains(local), isInFront(barrier, of: target) {
        return true
      }
    }
    return false
  }

  private func isInFront(_ front: NSView, of back: NSView) -> Bool {
    if back.isDescendant(of: front) { return false }
    if front.isDescendant(of: back) { return true }
    var backChain: [NSView] = []
    var cursor: NSView? = back
    while let view = cursor {
      backChain.append(view)
      cursor = view.superview
    }
    var frontBranch = front
    var parent = front.superview
    while let ancestor = parent {
      if let backIndex = backChain.firstIndex(where: { $0 === ancestor }), backIndex > 0 {
        let backBranch = backChain[backIndex - 1]
        let frontZ = frontBranch.layer?.zPosition ?? 0
        let backZ = backBranch.layer?.zPosition ?? 0
        if frontZ != backZ { return frontZ > backZ }
        guard let f = ancestor.subviews.firstIndex(of: frontBranch),
          let b = ancestor.subviews.firstIndex(of: backBranch) else { return false }
        return f > b
      }
      frontBranch = ancestor
      parent = ancestor.superview
    }
    return false
  }

  private func preferred(_ view: NSView, than other: NSView?) -> Bool {
    guard let other else { return true }
    if let inner = view.enclosingScrollView, let outer = other.enclosingScrollView, inner !== outer {
      if inner.isDescendant(of: outer) { return true }
      if outer.isDescendant(of: inner) { return false }
    }
    return view.bounds.width * view.bounds.height < other.bounds.width * other.bounds.height
  }
}

final class HoverRegion: NSView, HoverTarget {
  weak var scope: HoverScope?
  var itemID: AnyHashable?
  var tooltip = false
  var replayEntry = false
  var navigation = false
  var changed: (Bool) -> Void = { _ in }
  var cancel: (() -> Void)?
  private var active = false

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewWillMove(toWindow next: NSWindow?) {
    if let window, window !== next { WindowPointerRouter.detach(self, from: window) }
    super.viewWillMove(toWindow: next)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window { WindowPointerRouter.attach(self, to: window) }
  }

  func movePointer(to point: CGPoint) {
    // A key press may have moved the selection within this very same row.
    guard !active || navigation || tooltip else { return }
    restore()
  }

  func restore() {
    active = true
    changed(true)
  }

  func exitTooltip() {
    active = false
    changed(false)
  }

  func clearHover() {
    guard active else { return }
    active = false
    if let cancel { cancel() } else { changed(false) }
  }
}

extension EnvironmentValues {
  @Entry var replayTooltipEntry = false
}

private struct HoverMarker: NSViewRepresentable {
  @Environment(\.haruHoverScope) private var scope
  let id: AnyHashable?
  let navigation: Bool
  let changed: (Bool) -> Void
  let cancel: (() -> Void)?

  func makeNSView(context: Context) -> HoverRegion {
    let region = HoverRegion()
    region.replayEntry = context.environment.replayTooltipEntry
    updateNSView(region, context: context)
    return region
  }

  func updateNSView(_ view: HoverRegion, context: Context) {
    if view.itemID != id || view.scope !== scope {
      view.clearHover()
    }
    view.scope = scope
    view.itemID = id
    view.navigation = navigation
    view.tooltip = cancel != nil
    view.changed = changed
    view.cancel = cancel
  }
}
#endif

extension View {
  @ViewBuilder func haruHover(id: AnyHashable? = nil, navigation: Bool = false, tracking: Bool = true, cancel: (() -> Void)? = nil,
    _ changed: @escaping (Bool) -> Void) -> some View {
    #if os(macOS)
      background {
        if tracking {
          HoverMarker(id: id, navigation: navigation, changed: changed, cancel: cancel)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
    #else
      onHover(perform: changed)
    #endif
  }

  func haruRowHighlight(id: AnyHashable) -> some View {
    HaruHoverRow(id: id) { hovered in
      background(Color.primary.opacity(hovered ? 0.045 : 0), in: .rect(cornerRadius: 8))
    }
  }
}

/// Keep observation inside the row even when its parent builds a whole list.
struct HaruHoverRow<Content: View>: View {
  let id: AnyHashable
  @ViewBuilder let content: (Bool) -> Content
  @SwiftUI.State private var hovered = false

  var body: some View {
    content(hovered).haruHover(id: id) { hovered = $0 }
  }
}
