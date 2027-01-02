#if os(macOS)
import AppKit

/// Shared scroll-routing policy for embedded blocks inside Haru documents.
/// Vertical scrolling always belongs to the document; horizontal scrolling is
/// permitted only for block types that support it and only when overflowing
/// (or during explicit canvas interaction for Mermaid diagrams).
enum HaruEmbeddedScrollPolicy: Equatable, Sendable {
  case table
  case codeBlock
  case math
  case image
  case mermaid
  case blockquote
  case callout

  func allowsHorizontalScroll(isCanvasInteracting: Bool = false) -> Bool {
    switch self {
    case .table, .codeBlock, .math:
      return true
    case .mermaid:
      return isCanvasInteracting
    case .image, .blockquote, .callout:
      return false
    }
  }
}

/// Coordinates scroll gesture axis-locking across the document and all embedded
/// block scroll views so that:
/// - Vertical scrolling always scrolls the document, even over tables or code blocks.
/// - Trackpad gestures lock their target (document vs. one embedded horizontal view)
///   for the full gesture including momentum, preventing jitter or mid-gesture hijacking
///   when the pointer crosses a block boundary.
/// - Every `NSEvent` is dispatched to at most one scroll container, untouched, preserving
///   native acceleration, inertia, and natural scrolling preferences.
@MainActor
final class HaruDocumentScrollCoordinator {
  static let shared = HaruDocumentScrollCoordinator()

  enum ActiveTarget {
    case document
    case embeddedHorizontal(ObjectIdentifier)
  }

  private var activeTarget: ActiveTarget?
  private var lastEventTimestamp: TimeInterval = 0
  private var isForwardingToDocument = false

  private init() {}

  /// Called by the parent document `WritingScrollView` when it directly receives a scroll
  /// event so that crossing into an embedded block mid-gesture keeps the `.document` lock.
  func observeDocumentScroll(_ event: NSEvent) {
    guard !isForwardingToDocument else { return }
    resetIfStale(event)
    if event.phase == .mayBegin {
      activeTarget = nil
    } else if event.phase == .began {
      activeTarget = .document
    } else if activeTarget == nil && hasNonZeroDelta(event) {
      activeTarget = .document
    }
    clearIfGestureFinished(event)
  }

  /// Forwards `event` to the parent document scroll view without re-triggering
  /// `observeDocumentScroll` or double-dispatching.
  func forwardToDocument(_ event: NSEvent, from view: NSView) {
    isForwardingToDocument = true
    defer { isForwardingToDocument = false }
    if let parent = Self.parentDocumentScrollView(for: view) {
      parent.scrollWheel(with: event)
    } else {
      view.nextResponder?.scrollWheel(with: event)
    }
  }

  /// Decides whether `embeddedView` should consume `event` for horizontal scrolling (`true`)
  /// or forward `event` untouched to the parent document scroll view (`false`).
  func shouldEmbeddedViewConsume(
    _ event: NSEvent,
    view: NSView,
    policy: HaruEmbeddedScrollPolicy,
    canScrollHorizontally: Bool,
    isCanvasInteracting: Bool = false
  ) -> Bool {
    resetIfStale(event)
    let viewID = ObjectIdentifier(view)
    let horizontalAllowed = canScrollHorizontally && policy.allowsHorizontalScroll(isCanvasInteracting: isCanvasInteracting)

    // Discrete mouse wheel events (no trackpad gesture phases):
    // Vertical mouse wheel always scrolls the document; only a pure horizontal wheel
    // event (dx != 0, dy == 0) scrolls an overflowing embedded block.
    if !event.hasPreciseScrollingDeltas && event.phase == [] && event.momentumPhase == [] {
      activeTarget = nil
      guard horizontalAllowed else { return false }
      let dx = abs(event.scrollingDeltaX)
      let dy = abs(event.scrollingDeltaY)
      return dx > 0 && dy == 0
    }

    // Trackpad gesture lifecycle:
    // `.mayBegin` fires on finger touchdown with (0, 0) deltas. Reset any prior lock and
    // forward to the document so touchdown cancels prior document momentum natively,
    // without locking the axis yet.
    if event.phase == .mayBegin {
      activeTarget = nil
      return false
    }

    // Start of a new finger gesture resets any previous lock.
    if event.phase == .began {
      activeTarget = nil
    }

    // If an axis/target is already locked for this gesture (including momentum), honor it.
    if let locked = activeTarget {
      let consume: Bool
      switch locked {
      case .document:
        consume = false
      case .embeddedHorizontal(let id):
        consume = (id == viewID) && horizontalAllowed
      }
      clearIfGestureFinished(event)
      return consume
    }

    // Momentum event with no prior lock (e.g., pointer drifted over block during document momentum):
    // keep scrolling the document.
    if event.phase == [] && event.momentumPhase != [] {
      activeTarget = .document
      clearIfGestureFinished(event)
      return false
    }

    // Undecided gesture: wait for the first non-zero delta before locking axis.
    let dx = abs(event.scrollingDeltaX)
    let dy = abs(event.scrollingDeltaY)
    guard dx > 0.01 || dy > 0.01 else {
      clearIfGestureFinished(event)
      return false
    }

    // Lock axis for the rest of the gesture + momentum:
    // Predominantly horizontal -> embedded block (only if overflowing & allowed by policy).
    // Predominantly vertical (or tie) -> document.
    let consume: Bool
    if horizontalAllowed && dx > dy {
      activeTarget = .embeddedHorizontal(viewID)
      consume = true
    } else {
      activeTarget = .document
      consume = false
    }
    clearIfGestureFinished(event)
    return consume
  }

  /// Finds the nearest ancestor `NSScrollView` above `view` that handles document scrolling.
  /// Handles both standalone `WritingScrollView` (when `hasVerticalScroller == true`) and
  /// `fitsContent` editors nested inside a SwiftUI `NSScrollView`.
  static func parentDocumentScrollView(for view: NSView) -> NSScrollView? {
    var cursor = view.superview
    var fallback: NSScrollView?
    while let current = cursor {
      if let scroll = current as? NSScrollView {
        if fallback == nil { fallback = scroll }
        if scroll.hasVerticalScroller {
          return scroll
        }
        if let doc = scroll.documentView, doc.bounds.height > scroll.contentView.bounds.height + 1 {
          return scroll
        }
      }
      cursor = current.superview
    }
    return fallback
  }

  private func resetIfStale(_ event: NSEvent) {
    if lastEventTimestamp > 0, event.timestamp - lastEventTimestamp > 0.6 {
      activeTarget = nil
    }
    lastEventTimestamp = event.timestamp
  }

  private func isGestureStart(_ event: NSEvent) -> Bool {
    event.phase == .began || event.phase == .mayBegin
  }

  private func hasNonZeroDelta(_ event: NSEvent) -> Bool {
    abs(event.scrollingDeltaX) > 0.01 || abs(event.scrollingDeltaY) > 0.01
  }

  private func clearIfGestureFinished(_ event: NSEvent) {
    if event.phase == .cancelled
      || event.momentumPhase == .ended
      || event.momentumPhase == .cancelled
    {
      activeTarget = nil
    }
  }
}

/// Reusable horizontal-only `NSScrollView` for embedded document blocks (tables,
/// non-wrapping code blocks, wide math expressions, etc.).
/// Vertical scrolling is never consumed here and is always forwarded to the document.
@MainActor
final class HaruEmbeddedScrollView: NSScrollView {
  let policy: HaruEmbeddedScrollPolicy
  var isCanvasInteracting: Bool = false

  init(policy: HaruEmbeddedScrollPolicy) {
    self.policy = policy
    super.init(frame: .zero)
    drawsBackground = false
    hasVerticalScroller = false
    hasHorizontalScroller = false
    autohidesScrollers = true
    scrollerStyle = .overlay
    borderType = .noBorder
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  var hasHorizontalOverflow: Bool {
    guard let doc = documentView else { return false }
    return doc.frame.width > contentView.bounds.width + 0.5
  }

  override func scrollWheel(with event: NSEvent) {
    let shouldConsume = HaruDocumentScrollCoordinator.shared.shouldEmbeddedViewConsume(
      event,
      view: self,
      policy: policy,
      canScrollHorizontally: hasHorizontalOverflow,
      isCanvasInteracting: isCanvasInteracting
    )
    if shouldConsume {
      super.scrollWheel(with: event)
      // Enforce zero vertical drift inside the embedded horizontal container.
      if abs(contentView.bounds.origin.y) > 0.01 {
        contentView.scroll(to: NSPoint(x: contentView.bounds.origin.x, y: 0))
        reflectScrolledClipView(contentView)
      }
    } else {
      HaruDocumentScrollCoordinator.shared.forwardToDocument(event, from: self)
    }
  }
}
#endif
