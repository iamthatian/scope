#if os(macOS)
import SwiftUI

// The menu builder has its own update cycle, independent of the app scene.
struct WorkspaceCommands<Content: Commands>: Commands {
  @ObservedObject var availability: WorkspaceCommandAvailability
  @CommandsBuilder var content: (Bool) -> Content
  var body: some Commands { content(availability.enabled) }
}

/// Scene commands follow the key workspace. Native editing commands stay
/// available to the field editor in the active presentation.
@MainActor final class WorkspaceCommandAvailability: NSObject, ObservableObject {
  @Published private(set) var enabled = true
  override init() {
    super.init()
    for name in [InteractionContext.ownershipChanged, NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      NotificationCenter.default.addObserver(self, selector: #selector(update), name: name, object: nil)
    }
    update()
  }

  @objc private func update() {
    #if TASKS
    // Tasks' menu belongs to its one desktop. A popover can temporarily
    // become key or leave the application without a key window.
    let window = NSApp?.windows.first { $0 is TaskWindow && $0.isVisible }
    #else
    let window = NSApp?.keyWindow ?? NSApp?.mainWindow
    #endif
    let allowed = window?.interaction.blocked != true && window?.parent?.interaction.blocked != true
    if enabled != allowed { enabled = allowed }
  }
}

/// The marker inherits the feature's environment. AppKit mounts the actual
/// presentation above the entire workspace, including sibling native panes.
struct NativeModalHost<Content: View>: NSViewRepresentable {
  @ViewBuilder let content: () -> Content

  final class Surface: NSHostingView<AnyView> {
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
      guard frame.contains(point) else { return nil }
      guard window?.interaction.permits(.activate, self) == true else { return self }
      return super.hitTest(point) ?? self
    }
  }

  final class Anchor: NSView {
    var root: AnyView?
    var animate = false
    private var mounted: (Surface, PresentationToken)?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewWillMove(toWindow next: NSWindow?) {
      if next !== window { detach() }
      super.viewWillMove(toWindow: next)
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      update()
    }
    func update() {
      guard let root, let window, let container = window.contentView else { return }
      if let (surface, _) = mounted {
        surface.rootView = root
        return
      }
      let surface = Surface(rootView: root)
      let token = window.interaction.begin(surface)
      mounted = (surface, token)
      surface.sizingOptions = []
      surface.frame = container.bounds
      surface.autoresizingMask = [.width, .height]
      surface.wantsLayer = true
      container.addSubview(surface, positioned: .above, relativeTo: nil)
      window.interaction.didPresent(token)
      if animate { fade(surface, from: 0, to: 1) }
    }

    private func fade(_ surface: Surface, from: Float, to: Float, completion: (() -> Void)? = nil) {
      let animation = CABasicAnimation(keyPath: "opacity")
      animation.fromValue = from
      animation.toValue = to
      animation.duration = 0.14
      animation.fillMode = .forwards
      animation.isRemovedOnCompletion = false
      CATransaction.begin()
      CATransaction.setCompletionBlock(completion)
      surface.layer?.add(animation, forKey: "presentation")
      CATransaction.commit()
    }

    func detach() {
      guard let (surface, token) = mounted, let window = surface.window else { return }
      mounted = nil
      let policy = window.interaction
      policy.beginDismissal(token)
      let finish = {
        surface.removeFromSuperview()
        policy.didDismiss(token)
      }
      if animate && window.isVisible {
        fade(surface, from: surface.layer?.presentation()?.opacity ?? 1, to: 0, completion: finish)
      } else { finish() }
    }
  }

  func makeNSView(context: Context) -> Anchor { Anchor() }
  func updateNSView(_ view: Anchor, context: Context) {
    view.animate = !context.environment.accessibilityReduceMotion
    view.root = AnyView(content().haruTooltipHost().environment(\.self, context.environment))
    view.update()
  }
  static func dismantleNSView(_ view: Anchor, coordinator: ()) {
    view.detach()
    view.root = nil
  }
}

struct HorizontalResizeCursor: NSViewRepresentable {
  final class Region: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func resetCursorRects() {
      if window?.interaction.permits(.cursor, self) == true {
        addCursorRect(bounds, cursor: .resizeLeftRight)
      }
    }
  }
  func makeNSView(context: Context) -> Region { Region() }
  func updateNSView(_ view: Region, context: Context) {}
}
#endif
