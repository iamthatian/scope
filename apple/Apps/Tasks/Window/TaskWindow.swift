#if os(macOS)
import AppKit
import Combine
import Observation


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

/// The workspace owns chrome and coordinates native renderers.
/// Window-level composition only. The window hosts the workspace and
/// window-scoped presentation; pages, navigation bars and renderers belong to
/// each pane.
final class TaskWindowContent: NSView {
  let workspace: TaskList
  private let chrome: NSView
  private var composerHosts: [ObjectIdentifier: TaskComposerHost] = [:]
  private let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
  private var privacy: AnyCancellable?
  private(set) var navigationRevision: UInt64 = 0
  /// Registered by the mounted workspace shell. Window-level notifications
  /// forward through this reference instead of owning any page or renderer.
  weak var workspaceView: TaskWorkspace? {
    didSet {
      if let workspaceView { workspaceView.applyChromeGeometry(chromeGeometry) }
    }
  }
  private(set) var chromeGeometry = WindowChromeGeometry.fallback
  private var chromeSubscriptions = Set<AnyCancellable>()
  private let paper = HaruColors.surfaceBase
  override var isFlipped: Bool { true }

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
      self.workspaceView?.releaseCaches()
    }
    pressure.resume()
    privacy = Privacy.shared.$locked.receive(on: DispatchQueue.main).removeDuplicates().sink {
      [weak self] _ in
      self?.workspaceView?.applyAppearance()
    }
  }
  required init?(coder: NSCoder) { fatalError("Programmatic Tasks window") }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    chromeSubscriptions.removeAll()
    if let window {
      syncComposerHosts(in: window)
      for name in [
        NSWindow.didResizeNotification,
        NSWindow.didChangeScreenNotification,
        NSWindow.didEnterFullScreenNotification,
        NSWindow.didExitFullScreenNotification,
      ] {
        NotificationCenter.default.publisher(for: name, object: window)
          .sink { [weak self] _ in self?.refreshChromeGeometry() }
          .store(in: &chromeSubscriptions)
      }
    } else {
      for host in composerHosts.values { host.dismantle() }
      composerHosts.removeAll()
    }
    refreshChromeGeometry()
  }

  private func syncComposerHosts(in window: NSWindow) {
    var live = Set<ObjectIdentifier>()
    var models = [workspace]
    if let second = workspace.secondPane { models.append(second) }
    for model in models {
      let key = ObjectIdentifier(model)
      live.insert(key)
      let host = composerHosts[key] ?? {
        let created = TaskComposerHost(w: model)
        composerHosts[key] = created
        return created
      }()
      host.install(in: window)
    }
    for (key, host) in composerHosts where !live.contains(key) {
      host.dismantle()
      composerHosts.removeValue(forKey: key)
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
    workspaceView?.applyAppearance()
  }
  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    refreshChromeGeometry()
    workspaceView?.applyAppearance()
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
    if let window { syncComposerHosts(in: window) }
    refreshChromeGeometry()
  }

  /// Measures the native traffic-light axis once per window state and
  /// propagates it to panes and window-overlay controls. Every consumer places
  /// its own controls against this shared geometry instead of hardcoded Y.
  private func refreshChromeGeometry() {
    let next = window.map { WindowChromeGeometry.measure(window: $0, root: self) } ?? .fallback
    guard next != chromeGeometry else { return }
    chromeGeometry = next
    workspaceView?.applyChromeGeometry(next)
    chrome.needsLayout = true
    if let window {
      NotificationCenter.default.post(name: .windowChromeGeometryDidChange, object: window)
    }
  }

  /// Marks the window-side revision for a coordinator commit. Stale
  /// asynchronous pane invalidations are rejected against this value.
  func beginCommit(_ revision: UInt64) {
    if revision > navigationRevision { navigationRevision = revision }
  }

  /// Post-layout phase of a coordinated commit: swaps native renderers at the
  /// settled pane size and refreshes page content for the applied delta.
  /// Revisions older than the window's current commit are rejected.
  func syncNow(_ w: TaskList, _ invalidation: WorkspaceInvalidation = [], revision: UInt64) {
    guard revision >= navigationRevision else {
      #if HARU_BENCH
        WorkspaceTransitionMetrics.staleCommitsRejected += 1
      #endif
      return
    }
    navigationRevision = max(navigationRevision, revision)
    guard !invalidation.isEmpty else { return }
    workspaceView?.applyCommit(invalidation, for: w)
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    if let policy = window?.interaction, policy.blocked {
      if let root = policy.modalRoot, root.superview === self { return root.hitTest(local) ?? root }
      return self
    }
    return super.hitTest(point)
  }

  func activatePane(at point: CGPoint) {
    guard let workspaceView, let other = workspace.secondPane,
      window?.interaction.permits(.activate, self) == true
    else { return }
    let local = convert(point, from: nil)
    for pane in workspaceView.paneViews where pane.window === window {
      let rect = convert(pane.bounds, from: pane)
      if rect.contains(local) {
        let secondary = pane.w === other
        if workspace.secondaryActive != secondary { workspace.secondaryActive = secondary }
        return
      }
    }
  }

  /// Anchor for focus popovers in pane coordinates. The active page owns the
  /// row geometry; pages never compute offsets against the window.
  func focusAnchor(for id: UUID, in w: TaskList) -> CGPoint? {
    workspaceView?.pane(for: w)?.focusAnchor(for: id)
  }

  func handleKey(_ event: NSEvent) -> Bool {
    guard let window, window.interaction.allowsCommand(event), !Privacy.shared.locked else { return false }
    let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
    let w = workspace.activePane
    if !event.isARepeat && modifiers == [.command, .control] {
      switch event.charactersIgnoringModifiers?.lowercased() {
      case "c": w.openCalendar(); return true
      case "f": w.requestFocus(); return true
      case "i": w.accessoryVisible.toggle(); return true
      default: break
      }
    }
    return workspaceView?.pane(for: w)?.handleKey(event) ?? false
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
