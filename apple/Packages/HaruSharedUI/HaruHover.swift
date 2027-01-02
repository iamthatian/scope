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

/// The viewport clears transient ownership when the mounted occurrence leaves.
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
/// in responder hit testing. Scroll settlement reconciles once.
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

/// Managed windows observe native dispatch directly. Other windows use the
/// compatibility monitor below, never both paths for the same event.
class HaruPointerWindow: NSWindow {
  override func sendEvent(_ event: NSEvent) {
    if interaction.dismissOutsideMenu(event) || interaction.consumeEscape(event) { return }
    WindowPointerRouter.observe(event, in: self)
    if handleWorkspaceEvent(event) { return }
    super.sendEvent(event)
  }

  func handleWorkspaceEvent(_ event: NSEvent) -> Bool { false }

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    if interaction.blocked, let view = responder as? NSView,
      !interaction.permits(.keyboardFocus, view) { return false }
    return super.makeFirstResponder(responder)
  }
}

@MainActor final class WindowPointerRouter: NSObject {
  private static var routers: [ObjectIdentifier: WindowPointerRouter] = [:]
  #if HARU_BENCH
  static var registrationCounts: [Int] { [routers.count, monitor == nil ? 0 : 1] }
  #endif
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
  private var modifiers: NSEvent.ModifierFlags = []
  private var refreshPending = false
  private var settlement: Timer?
  private var scrollPoint: CGPoint?
  private weak var scrollingClip: NSClipView?
  private static weak var dragWindow: NSWindow?
  private let policy: InteractionContext
  private let acceptedMoves: Bool
  private var trackingScroller = false
  private var tooltipPoint: CGPoint?

  fileprivate static func observe(_ event: NSEvent, in window: NSWindow) {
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
          region.window === window, router.policy.permits(.tooltip, region), let point = router.tooltipPoint,
          region.visibleRect.contains(region.convert(point, from: nil)) else { return }
        guard !region.isHiddenOrHasHiddenAncestor,
          !router.isOccluded(region, at: point),
          router.preferred(region, than: router.tip) else { return }
        router.tip?.exitTooltip()
        router.tip = region
        region.movePointer(to: point)
      }
    }
    if !target.tooltip { geometryChanged(in: window) }
    if monitor == nil && !(window is HaruPointerWindow) {
      monitor = NSEvent.addLocalMonitorForEvents(matching: [
        .mouseMoved, .flagsChanged, .keyDown, .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown,
        .leftMouseDragged, .rightMouseDragged, .otherMouseDragged
      ]) { event in
        if let window = event.window, !(window is HaruPointerWindow), let router = routers[ObjectIdentifier(window)] {
          if event.type == .keyDown, window.interaction.consumeEscape(event) { return nil }
          router.route(event)
        }
        return event
      }
    }
  }

  static func detach(_ target: any HoverTarget, from window: NSWindow) {
    guard let router = routers[ObjectIdentifier(window)] else { return }
    router.targets.remove(target)
    if router.row === target {
      router.row = nil
      router.scope?.state.move(to: nil)
      router.scope = nil
      geometryChanged(in: window)
    }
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

  // Coalesce reuse and layout callbacks for the same AppKit transaction.
  static func geometryChanged(in window: NSWindow) {
    guard let router = routers[ObjectIdentifier(window)], !router.refreshPending,
      router.lastPoint != nil, !router.policy.scrolling else { return }
    router.refreshPending = true
    DispatchQueue.main.async { [weak router] in
      guard let router else { return }
      router.refreshPending = false
      if let point = router.lastPoint { router.resolve(point) }
    }
  }

  static func refresh(in window: NSWindow) {
    guard let router = routers[ObjectIdentifier(window)], let point = router.lastPoint else { return }
    router.resolve(point)
  }

  private init(_ window: NSWindow) {
    self.window = window
    policy = window.interaction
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
    center.addObserver(self, selector: #selector(resized), name: NSWindow.didResizeNotification, object: window)
    center.addObserver(self, selector: #selector(scrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: nil)
    center.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: nil)
  }

  @objc private func resized() {
    if let window { Self.geometryChanged(in: window) }
  }

  static func suspend(in window: NSWindow) {
    routers[ObjectIdentifier(window)]?.clear()
  }

  static func reconcile(in window: NSWindow) {
    guard window.isKeyWindow, let router = routers[ObjectIdentifier(window)] else { return }
    router.resolve(window.mouseLocationOutsideOfEventStream)
  }

  @objc private func boundsChanged(_ note: Notification) {
    guard let clip = note.object as? NSClipView, clip.window === window,
      scrollingClip === clip || row?.isDescendant(of: clip) == true || tip?.isDescendant(of: clip) == true else { return }
    scrollingClip = clip
    suspendScroll()
  }

  @objc private func scrollEnded(_ note: Notification) {
    guard let scroll = note.object as? NSScrollView, scroll.window === window, policy.scrolling,
      scrollingClip == nil || scrollingClip === scroll.contentView else { return }
    settled()
  }

  // Programmatic offsets and phase-less wheels don't send live-scroll end.
  private func suspendScroll() {
    if let lastPoint { scrollPoint = lastPoint }
    policy.scroll(true)
    if let settlement {
      settlement.fireDate = Date(timeIntervalSinceNow: 0.12)
    } else {
      let timer = Timer(timeInterval: 0.12, target: self, selector: #selector(settled), userInfo: nil, repeats: false)
      settlement = timer
      RunLoop.main.add(timer, forMode: .common)
    }
  }

  @objc private func settled() {
    settlement?.invalidate()
    settlement = nil
    scrollingClip = nil
    scrollPoint = nil
    policy.scroll(false)
    if let window, NSEvent.pressedMouseButtons == 0 { Self.reconcile(in: window) }
  }

  @objc private func close() {
    settlement?.invalidate()
    policy.scroll(false)
    clear()
    NotificationCenter.default.removeObserver(self)
    if let tracking { host?.removeTrackingArea(tracking) }
    if let window {
      window.acceptsMouseMovedEvents = acceptedMoves
      Self.routers.removeValue(forKey: ObjectIdentifier(window))
    }
    if let monitor = Self.monitor, !Self.routers.values.contains(where: { !($0.window is HaruPointerWindow) }) {
      NSEvent.removeMonitor(monitor)
      Self.monitor = nil
    }
  }

  static func dragBegan() {
    dragWindow = NSApp?.keyWindow
    dragWindow?.interaction.drag(true)
  }

  static func dragEnded() {
    guard let window = dragWindow else { return }
    dragWindow = nil
    window.interaction.drag(false)
    DispatchQueue.main.async { [weak window] in
      if let window, NSEvent.pressedMouseButtons == 0 { reconcile(in: window) }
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
      guard lastPoint != event.locationInWindow || modifiers != event.modifierFlags else { return }
      if policy.scrolling {
        guard event.locationInWindow != scrollPoint else { return }
        settlement?.invalidate()
        settlement = nil
        scrollingClip = nil
        scrollPoint = nil
        policy.scroll(false)
      }
      modifiers = event.modifierFlags
      resolve(event.locationInWindow)
    case .flagsChanged:
      guard modifiers != event.modifierFlags else { return }
      modifiers = event.modifierFlags
      if let lastPoint { resolve(lastPoint) }
    case .scrollWheel:
      suspendScroll()
    case .leftMouseDown:
      policy.help?.pressedPointer()
      // Scrollbar tracking is content motion, not a drag session.
      if let host {
        let point = host.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        trackingScroller = host.hitTest(point) is NSScroller
      }
      cancelTooltip()
    case .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      if !trackingScroller { clear() }
    case .rightMouseDown, .otherMouseDown:
      policy.help?.pressedPointer()
      cancelTooltip()
    default: break
    }
  }

  #if HARU_HOVER_PROFILE
  static var measurements: [(lookup: Double, mounted: Int)] = []
  #endif

  private func resolve(_ point: CGPoint) {
    guard !policy.scrolling, !policy.dragging, !policy.nativeTracking,
      window?.isKeyWindow == true || window?.parent?.isKeyWindow == true else { clear(); return }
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
      if policy.blocked && !policy.permits(target.tooltip ? .tooltip : .hover, target) { continue }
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
    let region = nextRow as? HoverRegion
    if row !== nextRow || nextRow == nil || region?.scope !== scope || (scope != nil && region?.itemID != scope?.state.hoveredID) {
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
      if let window = view.window { WindowPointerRouter.geometryChanged(in: window) }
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
