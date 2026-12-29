import SwiftUI
import UniformTypeIdentifiers

// MARK: - Interaction Tuning Targets

enum DragDropTuning {
  static let activationDistance: CGFloat = 4
  static let pickupDuration: Double = 0.12
  static let displacementSpringResponse: Double = 0.18
  static let displacementSpringDamping: Double = 0.92
  static let displacementSpring: Animation = .spring(response: 0.18, dampingFraction: 0.92)
  static let insertionHysteresis: CGFloat = 5
  static let settlementSpring: Animation = .spring(response: 0.20, dampingFraction: 0.90)
  static let previewOpacity: Double = 0.95
  static let previewCornerRadius: CGFloat = 7
  static let indentStep: CGFloat = 20
  /// Deliberate horizontal travel from the original grab point before a task nests.
  static let nestingDistance: CGFloat = 24
  static let nestingHysteresis: CGFloat = 8
  static let collapsedParentExpandDelay: Double = 0.55
  static let sidebarSpringLoadDelay: Double = 0.60
  static let autoscrollBand: CGFloat = 40
  static let calendarSnapMinutes: Int = 15
  static let calendarFineSnapMinutes: Int = 5
}

// MARK: - Standardized Drop Proposals

enum DropEdge: Equatable, Sendable {
  case before
  case after
}

/// Identifies the one surface that owns a hover/insertion projection. The same
/// task, section or column id can exist in several split panes; dropping and
/// placeholder presentation are only valid for the pane under the pointer.
struct DropPresentationID: Hashable, Sendable {
  let windowID: Int
  let paneID: ObjectIdentifier?
  let surface: String

  init(windowID: Int = 0, paneID: ObjectIdentifier? = nil, surface: String) {
    self.windowID = windowID
    self.paneID = paneID
    self.surface = surface
  }
}

/// One authoritative drop position shared by hover presentation and commit.
/// List containers use a section identifier; board containers use a column
/// identifier. `beforeID` and `afterID` name the neighboring tasks in the
/// destination order, while `parentID`/`depth` describe hierarchy in lists.
struct TaskDropDestination: Equatable, Sendable {
  let containerID: String
  let parentID: String?
  let beforeID: UUID?
  let afterID: UUID?
  let depth: Int

  var anchorID: UUID? { beforeID ?? afterID }
  var insertAfter: Bool { beforeID == nil && afterID != nil }

  func replacing(parentID: String?, depth: Int) -> TaskDropDestination {
    TaskDropDestination(containerID: containerID, parentID: parentID,
      beforeID: beforeID, afterID: afterID, depth: depth)
  }
}

enum DragPhase: Equatable, Sendable {
  case idle
  case lifting
  case dragging
  case settling
  case cancelling
}

enum TaskDragSourceKind: Equatable, Sendable {
  case listRow
  case boardCard
  case other
}

enum DropProposal: Equatable, Sendable {
  case none
  case taskDestination(TaskDropDestination)
  case containerHighlight(targetID: String)
  case timeBlockPreview(day: Date, start: Date, durationMinutes: Int, hasConflict: Bool)
  case invalid
}

// MARK: - Spring-Loaded Expansion Controller

@MainActor
final class SpringLoadedController {
  private let clock: any Clock<Duration>
  init(clock: any Clock<Duration> = ContinuousClock()) { self.clock = clock }

  private var hoverTask: Task<Void, Never>?
  private var hoveredID: String?
  private var temporaryReverts: [() -> Void] = []

  func hover(id: String, delay: Double, expand: @escaping @MainActor () -> Bool, revert: @escaping @MainActor () -> Void) {
    if hoveredID == id { return }
    cancelHover()
    hoveredID = id
    hoverTask = Task { @MainActor [weak self, clock] in
      do { try await clock.sleep(for: .seconds(max(0.05, delay))) } catch { return }
      guard !Task.isCancelled, let self, self.hoveredID == id else { return }
      if expand() {
        self.temporaryReverts.append(revert)
      }
    }
  }

  func cancelHover(for id: String? = nil) {
    if let id, hoveredID != id { return }
    hoverTask?.cancel()
    hoverTask = nil
    hoveredID = nil
  }

  func finish(committed: Bool) {
    cancelHover()
    if !committed {
      for revert in temporaryReverts.reversed() {
        revert()
      }
    }
    temporaryReverts.removeAll()
  }
}

// MARK: - Shared Drag Session Coordinator

@MainActor
final class DragSessionCoordinator: ObservableObject {
  static let shared = DragSessionCoordinator()

  // Set only while our own AppKit source owns the dragging session.
  var localPayload: String?
  #if TASKS
    var taskSnapshot: (version: UUID, rows: [UUID: Todo])?
  #endif
  @Published private(set) var activeTaskIDs: [UUID] = [] {
    didSet { activeTaskIDSet = Set(activeTaskIDs) }
  }
  private(set) var activeTaskIDSet: Set<UUID> = []
  @Published private(set) var activeListID: String?
  @Published private(set) var activeEventPayload: String?
  @Published private(set) var proposal: DropProposal = .none
  /// The presentation that owns `proposal`. Nil for unscoped legacy callers.
  private(set) var proposalScope: DropPresentationID?
  @Published private(set) var phase: DragPhase = .idle
  /// Monotonic drag-session token. Delayed native/storage callbacks carry the
  /// token they started with and may not clear a newer session's state.
  private(set) var session: UInt64 = 0
  /// Emitted after the drag state has been stored. `@Published` itself emits
  /// during `willSet`, before readers would see the new proposal or active IDs.
  @Published private(set) var stateRevision: UInt64 = 0

  /// Measured presentation geometry captured when the source begins a drag.
  /// Destinations use it for placeholder size and relative nesting decisions.
  private(set) var draggedItemHeight: CGFloat?
  private(set) var draggedItemWidth: CGFloat?
  private(set) var dragSourceKind: TaskDragSourceKind = .other
  private(set) var dragHorizontalDelta: CGFloat = 0
  var dragStartWindowX: CGFloat?
  private(set) var dragGrabOffset: CGPoint?
  private(set) var dragSourceSize: CGSize?

  /// Last horizontal indent resolved for a given row target, used for nesting hysteresis.
  var lastIndentTargetID: String?
  var lastResolvedIndent: Int?

  let springLoader = SpringLoadedController()

  var isDragging: Bool {
    !activeTaskIDs.isEmpty || activeListID != nil || activeEventPayload != nil
  }

  func beginTaskDrag(ids: [UUID], itemHeight: CGFloat? = nil, itemWidth: CGFloat? = nil,
    sourceKind: TaskDragSourceKind = .other) {
    #if os(macOS)
      WindowPointerRouter.dragBegan()
    #endif
    session &+= 1
    activeTaskIDs = ids
    activeListID = nil
    activeEventPayload = nil
    proposal = .none
    proposalScope = nil
    lastIndentTargetID = nil
    lastResolvedIndent = nil
    draggedItemHeight = itemHeight
    draggedItemWidth = itemWidth
    dragSourceKind = sourceKind
    dragHorizontalDelta = 0
    dragStartWindowX = nil
    dragGrabOffset = nil
    dragSourceSize = nil
    phase = .lifting
    stateRevision &+= 1
  }

  #if os(macOS)
    /// Called after `beginTaskDrag` from the native controller with the exact
    /// press location and source view size.
    func captureDragSource(view: NSView, downEvent: NSEvent) {
      let point = downEvent.locationInWindow
      dragStartWindowX = point.x
      dragGrabOffset = view.convert(point, from: nil)
      dragSourceSize = view.bounds.size
      if draggedItemWidth == nil, view.bounds.width > 0 {
        draggedItemWidth = view.bounds.width
      }
      if draggedItemHeight == nil, view.bounds.height > 0 {
        draggedItemHeight = view.bounds.height
      }
      dragHorizontalDelta = 0
    }

    /// Updates horizontal displacement for nesting. AppKit window coordinates
    /// always increase to the right, independent of the row's layout direction.
    func updatePointer(windowX: CGFloat) {
      if let start = dragStartWindowX {
        dragHorizontalDelta = windowX - start
      }
    }
  #endif

  func beginDragging() {
    if phase == .lifting { phase = .dragging }
  }

  func beginSettlement() {
    if phase == .dragging || phase == .lifting { phase = .settling }
  }

  /// Board destinations belong to columns; list destinations belong to sections.
  func boardDestination(for containerID: String) -> TaskDropDestination? {
    guard proposalScope == nil,
      case .taskDestination(let destination) = proposal,
      destination.containerID == containerID else { return nil }
    return destination
  }

  func boardDestination(for containerID: String, in scope: DropPresentationID) -> TaskDropDestination? {
    guard proposalScope == scope,
      case .taskDestination(let destination) = proposal,
      destination.containerID == containerID else { return nil }
    return destination
  }

  /// Proposal visible only to its owning surface. Other panes keep showing
  /// their stable data until the targeted pane commits its optimistic change.
  func proposal(for scope: DropPresentationID) -> DropProposal {
    proposalScope == scope ? proposal : .none
  }

  func beginListDrag(id: String) {
    #if os(macOS)
      WindowPointerRouter.dragBegan()
    #endif
    session &+= 1
    activeTaskIDs = []
    activeListID = id
    activeEventPayload = nil
    proposal = .none
    proposalScope = nil
    stateRevision &+= 1
  }

  func beginEventDrag(payload: String) {
    #if os(macOS)
      WindowPointerRouter.dragBegan()
    #endif
    session &+= 1
    activeTaskIDs = []
    activeListID = nil
    activeEventPayload = payload
    proposal = .none
    proposalScope = nil
    stateRevision &+= 1
  }

  /// Unscoped legacy entry point. Prefer `updateProposal(_:from:)`.
  func updateProposal(_ next: DropProposal) {
    if proposal != next || proposalScope != nil {
      proposal = next
      proposalScope = nil
      stateRevision &+= 1
    }
  }

  func updateProposal(_ next: DropProposal, from scope: DropPresentationID) {
    let target: DropPresentationID? = next == .none ? nil : scope
    if proposal != next || proposalScope != target {
      proposal = next
      proposalScope = target
      stateRevision &+= 1
    }
  }

  /// Unscoped legacy entry point. Only clears an unscoped proposal so a stale
  /// exit from one pane can never erase the targeted pane's projection.
  func clearProposalIfMatching(_ predicate: (DropProposal) -> Bool) {
    if proposalScope == nil, predicate(proposal) {
      proposal = .none
      stateRevision &+= 1
    }
  }

  func clearProposalIfMatching(from scope: DropPresentationID, _ predicate: (DropProposal) -> Bool) {
    if proposalScope == scope, predicate(proposal) {
      proposal = .none
      proposalScope = nil
      stateRevision &+= 1
    }
  }

  func endDrag(committed: Bool, session expected: UInt64? = nil) {
    if let expected, expected != session { return }
    session &+= 1
    localPayload = nil
    #if TASKS
      taskSnapshot = nil
    #endif
    springLoader.finish(committed: committed)
    guard isDragging || proposal != .none || proposalScope != nil || phase != .idle
      || draggedItemHeight != nil else { return }
    if !activeTaskIDs.isEmpty { activeTaskIDs = [] }
    if activeListID != nil { activeListID = nil }
    if activeEventPayload != nil { activeEventPayload = nil }
    if proposal != .none { proposal = .none }
    proposalScope = nil
    lastIndentTargetID = nil
    lastResolvedIndent = nil
    phase = .idle
    draggedItemHeight = nil
    draggedItemWidth = nil
    dragSourceKind = .other
    dragHorizontalDelta = 0
    dragStartWindowX = nil
    dragGrabOffset = nil
    dragSourceSize = nil
    stateRevision &+= 1
  }

  func cancelDrag() {
    endDrag(committed: false)
  }
}

// MARK: - Standardized Visual Primitives

/// Animated insertion gap that opens physical space between rows or cards,
/// accompanied by a restrained leading accent indicator aligned to the destination hierarchy.
struct DropInsertionGapView: View {
  var indentLevel: Int = 0
  var leadingBase: CGFloat = 18
  var height: CGFloat = 28
  var tint: Color = Kind.tasks.tint
  var isNestedChild: Bool = false

  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let leading = leadingBase + CGFloat(max(0, indentLevel)) * DragDropTuning.indentStep
    RoundedRectangle(cornerRadius: DragDropTuning.previewCornerRadius)
      .fill(tint.opacity(isNestedChild ? 0.11 : 0.075))
      .overlay {
        if isNestedChild {
          RoundedRectangle(cornerRadius: DragDropTuning.previewCornerRadius)
            .stroke(tint.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
        }
      }
      .frame(height: height)
      .padding(.leading, leading)
      .padding(.trailing, 16)
      .allowsHitTesting(false)
      .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.98, anchor: .center)))
  }
}

/// DropDelegate wrapper that continuously reports pointer coordinates (`dropUpdated`)
/// so views can compute spatial proposals (before/after, horizontal nesting, time slots)
/// rather than relying on SwiftUI's boolean `isTargeted`.
struct SpatialStringDropDelegate: DropDelegate {
  let onEntered: (CGPoint) -> Void
  let onUpdated: (CGPoint) -> DropProposalResult
  let onExited: () -> Void
  let onPerform: ([String], CGPoint) -> Bool

  enum DropProposalResult {
    case move
    case copy
    case forbidden
  }

  func validateDrop(info: DropInfo) -> Bool {
    info.hasItemsConforming(to: [.plainText, .utf8PlainText, .text, .url])
  }

  func dropEntered(info: DropInfo) {
    onEntered(info.location)
  }

  func dropUpdated(info: DropInfo) -> SwiftUI.DropProposal? {
    switch onUpdated(info.location) {
    case .move: return SwiftUI.DropProposal(operation: .move)
    case .copy: return SwiftUI.DropProposal(operation: .copy)
    case .forbidden: return SwiftUI.DropProposal(operation: .forbidden)
    }
  }

  func dropExited(info: DropInfo) {
    onExited()
  }

  func performDrop(info: DropInfo) -> Bool {
    if let payload = DragSessionCoordinator.shared.localPayload {
      return onPerform([payload], info.location)
    }
    let providers = info.itemProviders(for: [.plainText, .utf8PlainText, .text, .url])
    guard !providers.isEmpty else { return false }
    let location = info.location
    let group = DispatchGroup()
    let lock = NSLock()
    var strings: [String] = []

    for provider in providers {
      if provider.canLoadObject(ofClass: NSString.self) {
        group.enter()
        _ = provider.loadObject(ofClass: NSString.self) { obj, _ in
          if let s = obj as? String, !s.isEmpty {
            lock.lock()
            strings.append(s)
            lock.unlock()
          }
          group.leave()
        }
      } else if provider.canLoadObject(ofClass: NSURL.self) {
        group.enter()
        _ = provider.loadObject(ofClass: NSURL.self) { obj, _ in
          if let url = obj as? URL {
            lock.lock()
            strings.append(url.absoluteString)
            lock.unlock()
          }
          group.leave()
        }
      }
    }

    group.notify(queue: .main) {
      _ = onPerform(strings, location)
    }
    return true
  }
}

// MARK: - Cursor-Anchored Native macOS Drag Source

#if os(macOS)
  import AppKit

  @MainActor
  final class MacDragController: NSObject, NSDraggingSource {
    static let shared = MacDragController()

    final class Entry {
      weak var view: NSView?
      let direct: Bool
      var isEnabled: () -> Bool
      var payload: () -> String
      var preview: @MainActor () -> NSImage
      /// Optional real row/card view used for pointer-relative pickup geometry
      /// when the preview is larger than the hit-test anchor (for example a
      /// matrix label whose preview is the whole row).
      var sourceView: (() -> NSView?)?
      var onBegin: () -> Void
      var onEnd: (Bool) -> Void

      convenience init(view: NSView, direct: Bool = false, isEnabled: @escaping () -> Bool,
        payload: @escaping () -> String, preview: @escaping () -> AnyView,
        sourceView: (() -> NSView?)? = nil,
        onBegin: @escaping () -> Void, onEnd: @escaping (Bool) -> Void) {
        self.init(view: view, direct: direct, isEnabled: isEnabled, payload: payload,
          nativePreview: { [weak view] in
            let scale = view?.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
            var image = NSImage(size: NSSize(width: 220, height: 36))
            let appearance = view?.effectiveAppearance ?? NSApp.effectiveAppearance
            appearance.performAsCurrentDrawingAppearance {
              let renderer = ImageRenderer(content: preview())
              renderer.scale = scale
              if let cg = renderer.cgImage {
                image = NSImage(cgImage: cg,
                  size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
              }
            }
            return image
          }, sourceView: sourceView, onBegin: onBegin, onEnd: onEnd)
      }

      init(
        view: NSView,
        direct: Bool,
        isEnabled: @escaping () -> Bool,
        payload: @escaping () -> String,
        nativePreview: @escaping @MainActor () -> NSImage,
        sourceView: (() -> NSView?)? = nil,
        onBegin: @escaping () -> Void,
        onEnd: @escaping (Bool) -> Void
      ) {
        self.view = view
        self.direct = direct
        self.isEnabled = isEnabled
        self.payload = payload
        self.preview = nativePreview
        self.sourceView = sourceView
        self.onBegin = onBegin
        self.onEnd = onEnd
      }
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var monitor: Any?
    private var pendingDownEvent: NSEvent?
    private var pendingEntry: Entry?
    private var activeEndCallback: ((Bool) -> Void)?
    private var activeSession: UInt64 = 0
    private var sessionActive = false

    private override init() {
      super.init()
      installMonitor()
    }

    func register(_ entry: Entry, for view: NSView) {
      entries[ObjectIdentifier(view)] = entry
    }

    func unregister(for view: NSView) {
      if pendingEntry?.view === view { cancelPress() }
      entries.removeValue(forKey: ObjectIdentifier(view))
    }

    private func cancelPress() {
      pendingDownEvent = nil
      pendingEntry = nil
    }

    private func installMonitor() {
      guard monitor == nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp, .scrollWheel, .keyDown]) {
        [weak self] event in
        guard let self else { return event }
        return self.handleEvent(event)
      }
    }

    private func handleEvent(_ event: NSEvent) -> NSEvent? {
      switch event.type {
      case .leftMouseDown:
        cancelPress()
        guard !sessionActive,
          event.clickCount == 1,
          let window = event.window,
          window.attachedSheet == nil
        else { return event }

        // A focused editor in another pane must not suppress row drags.
        if let editor = window.firstResponder as? NSTextView,
          editor.visibleRect.contains(editor.convert(event.locationInWindow, from: nil)) {
          return event
        }

        if let hit = hitTestEntry(in: window, windowPoint: event.locationInWindow) {
          pendingDownEvent = event
          pendingEntry = hit
        }
        return event

      case .leftMouseDragged:
        guard !sessionActive,
          let down = pendingDownEvent,
          let entry = pendingEntry,
          let anchorView = entry.view,
          let window = anchorView.window,
          event.window === window
        else { return event }

        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        guard hypot(dx, dy) >= DragDropTuning.activationDistance else { return event }

        cancelPress()

        guard entry.isEnabled() else { return event }
        let text = entry.payload()
        guard !text.isEmpty else { return event }

        startDrag(
          text: text,
          preview: entry.preview(),
          anchorView: anchorView,
          sourceView: entry.sourceView?() ?? anchorView,
          downEvent: down,
          currentEvent: event,
          onBegin: entry.onBegin,
          onEnd: entry.onEnd
        )
        return nil

      case .leftMouseUp, .scrollWheel:
        if pendingEntry != nil { cancelPress() }
        return event

      case .keyDown:
        if event.keyCode == 53 { cancelPress() }
        return event

      default:
        return event
      }
    }

    func hitTestEntry(in window: NSWindow, windowPoint: NSPoint) -> Entry? {
      // Warm layouts stay mounted at opacity zero. A visible native control
      // wins over smaller transparent drag anchors in those layouts.
      if let root = window.contentView,
        let hit = root.hitTest(root.superview?.convert(windowPoint, from: nil) ?? windowPoint),
        let entry = entries[ObjectIdentifier(hit)], entry.direct, entry.isEnabled() {
        return entry
      }
      // Background anchors deliberately return nil from hitTest.

      var best: (entry: Entry, area: CGFloat)?
      for entry in entries.values {
        guard !entry.direct, let view = entry.view,
          view.window === window else { continue }
        let local = view.convert(windowPoint, from: nil)
        guard view.bounds.contains(local), !view.isHiddenOrHasHiddenAncestor, view.visibleRect.contains(local),
          entry.isEnabled() else { continue }
        let area = view.bounds.width * view.bounds.height
        if best == nil || area < best!.area {
          best = (entry, area)
        }
      }
      return best?.entry
    }

    private func startDrag(
      text: String,
      preview: NSImage,
      anchorView: NSView,
      sourceView: NSView,
      downEvent: NSEvent,
      currentEvent: NSEvent,
      onBegin: () -> Void,
      onEnd: @escaping (Bool) -> Void
    ) {
      let nsImage = preview
      let imageSize = preview.size

      let pasteboardItem = NSPasteboardItem()
      pasteboardItem.setString(text, forType: .string)

      let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
      let cursorInView = anchorView.convert(currentEvent.locationInWindow, from: nil)

      sessionActive = true
      activeEndCallback = onEnd
      onBegin()
      let coordinator = DragSessionCoordinator.shared
      activeSession = coordinator.session
      coordinator.captureDragSource(view: sourceView, downEvent: downEvent)
      coordinator.localPayload = text
      coordinator.beginDragging()
      // Preserve the part of the object under the pointer instead of
      // recentering it. This keeps the lift from reading as a new object.
      let sourceSize = coordinator.dragSourceSize ?? anchorView.bounds.size
      let grab = coordinator.dragGrabOffset
      let horizontalPad = (imageSize.width - sourceSize.width) / 2
      let verticalPad = (imageSize.height - sourceSize.height) / 2
      let anchorX: CGFloat
      let anchorY: CGFloat
      if let grab, sourceSize.width > 1, sourceSize.height > 1,
        abs(horizontalPad - verticalPad) <= 0.75, horizontalPad >= 0, horizontalPad <= 40 {
        // Snapshot previews are the real source plus a symmetric shadow
        // gutter. Keep the grabbed point exactly under the pointer.
        anchorX = min(max(grab.x + horizontalPad, 0), imageSize.width)
        anchorY = min(max(grab.y + verticalPad, 0), imageSize.height)
      } else if let grab, sourceSize.width > 1, sourceSize.height > 1 {
        anchorX = min(max(imageSize.width * (grab.x / sourceSize.width), 0), imageSize.width)
        anchorY = min(max(imageSize.height * (grab.y / sourceSize.height), 0), imageSize.height)
      } else {
        anchorX = min(34, imageSize.width * 0.35)
        anchorY = imageSize.height * 0.5
      }
      let frame = NSRect(
        x: cursorInView.x - anchorX,
        y: cursorInView.y - anchorY,
        width: imageSize.width,
        height: imageSize.height
      )
      draggingItem.setDraggingFrame(frame, contents: nsImage)

      let session = anchorView.beginDraggingSession(
        with: [draggingItem],
        event: downEvent,
        source: self
      )
      session.animatesToStartingPositionsOnCancelOrFail = true
    }

    nonisolated func draggingSession(
      _ session: NSDraggingSession,
      sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
      context == .withinApplication ? [.move, .copy] : .copy
    }

    nonisolated func draggingSession(
      _ session: NSDraggingSession,
      endedAt screenPoint: NSPoint,
      operation: NSDragOperation
    ) {
      Task { @MainActor in
        self.sessionActive = false
        let coordinator = DragSessionCoordinator.shared
        let cb = self.activeEndCallback
        self.activeEndCallback = nil
        // A newer drag may have begun while AppKit was finishing this one.
        guard coordinator.session == self.activeSession else { return }
        coordinator.localPayload = nil
        cb?(operation != [])
      }
    }
  }

  @MainActor
  func settleDraggingItems(_ sender: NSDraggingInfo, for view: NSView, toScreen rect: NSRect) {
    sender.animatesToDestination = true
    sender.enumerateDraggingItems(
      options: [], for: view, classes: [NSPasteboardItem.self], searchOptions: [:]
    ) { item, index, _ in
      item.draggingFrame = rect.offsetBy(dx: CGFloat(index) * 6, dy: CGFloat(index) * 6)
    }
  }

  private final class MacDragAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }

  private struct MacDragAnchorRepresentable: NSViewRepresentable {
    let isEnabled: () -> Bool
    let payload: () -> String
    let preview: () -> AnyView
    let onBegin: () -> Void
    let onEnd: (Bool) -> Void

    func makeNSView(context: Context) -> MacDragAnchorNSView {
      let view = MacDragAnchorNSView(frame: .zero)
      let entry = MacDragController.Entry(
        view: view,
        isEnabled: isEnabled,
        payload: payload,
        preview: preview,
        onBegin: onBegin,
        onEnd: onEnd
      )
      MacDragController.shared.register(entry, for: view)
      return view
    }

    func updateNSView(_ nsView: MacDragAnchorNSView, context: Context) {
      let entry = MacDragController.Entry(
        view: nsView,
        isEnabled: isEnabled,
        payload: payload,
        preview: preview,
        onBegin: onBegin,
        onEnd: onEnd
      )
      MacDragController.shared.register(entry, for: nsView)
    }

    static func dismantleNSView(_ nsView: MacDragAnchorNSView, coordinator: ()) {
      MacDragController.shared.unregister(for: nsView)
    }
  }
  private struct HaruDraggableModifier<Preview: View>: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let enabled: Bool
    let payload: () -> String
    let onBegin: () -> Void
    let onEnd: (Bool) -> Void
    let preview: () -> Preview

    func body(content: Content) -> some View {
      #if os(macOS)
        content.background(
          MacDragAnchorRepresentable(
            isEnabled: { enabled },
            payload: payload,
            preview: { AnyView(preview().environment(\.colorScheme, colorScheme)) },
            onBegin: onBegin,
            onEnd: onEnd
          )
        )
      #else
        if enabled {
          content.draggable(payload()) {
            preview().onAppear { onBegin() }
          }
        } else {
          content
        }
      #endif
    }
  }
#endif

extension View {
  // Local AppKit drags already carry their string. External drops still
  // request their item providers synchronously inside performDrop.
  @ViewBuilder
  func haruStringDrop(_ action: @escaping ([String], CGPoint) -> Bool,
    isTargeted: @escaping (Bool) -> Void = { _ in }) -> some View {
    #if os(macOS)
      haruSpatialStringDrop(action, isTargeted: isTargeted)
    #else
      dropDestination(for: String.self, action: action, isTargeted: isTargeted)
    #endif
  }

  // Keep the target mounted while UIKit loads a board drop's provider.
  // Clear its preview in the same update as the reorder.
  func haruSpatialStringDrop(_ action: @escaping ([String], CGPoint) -> Bool,
    isTargeted: @escaping (Bool) -> Void,
    validate: (() -> Bool)? = nil) -> some View {
    onDrop(of: [.plainText, .utf8PlainText, .text, .url], delegate: SpatialStringDropDelegate(
      onEntered: { _ in isTargeted(true) },
      onUpdated: { _ in
        if let validate, !validate() {
          isTargeted(false)
          return .forbidden
        }
        return DragSessionCoordinator.shared.localPayload == nil ? .copy : .move
      },
      onExited: { isTargeted(false) },
      onPerform: { values, point in
        isTargeted(false)
        return action(values, point)
      }))
  }

  /// Cross-platform drag source modifier:
  /// - On macOS, uses AppKit's `NSDraggingSession` so the floating preview anchors directly
  ///   to the cursor regardless of row width, with guaranteed begin/end lifecycle callbacks.
  /// - On iOS, uses SwiftUI's native `.draggable`.
  @ViewBuilder
  func haruDraggable<Preview: View>(
    enabled: Bool = true,
    payload: @escaping () -> String,
    onBegin: @escaping () -> Void = {},
    onEnd: @escaping (Bool) -> Void = { _ in },
    @ViewBuilder preview: @escaping () -> Preview
  ) -> some View {
    #if os(macOS)
      self.modifier(
        HaruDraggableModifier(
          enabled: enabled,
          payload: payload,
          onBegin: onBegin,
          onEnd: onEnd,
          preview: preview
        )
      )
    #else
      if enabled {
        self.draggable(payload()) {
          preview().onAppear { onBegin() }
        }
      } else {
        self
      }
    #endif
  }
}

