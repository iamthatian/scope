import CoreGraphics
import Foundation

// MARK: - Shared Transient Presentation Model

/// Surface kinds that share Scope's native presentation container and lifecycle.
/// Content layouts stay surface-specific; only positioning, sizing, dismissal,
/// backdrop, focus restoration, and interaction blocking are shared.
enum PresentationKind: Equatable, Sendable {
  case composer
  case confirmation
  case commandPalette
  case searchPalette
  case anchoredMenu
  case propertyPicker
}

enum PresentationPosition: Equatable, Sendable {
  case centered
  case top(padding: CGFloat)
  case bottom(inset: CGFloat)
  case fill
  case anchored(edge: PresentationEdge, gap: CGFloat)
}

enum PresentationEdge: Equatable, Sendable {
  case top
  case bottom
  case leading
  case trailing
}

enum PresentationSizing: Equatable, Sendable {
  /// Content reports its own height for the proposed width, bounded by the limits.
  case intrinsic(
    minWidth: CGFloat = 0,
    maxWidth: CGFloat = .greatestFiniteMagnitude,
    minHeight: CGFloat = 0,
    maxHeight: CGFloat = .greatestFiniteMagnitude
  )
  case fixed(CGSize)
  case fill(inset: CGFloat = 0)
}

enum PresentationDismissalPolicy: Equatable, Sendable {
  case escapeAndOutsideClick
  case escapeOnly
  case outsideClickOnly
  case none
}

enum PresentationBackdrop: Equatable, Sendable {
  case none
  case dim(Double)
}

enum PresentationSurfaceColor: Equatable, Sendable {
  case none
  case surfaceBase
  case surfacePopover
  case surfaceSecondary
  case surfaceCard
}

enum PresentationBorder: Equatable, Sendable {
  case none
  case primary(Double)
  case subtle
}

/// Card chrome owned by the shared presentation host. Content layouts can opt out
/// when they render a complete surface themselves (for example the palette).
struct PresentationChrome: Equatable, Sendable {
  var surface: PresentationSurfaceColor = .none
  var cornerRadius: CGFloat = 0
  var border: PresentationBorder = .none
  var shadowOpacity: Double = 0
  var shadowRadius: CGFloat = 0
  var shadowOffsetY: CGFloat = 0
  var usesMaterial: Bool = false
  var clipsContent: Bool = true

  static let none = PresentationChrome()
}

struct PresentationConfiguration: Equatable, Sendable {
  var kind: PresentationKind
  var position: PresentationPosition
  var sizing: PresentationSizing
  var dismissal: PresentationDismissalPolicy
  var backdrop: PresentationBackdrop
  var chrome: PresentationChrome
  var horizontalInset: CGFloat
  var verticalInset: CGFloat
  var maxHeightFraction: CGFloat

  init(
    kind: PresentationKind,
    position: PresentationPosition,
    sizing: PresentationSizing,
    dismissal: PresentationDismissalPolicy,
    backdrop: PresentationBackdrop,
    chrome: PresentationChrome = .none,
    horizontalInset: CGFloat = 0,
    verticalInset: CGFloat = 0,
    maxHeightFraction: CGFloat = 1
  ) {
    self.kind = kind
    self.position = position
    self.sizing = sizing
    self.dismissal = dismissal
    self.backdrop = backdrop
    self.chrome = chrome
    self.horizontalInset = horizontalInset
    self.verticalInset = verticalInset
    self.maxHeightFraction = maxHeightFraction
  }

  static let composer = PresentationConfiguration(
    kind: .composer,
    position: .top(padding: 72),
    sizing: .intrinsic(minWidth: 360, maxWidth: 520),
    dismissal: .escapeAndOutsideClick,
    backdrop: .dim(0.05),
    chrome: PresentationChrome(
      surface: .surfaceBase,
      cornerRadius: 14,
      border: .primary(0.10),
      shadowOpacity: 0.16,
      shadowRadius: 22,
      shadowOffsetY: 10
    ),
    horizontalInset: 24,
    maxHeightFraction: 0.72
  )

  static let confirmation = PresentationConfiguration(
    kind: .confirmation,
    position: .centered,
    sizing: .intrinsic(minWidth: 300, maxWidth: 420),
    dismissal: .escapeAndOutsideClick,
    backdrop: .dim(0.24),
    chrome: PresentationChrome(
      surface: .surfacePopover,
      cornerRadius: 14,
      border: .subtle,
      shadowOpacity: 0.18,
      shadowRadius: 22,
      shadowOffsetY: 10
    ),
    horizontalInset: 16
  )

  /// Pass-through base used when a confirmation is the only visible state of a
  /// host; the visible confirmation mounts as the host's overlay surface.
  static let confirmationBase = PresentationConfiguration(
    kind: .confirmation,
    position: .centered,
    sizing: .fixed(CGSize(width: 1, height: 1)),
    dismissal: .escapeAndOutsideClick,
    backdrop: .none,
    chrome: .none
  )

  static let commandPalette = PresentationConfiguration(
    kind: .commandPalette,
    position: .top(padding: 76),
    sizing: .intrinsic(minWidth: 360, maxWidth: 600),
    dismissal: .escapeAndOutsideClick,
    backdrop: .dim(0.04),
    horizontalInset: 24,
    maxHeightFraction: 0.76
  )

  static let searchPalette = PresentationConfiguration(
    kind: .searchPalette,
    position: .top(padding: 76),
    sizing: .intrinsic(minWidth: 360, maxWidth: 600),
    dismissal: .escapeAndOutsideClick,
    backdrop: .dim(0.04),
    horizontalInset: 24,
    maxHeightFraction: 0.76
  )

  static let anchoredMenu = PresentationConfiguration(
    kind: .anchoredMenu,
    position: .anchored(edge: .bottom, gap: 6),
    sizing: .intrinsic(minWidth: 160, maxWidth: 320),
    dismissal: .escapeAndOutsideClick,
    backdrop: .none,
    chrome: .none
  )

  static let propertyPicker = PresentationConfiguration(
    kind: .propertyPicker,
    position: .anchored(edge: .bottom, gap: 6),
    sizing: .intrinsic(minWidth: 160, maxWidth: 320),
    dismissal: .escapeAndOutsideClick,
    backdrop: .none,
    chrome: .none
  )
}

/// Window- or scene-scoped coordinator for transient selection popovers.
/// Opening a peer selector closes the currently open peer in the same window
/// without interfering with other open windows or legitimate nested presentations.
@MainActor
final class HaruPresentationCoordinator {
  struct Peer: Equatable {
    let id: String
    let lifetime = UUID()
  }

  private struct Observer {
    let id: UUID
    let handler: @MainActor (Peer?) -> Void
  }

  private(set) var activePeer: Peer? {
    didSet {
      guard activePeer != oldValue else { return }
      let current = activePeer
      // Snapshot so an observer that removes itself cannot invalidate iteration.
      for observer in Array(observers) {
        observer.handler(current)
      }
    }
  }

  private var observers: [Observer] = []

  var activePeerID: String? { activePeer?.id }

  @discardableResult
  func open(peerID: String, allowNesting: Bool = false) -> Peer? {
    guard !allowNesting else { return nil }
    let peer = Peer(id: peerID)
    activePeer = peer
    return peer
  }

  func close(_ peer: Peer?) {
    if let peer, peer == activePeer { activePeer = nil }
  }

  func closeAll() { activePeer = nil }

  func isPeerActive(_ peerID: String) -> Bool {
    activePeerID == peerID
  }

  /// Observe peer transitions so native popovers dismiss when a sibling opens.
  /// Returns an opaque token that removes the observer when passed to `removeObserver(_:)`.
  @discardableResult
  func observe(_ handler: @escaping @MainActor (Peer?) -> Void) -> UUID {
    let id = UUID()
    observers.append(Observer(id: id, handler: handler))
    return id
  }

  func removeObserver(_ id: UUID) {
    observers.removeAll { $0.id == id }
  }
}

#if os(macOS)
  import AppKit

  /// Single-sheet lifecycle owner per window. Consolidates sheet presentation
  /// across `Application.Root` and product workspaces so tooltip hosting,
  /// competing transient popover dismissal, and sheet ownership share one policy.
  ///
  /// Every sheet has exactly one completion path. User-driven endings arrive
  /// through AppKit's sheet completion; model-driven dismissal records its
  /// reason before `endSheet`; both paths finish the entry exactly once.
  @MainActor final class WindowSheetPresenter {
    enum DismissalReason: Equatable, Sendable {
      case user
      case model
      case replacement
      case windowClosed
    }

    private final class Entry {
      let sheet: NSWindow
      let key: String?
      var onDismiss: (() -> Void)?
      var requestedReason: DismissalReason?
      private var didFinish = false

      init(sheet: NSWindow, key: String?, onDismiss: (() -> Void)?) {
        self.sheet = sheet
        self.key = key
        self.onDismiss = onDismiss
      }

      func finish() -> (() -> Void)? {
        guard !didFinish else { return nil }
        didFinish = true
        let callback = onDismiss
        onDismiss = nil
        return callback
      }
    }

    private weak var window: NSWindow?
    private var current: Entry?

    init(_ window: NSWindow) {
      self.window = window
    }

    var presented: NSWindow? { current?.sheet }
    var presentedKey: String? { current?.key }
    var isPresenting: Bool { current != nil || window?.attachedSheet != nil }

    @discardableResult
    func present(
      _ controller: NSViewController,
      key: String? = nil,
      onDismiss: (() -> Void)? = nil
    ) -> Bool {
      guard let window, current == nil, window.attachedSheet == nil else { return false }
      window.existingPresentations?.closeAll()
      HaruWindowTooltips.coordinator(for: window)?.dismiss(reason: .competingPresentation)
      let sheet = NSWindow(contentViewController: controller)
      sheet.isReleasedWhenClosed = false
      if controller.preferredContentSize.width > 0 {
        sheet.setContentSize(controller.preferredContentSize)
      }
      installHaruTooltips(in: sheet)
      let entry = Entry(sheet: sheet, key: key, onDismiss: onDismiss)
      current = entry
      window.beginSheet(sheet) { [weak self, entry] _ in
        let reason = entry.requestedReason ?? .user
        guard let self else {
          _ = entry.finish()
          return
        }
        self.finish(entry, reason: reason)
      }
      return true
    }

    func dismiss(
      ifKeyNotEqualTo expected: String?,
      reason: DismissalReason = .model
    ) {
      guard let entry = current, entry.key != expected else { return }
      end(entry, reason: reason)
    }

    func dismissAll(reason: DismissalReason = .windowClosed) {
      guard let window else { return }
      if let entry = current {
        end(entry, reason: reason)
      } else if let sheet = window.attachedSheet {
        window.endSheet(sheet)
      }
    }

    private func end(_ entry: Entry, reason: DismissalReason) {
      entry.requestedReason = reason
      if current === entry { current = nil }
      if let window, window.attachedSheet === entry.sheet {
        window.endSheet(entry.sheet)
      } else {
        finish(entry, reason: reason)
      }
    }

    private func finish(_ entry: Entry, reason: DismissalReason) {
      if current === entry { current = nil }
      guard let callback = entry.finish() else { return }
      callback()
    }
  }

  /// Shared lifecycle for window-scoped transient surfaces. Owns the peer
  /// token, observer, native popover delegate and exactly-once teardown so
  /// outside-click dismissal follows the same path as programmatic dismissal.
  @MainActor final class WindowPopoverHandle: NSObject, NSPopoverDelegate {
    private weak var popover: NSPopover?
    private weak var coordinator: HaruPresentationCoordinator?
    private var peer: HaruPresentationCoordinator.Peer?
    private var observer: UUID?
    private let peerID: String
    private var onDismiss: (() -> Void)?
    private var ownsPopoverDelegate = false

    var isTracking: Bool { peer != nil || coordinator != nil }

    init(peerID: String = "popover.\(UUID().uuidString)") {
      self.peerID = peerID
      super.init()
    }

    /// Claim the window's active peer before the surface is shown.
    @discardableResult
    func begin(in window: NSWindow?, onDismiss: (() -> Void)? = nil) -> Bool {
      release()
      guard let window else { return false }
      HaruWindowTooltips.coordinator(for: window)?.dismiss(reason: .competingPresentation)
      let coordinator = window.presentations
      let token = coordinator.open(peerID: peerID)
      self.coordinator = coordinator
      self.peer = token
      self.onDismiss = onDismiss
      if let token {
        observer = coordinator.observe { [weak self] active in
          guard let self, active != token else { return }
          self.coordinatorDismissed()
        }
      }
      return true
    }

    /// Attach a native popover to an already claimed peer session.
    func attach(_ popover: NSPopover) {
      guard isTracking else { return }
      self.popover = popover
      guard popover.delegate == nil || popover.delegate === self else { return }
      popover.delegate = self
      ownsPopoverDelegate = true
    }

    /// Convenience for surfaces whose entire lifetime is one popover.
    func track(
      _ popover: NSPopover,
      in window: NSWindow?,
      onDismiss: (() -> Void)? = nil
    ) {
      guard begin(in: window, onDismiss: onDismiss) else { return }
      attach(popover)
    }

    /// Dismiss without invoking `onDismiss`; use for owner-initiated teardown.
    func close() {
      let popover = self.popover
      release()
      if let popover, popover.isShown { popover.close() }
    }

    /// Detach coordination without closing the surface. Used after AppKit has
    /// already closed the popover or while the owner is being removed.
    func release() {
      if let observer {
        coordinator?.removeObserver(observer)
        self.observer = nil
      }
      if let peer {
        coordinator?.close(peer)
        self.peer = nil
      }
      if ownsPopoverDelegate, let popover, popover.delegate === self {
        popover.delegate = nil
      }
      ownsPopoverDelegate = false
      coordinator = nil
      popover = nil
      onDismiss = nil
    }

    func popoverDidClose(_ notification: Notification) {
      guard let popover, (notification.object as? NSPopover) === popover else { return }
      let callback = onDismiss
      release()
      callback?()
    }

    private func coordinatorDismissed() {
      let callback = onDismiss
      let popover = self.popover
      release()
      if let popover, popover.isShown { popover.close() }
      callback?()
    }
  }

  extension NSWindow {
    private static var presentationsKey: UInt8 = 0
    private static var sheetPresenterKey: UInt8 = 0

    /// Window-scoped peer coordinator for transient popovers and menus.
    var presentations: HaruPresentationCoordinator {
      if let existing = objc_getAssociatedObject(self, &Self.presentationsKey) as? HaruPresentationCoordinator {
        return existing
      }
      let coordinator = HaruPresentationCoordinator()
      objc_setAssociatedObject(self, &Self.presentationsKey, coordinator, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
      return coordinator
    }

    /// Read-only lookup for teardown paths that must not allocate a coordinator.
    var existingPresentations: HaruPresentationCoordinator? {
      objc_getAssociatedObject(self, &Self.presentationsKey) as? HaruPresentationCoordinator
    }

    /// Window-scoped sheet presenter enforcing shared sheet lifecycle and tooltip hosting.
    var sheetPresenter: WindowSheetPresenter {
      if let existing = objc_getAssociatedObject(self, &Self.sheetPresenterKey) as? WindowSheetPresenter {
        return existing
      }
      let presenter = WindowSheetPresenter(self)
      objc_setAssociatedObject(self, &Self.sheetPresenterKey, presenter, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
      return presenter
    }

    var existingSheetPresenter: WindowSheetPresenter? {
      objc_getAssociatedObject(self, &Self.sheetPresenterKey) as? WindowSheetPresenter
    }
  }
#endif
