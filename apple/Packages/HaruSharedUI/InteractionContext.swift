#if os(macOS)
import AppKit

enum InteractionCapability {
  case hover, tooltip, cursor, activate, beginDrag, receiveDrop, keyboardCommand, keyboardFocus
}

struct InteractionRegion {
  let rect: CGRect
  let radius: CGFloat

  func contains(_ point: CGPoint) -> Bool {
    guard rect.contains(point) else { return false }
    let r = min(radius, rect.width / 2, rect.height / 2)
    let x = max(0, abs(point.x - rect.midX) - (rect.width / 2 - r))
    let y = max(0, abs(point.y - rect.midY) - (rect.height / 2 - r))
    return x * x + y * y <= r * r
  }
}

@MainActor protocol InteractionIdentity: NSView {
  var interactionID: AnyHashable? { get }
}

@MainActor final class InteractionFocus {
  weak var view: NSView?
  weak var owner: (any InteractionIdentity)?
  let id: AnyHashable?
  init(_ responder: NSResponder?) {
    // A shared field editor can already be editing another control on return.
    if let editor = responder as? NSTextView, editor.isFieldEditor {
      view = editor.delegate as? NSView
    } else { view = responder as? NSView }
    var node = view
    while let current = node {
      if let anchor = current as? any InteractionIdentity { owner = anchor; break }
      node = current.superview
    }
    id = owner?.interactionID
  }
  func restore(in window: NSWindow) -> Bool {
    guard let view, view.window === window, !view.isHiddenOrHasHiddenAncestor,
      !view.visibleRect.isEmpty, view.acceptsFirstResponder,
      owner?.interactionID == id, window.interaction.permits(.keyboardFocus, view),
      (view as? NSControl)?.isEnabled != false else { return false }
    return window.makeFirstResponder(view)
  }
}

@MainActor final class PresentationToken {
  fileprivate weak var root: NSView?
  fileprivate var focus: InteractionFocus
  fileprivate var dismissing = false
  fileprivate init(_ root: NSView, window: NSWindow) {
    self.root = root
    focus = InteractionFocus(window.firstResponder)
  }
}

@MainActor protocol WindowHelp: AnyObject {
  func suspendHelp()
  func cancelHelp() -> Bool
  func pressedPointer()
}

@MainActor protocol InteractionMenu: NSPanel {
  var anchor: NSView? { get }
}

@MainActor final class InteractionContext: NSObject {
  static let interrupted = Notification.Name("HaruInteractionInterrupted")
  static let ownershipChanged = Notification.Name("HaruInteractionOwnershipChanged")
  private weak var window: NSWindow?
  private var presentations: [PresentationToken] = []
  private struct Tracking {
    weak var object: NSObject?
  }
  private var tracking: [Tracking] = []
  private weak var dismissalEvent: NSEvent?
  private var cancelPress: (() -> Void)?
  private weak var pressed: NSView?
  var help: (any WindowHelp)?
  private(set) var revision: UInt64 = 0
  private(set) var scrolling = false
  private(set) var dragging = false
  var modalRoot: NSView? { presentations.last?.root }
  var blocked: Bool { !presentations.isEmpty }
  var nativeTracking: Bool { tracking.contains { $0.object != nil } || window?.attachedSheet != nil }

  init(_ window: NSWindow) {
    self.window = window
    super.init()
    let center = NotificationCenter.default
    for name in [NSMenu.didBeginTrackingNotification, NSPopover.willShowNotification] {
      center.addObserver(self, selector: #selector(began), name: name, object: nil)
    }
    for name in [NSMenu.didEndTrackingNotification, NSPopover.didCloseNotification] {
      center.addObserver(self, selector: #selector(ended), name: name, object: nil)
    }
    for name in [NSWindow.willBeginSheetNotification, NSWindow.didResignKeyNotification] {
      center.addObserver(self, selector: #selector(interrupt), name: name, object: window)
    }
    center.addObserver(self, selector: #selector(interrupt), name: NSApplication.didResignActiveNotification, object: nil)
    center.addObserver(self, selector: #selector(close), name: NSWindow.willCloseNotification, object: window)
  }

  @objc private func began(_ note: Notification) {
    guard let window, window.isKeyWindow || window === NSApp.keyWindow?.parent,
      let object = note.object as? NSObject else { return }
    beginTracking(object)
  }

  func beginTracking(_ object: NSObject) {
    tracking.removeAll { $0.object == nil }
    guard !tracking.contains(where: { $0.object === object }) else { return }
    tracking.append(Tracking(object: object))
    interrupt()
  }

  @objc private func ended(_ note: Notification) {
    if let object = note.object as? NSObject { endTracking(object) }
  }

  func endTracking(_ object: NSObject) {
    guard let index = tracking.firstIndex(where: { $0.object === object }) else { return }
    tracking.remove(at: index)
    dismissalEvent = NSApp.currentEvent
    revision &+= 1
  }

  @objc private func close() {
    interrupt()
    tracking.removeAll()
    presentations.removeAll()
    publishOwnership()
    scrolling = false
    dragging = false
  }

  @objc func interrupt() {
    revision &+= 1
    releasePress()
    help?.suspendHelp()
    if let window {
      NotificationCenter.default.post(name: Self.interrupted, object: window)
      WindowPointerRouter.suspend(in: window)
      if window.isKeyWindow, !dragging, window.frame.contains(NSEvent.mouseLocation),
        NSCursor.current == .resizeLeftRight || NSCursor.current == .resizeUpDown {
        NSCursor.arrow.set()
      }
    }
  }

  func capture(_ view: NSView, cancel: @escaping () -> Void) {
    releasePress()
    pressed = view
    cancelPress = cancel
  }

  func releasePress(_ view: NSView? = nil) {
    guard view == nil || view === pressed else { return }
    let cancel = cancelPress
    pressed = nil
    cancelPress = nil
    cancel?()
  }

  func scroll(_ active: Bool) {
    guard active != scrolling else { return }
    scrolling = active
    if active { interrupt() }
  }

  func drag(_ active: Bool) {
    dragging = active
    interrupt()
  }

  // Sibling workspace panes share eligibility. A blocking root restricts the
  // eligible subtree to itself and its descendants until explicitly removed.
  func permits(_ capability: InteractionCapability, _ view: NSView? = nil) -> Bool {
    guard let window, !nativeTracking else { return false }
    if let token = presentations.last {
      guard !token.dismissing, let root = token.root, let view,
        view === root || view.isDescendant(of: root) else { return false }
    }
    if dragging { return capability == .receiveDrop }
    switch capability {
    case .hover, .tooltip, .beginDrag:
      return !scrolling && (window.isKeyWindow || window.parent?.isKeyWindow == true)
    case .keyboardCommand: return window.isKeyWindow
    default: return true
    }
  }

  func begin(_ root: NSView) -> PresentationToken {
    let token = PresentationToken(root, window: window!)
    presentations.append(token)
    publishOwnership()
    interrupt()
    window?.makeFirstResponder(nil)
    return token
  }

  func didPresent(_ token: PresentationToken) {
    guard token === presentations.last, let root = token.root, let window else { return }
    window.contentView?.setAccessibilityChildren([root])
    if root.window === window { window.makeFirstResponder(root) }
  }

  func beginDismissal(_ token: PresentationToken) {
    guard !token.dismissing, presentations.contains(where: { $0 === token }) else { return }
    token.dismissing = true
    if token === presentations.last { interrupt() }
  }

  func didDismiss(_ token: PresentationToken) {
    guard let index = presentations.firstIndex(where: { $0 === token }), let window else { return }
    assert(token.root?.window !== window, "Release ownership only after unmounting")
    presentations.remove(at: index)
    if index < presentations.count {
      presentations[index].focus = token.focus
      return
    }
    dismissalEvent = NSApp.currentEvent
    interrupt()
    publishOwnership()
    window.contentView?.setAccessibilityChildren(modalRoot.map { [$0] })
    if window.isKeyWindow, !token.focus.restore(in: window) { window.makeFirstResponder(modalRoot) }
    WindowPointerRouter.reconcile(in: window)
  }

  private func publishOwnership() {
    // Cursor rectangles installed before a modal mounted must not outlive
    // the owning subtree. Rebuild again when that subtree becomes eligible.
    window?.resetCursorRects()
    NotificationCenter.default.post(name: Self.ownershipChanged, object: window)
  }

  func allowsCommand(_ event: NSEvent) -> Bool {
    event !== dismissalEvent && permits(.keyboardCommand)
      && NSApp.modalWindow == nil && RunLoop.current.currentMode != .eventTracking
      && !(window?.firstResponder is NSTextView)
  }

  // A click in the parent closes its child menu. Consume only an anchor
  // click so it cannot immediately reopen the same menu.
  func dismissOutsideMenu(_ event: NSEvent) -> Bool {
    guard event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .otherMouseDown,
      let menu = tracking.last(where: { $0.object != nil })?.object as? any InteractionMenu else { return false }
    let toggled = menu.anchor.map { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) } ?? false
    menu.close()
    return toggled
  }

  func consumeEscape(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, event.keyCode == 53, window?.attachedSheet == nil,
      (window?.firstResponder as? NSTextView)?.hasMarkedText() != true else { return false }
    // Non-key popovers leave Escape with the owning workspace. Let AppKit
    // handle menus and any popover with its own key responder.
    if let top = tracking.last(where: { $0.object != nil })?.object {
      if let menu = top as? any InteractionMenu {
        if !event.isARepeat && event !== dismissalEvent {
          if !menu.interaction.consumeEscape(event) { menu.close() }
        }
        return true
      }
      guard let popover = top as? NSPopover, popover.isShown,
        let window, NSApp.keyWindow === window,
        (popover.contentViewController?.view.window?.firstResponder as? NSTextView)?.hasMarkedText() != true
      else { return false }
      if !event.isARepeat && event !== dismissalEvent { popover.performClose(nil) }
      return true
    }
    if event.isARepeat || event === dismissalEvent { return true }
    if let menu = window as? any InteractionMenu {
      menu.close()
      return true
    }
    return help?.cancelHelp() == true
  }
}

extension NSWindow {
  private static var interactionKey: UInt8 = 0
  var interaction: InteractionContext {
    if let context = objc_getAssociatedObject(self, &Self.interactionKey) as? InteractionContext { return context }
    let context = InteractionContext(self)
    objc_setAssociatedObject(self, &Self.interactionKey, context, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    return context
  }
  /// Read-only lookup for teardown paths. Never creates a context: forming one
  /// on a deallocating window aborts when the context stores its `weak` window.
  var existingInteraction: InteractionContext? {
    objc_getAssociatedObject(self, &Self.interactionKey) as? InteractionContext
  }
}
#endif
