#if os(macOS)
import AppKit
import Combine
import Observation
import SwiftUI

@MainActor protocol TaskFocusAnchor: InteractionIdentity {
  var focusTaskID: UUID? { get }
}

extension TaskFocusAnchor { var interactionID: AnyHashable? { focusTaskID } }

extension TaskList {
  var usesCollectionToolbar: Bool {
    graphFocus == nil && !isHabitScope && scope != .sessionHistory && scope != .trash
      && paneLayout != .overview && paneLayout != .projects
  }
}

/// The workspace owns chrome even when SwiftUI supplies the renderer.
final class TaskWindowContent: NSView {
  let workspace: TaskList
  private let chrome: NSView
  // Keep the semantic color stable across updates. Recreating the dynamic
  // NSColor makes an unchanged style compare unequal and repaints every card.
  private let paper = boardColor(HaruColors.surfaceBase)
  private let cardSurface = boardColor(HaruColors.surfaceCard)
  private var panes: [ObjectIdentifier: Pane] = [:]
  private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
  override var isFlipped: Bool { true }

  @MainActor private final class Pane {
    weak var model: TaskList?
    var bounds = CGRect.zero
    var rect = CGRect.zero
    var owner: UUID?
    var board: BoardRoot?
    var list: TaskListTable?
    var matrix: PriorityMatrix?
    var toolbar: TaskToolbar?
    var mode: TaskLayout?
    var preparation: Task<Void, Never>?
    var revision: UInt64?
    var projection: AnyCancellable?
    deinit { preparation?.cancel() }

    func prepareIfIdle(_ w: TaskList) {
      #if HARU_BENCH
      if ProcessInfo.processInfo.environment["HARU_DENSE_SWITCH"] != nil { return }
      #endif
      guard revision != w.rowsRevision else { return }
      revision = w.rowsRevision
      preparation?.cancel()
      preparation = Task { @MainActor [weak w] in
        do {
          try await Task.sleep(for: .milliseconds(400))
          while let last = w?.lastListScroll, last.duration(to: .now) < .milliseconds(400) {
            try await Task.sleep(until: last.advanced(by: .milliseconds(400)), clock: .continuous)
          }
          await w?.prepareBoard()
        } catch { return }
      }
    }
    var current: NSView? { renderer(mode) }
    func renderer(_ layout: TaskLayout?) -> NSView? {
      switch layout {
      case .board: board
      case .list: list
      case .matrix: matrix
      default: nil
      }
    }
    func discardInactive() {
      if mode != .board { board?.removeFromSuperview(); board = nil }
      if mode != .list { list?.removeFromSuperview(); list = nil }
      if mode != .matrix { matrix?.removeFromSuperview(); matrix = nil }
    }
    var observingRows = false
    var changes: AnyCancellable?
  }

  init(_ model: TaskList, chrome: NSView) {
    workspace = model
    self.chrome = chrome
    super.init(frame: .zero)
    wantsLayer = true
    clipsToBounds = true
    addSubview(chrome)
    chrome.autoresizingMask = [.width, .height]
    model.desktop = self
    pressure.setEventHandler { [weak self] in
      guard let self else { return }
      for pane in self.panes.values {
        pane.discardInactive()
        pane.model?.releaseLayoutCaches()
      }
    }
    pressure.resume()
  }
  required init?(coder: NSCoder) { fatalError("Programmatic Tasks window") }

  func place(_ w: TaskList, in rect: CGRect, owner: UUID) {
    let key = ObjectIdentifier(w)
    let pane = panes[key] ?? Pane()
    if pane.model == nil {
      pane.model = w
      pane.changes = w.objectWillChange.sink { [weak self] _ in self?.needsLayout = true }
      pane.projection = w.dropProjection.objectWillChange.sink { [weak self] _ in self?.needsLayout = true }
      panes[key] = pane
    }
    let previous = pane.rect
    let surface = pane.current
    pane.owner = owner
    pane.bounds = rect
    refresh(w)
    // The native task surface lives underneath the SwiftUI split view.
    // Match its slide without rerunning list layout for intermediate widths.
    if w === workspace, let surface, surface === pane.current,
      abs(previous.minX - rect.minX) > 1, !inLiveResize,
      NSApp.currentEvent?.type != .leftMouseDragged,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      surface.layer?.slideFromPreviousOrigin(previous.minX - rect.minX)
    }
  }

  func remove(_ w: TaskList, owner: UUID) {
    let key = ObjectIdentifier(w)
    guard let pane = panes[key], pane.owner == owner else { return }
    pane.toolbar?.dismissConfiguration(.paneClosed)
    pane.mode = nil
    pane.discardInactive()
    pane.toolbar?.removeFromSuperview()
    panes[key] = nil
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
    needsLayout = true
  }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    needsLayout = true
  }
  override var wantsUpdateLayer: Bool { true }
  override func updateLayer() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = paper.cgColor
    }
  }

  override func layout() {
    super.layout()
    if chrome.frame != bounds { chrome.frame = bounds }
    for pane in Array(panes.values) {
      if let w = pane.model { refresh(w) }
    }
  }

  func refresh(_ w: TaskList) {
    guard let pane = panes[ObjectIdentifier(w)] else { return }
    // Selection and disclosure are deliberately independent of the library's
    // Combine publisher. Observe once per pane, then rearm on the next layout
    // after all mutations in the current input event have finished.
    if !pane.observingRows {
      pane.observingRows = true
      withObservationTracking {
        _ = w.layout
        _ = w.selecting
        _ = w.selection
        _ = w.foldedSections
      } onChange: { [weak self, weak pane] in
        MainActor.assumeIsolated {
          pane?.observingRows = false
          self?.needsLayout = true
        }
      }
    }
    let show = w.ready && w.graphFocus == nil && (w.selected == nil || w.selecting)
      && !pane.bounds.isEmpty && !Privacy.shared.locked
    let header = pane.bounds.divided(atDistance: TaskHeaderMetrics.navigation, from: .minYEdge)
    pane.rect = header.remainder.divided(atDistance: w.canUseViews ? TaskHeaderMetrics.strip : 0, from: .minYEdge).remainder
    refreshChrome(pane, w, header: header.slice, visible: show && w.usesCollectionToolbar)
    let layout: TaskLayout = w.isHistory || w.scope == .trash ? .list : w.layout
    let native = show && !w.isHabitScope && w.scope != .sessionHistory
      && (w.scope != .trash || !w.group.isEmpty) && [.list, .board, .matrix].contains(layout)
    let next = native ? layout : nil
    if next != nil && next != pane.mode {
      DisplayTiming.measure(pane.renderer(next) != nil ? "Activate cached renderer" : "Activate cold renderer") {
        refreshRenderer(pane, w, next: next)
      }
    } else {
      refreshRenderer(pane, w, next: next)
    }
  }

  private func refreshChrome(_ pane: Pane, _ w: TaskList, header: CGRect, visible: Bool) {
    if visible {
      let toolbar = pane.toolbar ?? TaskToolbar(w: w, owner: workspace)
      if pane.toolbar == nil {
        pane.toolbar = toolbar
        addSubview(toolbar, positioned: .below, relativeTo: chrome)
      }
      toolbar.isHidden = false
      if toolbar.frame != header { toolbar.frame = header }
      toolbar.update()
    } else {
      pane.toolbar?.dismissConfiguration(Privacy.shared.locked ? .privacyLocked : .destinationChanged)
      pane.toolbar?.isHidden = true
    }
  }

  private func refreshRenderer(_ pane: Pane, _ w: TaskList, next: TaskLayout?) {
    let open: (Todo) -> Void = { [weak w] row in
      w?.highlighted = nil
      w?.selected = row.id
    }
    if next != pane.mode {
      if let old = pane.current {
        (old as? BoardRoot)?.update(open: open, active: false, style: BoardStyle())
        (old as? TaskListTable)?.deactivate()
        if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: old) {
          window?.makeFirstResponder(nil)
        }
        old.isHidden = true
        old.setFrameOrigin(CGPoint(x: -old.frame.width, y: 0))
        old.setAccessibilityChildren([])
      }
      pane.mode = next
      pane.current?.isHidden = false
      pane.current?.setAccessibilityChildren(nil)
    }
    guard let next else { return }
    pane.prepareIfIdle(w)
    let style = BoardStyle(
      displayScale: window?.backingScaleFactor ?? 2,
      dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua,
      rtl: userInterfaceLayoutDirection == .rightToLeft,
      accessibilityReduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
      inspectorInset: 0, paper: paper, cardSurface: cardSurface)
    var area = pane.rect
    if next != .list {
      area = area.insetBy(dx: 20, dy: 0)
      area.size.height = max(0, area.height - 16)
    }
    if pane.current == nil {
      switch next {
      case .board: pane.board = BoardRoot(w: w, open: open)
      case .list: pane.list = TaskListTable(w: w)
      case .matrix: pane.matrix = PriorityMatrix(w: w, open: open)
      default: return
      }
      guard let view = pane.current else { return }
      addSubview(view, positioned: .below, relativeTo: chrome)
    }
    if pane.current?.frame != area { pane.current?.frame = area }
    switch next {
    case .board: pane.board?.update(open: open, active: true, style: style)
    case .list: pane.list?.update(style)
    case .matrix: pane.matrix?.update(style)
    default: break
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    if let policy = window?.interaction, policy.blocked {
      if let root = policy.modalRoot, root.superview === self { return root.hitTest(local) ?? root }
      return self
    }
    guard !Privacy.shared.locked else { return super.hitTest(point) }
    for pane in panes.values {
      guard let w = pane.model else { continue }
      if let toolbar = pane.toolbar, !toolbar.isHidden, toolbar.frame.contains(local),
        let hit = toolbar.hitTest(local) { return hit }
      guard let surface = pane.current, surface.frame.contains(local) else { continue }
      if w.selecting && local.y >= pane.rect.maxY - 68 { return super.hitTest(point) }
      if let hit = surface.hitTest(local) { return hit }
    }
    return super.hitTest(point)
  }

  // SwiftUI-only surfaces (including task documents) have no native table
  // in the pane dictionary. Track their actual hosting rectangles too.
  weak var leftHost: NSView?
  weak var rightHost: NSView?
  func activatePane(at point: CGPoint) {
    guard let other = workspace.secondPane, window?.interaction.permits(.activate, self) == true else { return }
    for host in [leftHost, rightHost].compactMap({ $0 }) where host.window === window {
      if host.bounds.contains(host.convert(point, from: nil)) {
        let secondary = host === rightHost
        if workspace.secondaryActive != secondary { workspace.secondaryActive = secondary }
        return
      }
    }
    let local = convert(point, from: nil)
    for pane in panes.values {
      guard let toolbar = pane.toolbar, !toolbar.isHidden else { continue }
      var header = toolbar.frame
      if pane.model?.canUseViews == true { header.size.height += TaskHeaderMetrics.strip }
      guard header.contains(local) else { continue }
      workspace.secondaryActive = pane.model === other
      return
    }
    for pane in panes.values where pane.current?.frame.contains(local) == true {
      let secondary = pane.model === other
      if workspace.secondaryActive != secondary { workspace.secondaryActive = secondary }
      return
    }
  }

  // Resolve once when opening the command. Offscreen and SwiftUI-only tasks use the pane fallback.
  func focusAnchor(for id: UUID, in w: TaskList) -> CGPoint? {
    guard let pane = panes[ObjectIdentifier(w)], let surface = pane.current else { return nil }
    func find(in view: NSView) -> CGPoint? {
      guard !view.isHidden, !view.visibleRect.isEmpty else { return nil }
      if let anchor = view as? TaskFocusAnchor, anchor.focusTaskID == id {
        let rect = convert(view.visibleRect, from: view)
        return CGPoint(x: rect.maxX - pane.rect.minX - 18, y: rect.midY - pane.rect.minY)
      }
      for child in view.subviews {
        if let point = find(in: child) { return point }
      }
      return nil
    }
    return find(in: surface)
  }

  let commands = NSHashTable<TaskCommandAnchor.HostView>.weakObjects()

  func handleKey(_ event: NSEvent) -> Bool {
    guard let window, window.interaction.allowsCommand(event), !Privacy.shared.locked else { return false }
    let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
    if !event.isARepeat {
      for anchor in commands.allObjects where anchor.window === window && !anchor.isHiddenOrHasHiddenAncestor {
        if anchor.handle?(event, modifiers) == true { return true }
      }
    }
    let w = workspace.activePane
    guard let pane = panes[ObjectIdentifier(w)], pane.toolbar?.isHidden == false || pane.mode != nil, w.ownsKeyboard,
      w.panel == nil, w.editingRowID == nil, !w.searchActive else { return false }
    if [36, 48, 49].contains(event.keyCode),
      window.firstResponder is AppKitTaskCell || window.firstResponder is NSButton { return false }
    if pane.toolbar?.isHidden == false, pane.toolbar?.handleKey(event) == true { return true }
    return pane.mode == .list && w.handleKey(event)
  }


}

struct TaskPaneBounds: NSViewRepresentable {
  let model: TaskList
  final class Marker: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  func makeNSView(context: Context) -> Marker { Marker() }
  func updateNSView(_ view: Marker, context: Context) {
    if model.sourceLibrary == nil { model.taskWindow?.leftHost = view }
    else { model.taskWindow?.rightHost = view }
  }
}

class TaskWindow: HaruPointerWindow {
  override func handleWorkspaceEvent(_ event: NSEvent) -> Bool {
    guard !interaction.blocked, !interaction.nativeTracking else { return false }
    if event.type == .leftMouseDown || event.type == .rightMouseDown {
      (contentView as? TaskWindowContent)?.activatePane(at: event.locationInWindow)
    }
    return event.type == .keyDown && (contentView as? TaskWindowContent)?.handleKey(event) == true
  }
}

final class TaskWindowController: NSWindowController {
  init(content: TaskWindowContent, width: CGFloat) {
    let window = TaskWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 730),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    super.init(window: window)
    window.title = "Haru Tasks"
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    window.titlebarSeparatorStyle = .none
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: 710, height: 530)
    window.contentView = content
    window.center()
    window.setFrameAutosaveName("Haru Tasks")
  }
  required init?(coder: NSCoder) { fatalError("Programmatic Tasks window") }
}
#endif
