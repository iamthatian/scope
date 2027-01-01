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
  static let settlementDuration = 0.20
  static let previewCornerRadius: CGFloat = 7
  static let indentStep: CGFloat = 20
  static let nestingDwell: TimeInterval = 0.4
  static let nestingTolerance: CGFloat = 6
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

/// Identifies the specific presentation and session supplying the drag source,
/// so source suppression never hides the same task in an unrelated split pane.
struct DragSourceIdentity: Hashable, Sendable {
  let presentationID: DropPresentationID
  let taskIDs: Set<UUID>
  let sessionID: UInt64
}

/// Immutable geometry captured from the live source view before any drag state
/// mutation hides, collapses or reconfigures it.
struct DragPreviewGeometry: Equatable, Sendable {
  let sourceContentRect: CGRect
  let sourceSize: CGSize
  let snapshotSize: CGSize
  let imagePadding: CGFloat
  let backingScale: CGFloat
  let pointerOffset: CGPoint
}

/// Shared presentation contract implemented by drag-capable surfaces (list,
/// board, matrix, calendar, timeline) so projection, displacement and
/// settlement follow one lifecycle.
@MainActor
protocol DragPresentationSurface: AnyObject {
  var dragPresentationID: DropPresentationID? { get }
  func resolveDestination(at point: CGPoint) -> TaskDropDestination?
  func presentDestination(_ destination: TaskDropDestination?)
  func destinationScreenRect(for destination: TaskDropDestination) -> CGRect?
  func completeSettlement(committed: Bool)
}

struct ListNestingCandidate: Equatable {
  let session: UInt64
  let scope: DropPresentationID
  let sectionID: String
  let targetID: UUID
  let pointer: CGPoint
  let scrollOrigin: CGPoint

  func contains(_ point: CGPoint) -> Bool {
    hypot(point.x - pointer.x, point.y - pointer.y) <= DragDropTuning.nestingTolerance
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

enum DragPresentationKind: Equatable, Sendable {
  case insertion
  case containerTransfer
  case temporalPlacement
  case spatialPlacement
  case referenceCopy
  case externalImport
}

enum DropProposal: Equatable, Sendable {
  case none
  case taskDestination(TaskDropDestination)
  case containerHighlight(targetID: String)
  case timeBlockPreview(day: Date, start: Date, durationMinutes: Int, hasConflict: Bool)
  case referenceCopy(targetID: String)
  case invalid

  var presentationKind: DragPresentationKind {
    switch self {
    case .none, .invalid: return .externalImport
    case .taskDestination: return .insertion
    case .containerHighlight: return .containerTransfer
    case .timeBlockPreview: return .temporalPlacement
    case .referenceCopy: return .referenceCopy
    }
  }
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
  /// Contiguous visible descendants carried visually with dragged parent task(s)
  /// in outline list view. Suppressed in the owning pane alongside `activeTaskIDSet`,
  /// while `activeTaskIDSet` stays strictly the normalized root tasks.
  private(set) var carriedDescendantIDs: Set<UUID> = []
  /// Maximum relative depth below the dragged root(s) across all descendants
  /// (including collapsed ones), used to validate list reparenting.
  private(set) var draggedSubtreeDepth: Int = 0
  @Published private(set) var activeListID: String?
  @Published private(set) var activeEventPayload: String?
  private(set) var activeEventDurationMinutes: Int?
  @Published private(set) var activeHabitID: UUID?
  @Published private(set) var activeReferencePayload: String?
  @Published private(set) var proposal: DropProposal = .none
  /// The presentation that owns `proposal`. Nil for unscoped legacy callers.
  private(set) var proposalScope: DropPresentationID?
  /// The presentation that originated the active drag. When set, only this
  /// presentation suppresses the source item; other split panes stay intact.
  private(set) var sourceScope: DropPresentationID?
  private(set) var sourceIdentity: DragSourceIdentity?
  @Published private(set) var phase: DragPhase = .idle
  /// Whether the most recently ended drag was committed (true) or cancelled/failed (false).
  private(set) var lastDragCommitted: Bool = false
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
  private(set) var dragGrabOffset: CGPoint?
  private(set) var dragSourceSize: CGSize?
  private(set) var previewGeometry: DragPreviewGeometry?

  let springLoader = SpringLoadedController()

  var isDragging: Bool {
    !activeTaskIDs.isEmpty || activeListID != nil || activeEventPayload != nil
      || activeHabitID != nil || activeReferencePayload != nil
  }

  /// Reference-copy drags (e.g. linking a Note or Journal record) keep their
  /// source row intact and never suppress or collapse its layout space.
  var suppressesSource: Bool {
    activeReferencePayload == nil && isDragging
  }

  /// Returns the task IDs whose source representation should be suppressed in
  /// `scope`. When `sourceScope` is set, unrelated split panes keep rendering
  /// their mounted rows/cards normally.
  func suppressedSourceTaskIDs(in scope: DropPresentationID?) -> Set<UUID> {
    guard suppressesSource, !activeTaskIDSet.isEmpty else { return [] }
    let combined = carriedDescendantIDs.isEmpty
      ? activeTaskIDSet : activeTaskIDSet.union(carriedDescendantIDs)
    guard let sourceScope else { return combined }
    return scope == sourceScope ? combined : []
  }

  func isSourceSuppressed(_ id: UUID, in scope: DropPresentationID?) -> Bool {
    suppressedSourceTaskIDs(in: scope).contains(id)
  }

  func beginTaskDrag(ids: [UUID], itemHeight: CGFloat? = nil, itemWidth: CGFloat? = nil,
    sourceKind: TaskDragSourceKind = .other, sourceScope: DropPresentationID? = nil,
    carriedDescendantIDs: Set<UUID> = [], draggedSubtreeDepth: Int = 0) {
    #if os(macOS)
      WindowPointerRouter.dragBegan()
    #endif
    session &+= 1
    activeTaskIDs = ids
    self.carriedDescendantIDs = carriedDescendantIDs.subtracting(activeTaskIDSet)
    self.draggedSubtreeDepth = max(0, draggedSubtreeDepth)
    activeListID = nil
    activeEventPayload = nil
    activeEventDurationMinutes = nil
    activeHabitID = nil
    activeReferencePayload = nil
    proposal = .none
    proposalScope = nil
    self.sourceScope = sourceScope
    sourceIdentity = sourceScope.map {
      DragSourceIdentity(presentationID: $0, taskIDs: Set(ids), sessionID: session)
    }
    draggedItemHeight = itemHeight
    draggedItemWidth = itemWidth
    dragSourceKind = sourceKind
    dragGrabOffset = nil
    dragSourceSize = nil
    previewGeometry = nil
    phase = .lifting
    lastDragCommitted = false
    stateRevision &+= 1
  }

  /// Stores immutable preview geometry captured before `beginTaskDrag` mutated
  /// or hid the source view.
  func applyPreviewGeometry(_ geometry: DragPreviewGeometry) {
    previewGeometry = geometry
    dragGrabOffset = geometry.pointerOffset
    dragSourceSize = geometry.sourceSize
    if draggedItemWidth == nil, geometry.sourceSize.width > 0 {
      draggedItemWidth = geometry.sourceSize.width
    }
    if draggedItemHeight == nil, geometry.sourceSize.height > 0 {
      draggedItemHeight = geometry.sourceSize.height
    }
  }

  #if os(macOS)
    /// Captures immutable source geometry from a live view prior to publishing
    /// drag state.
    static func measurePreviewGeometry(
      view: NSView,
      contentRect: CGRect? = nil,
      snapshotSize: CGSize,
      downEvent: NSEvent
    ) -> DragPreviewGeometry {
      let rect = contentRect ?? view.bounds
      let sourceSize = rect.size
      let point = downEvent.locationInWindow
      let local = view.convert(point, from: nil)
      let pointerOffset = CGPoint(x: local.x - rect.minX, y: local.y - rect.minY)
      let horizontalPad = max(0, (snapshotSize.width - sourceSize.width) / 2)
      let verticalPad = max(0, (snapshotSize.height - sourceSize.height) / 2)
      let imagePadding = abs(horizontalPad - verticalPad) <= 0.75 ? horizontalPad : 0
      let scale = min(max(view.window?.backingScaleFactor
        ?? NSScreen.main?.backingScaleFactor ?? 2, 1), 3)
      return DragPreviewGeometry(
        sourceContentRect: rect,
        sourceSize: sourceSize,
        snapshotSize: snapshotSize,
        imagePadding: imagePadding,
        backingScale: scale,
        pointerOffset: pointerOffset
      )
    }

    /// Legacy entry point retained for callers that capture after `beginTaskDrag`.
    func captureDragSource(view: NSView, downEvent: NSEvent, snapshotSize: CGSize? = nil) {
      let geometry = Self.measurePreviewGeometry(
        view: view,
        snapshotSize: snapshotSize ?? view.bounds.size,
        downEvent: downEvent
      )
      applyPreviewGeometry(geometry)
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

  func beginListDrag(id: String, sourceScope: DropPresentationID? = nil) {
    #if os(macOS)
      WindowPointerRouter.dragBegan()
    #endif
    session &+= 1
    activeTaskIDs = []
    carriedDescendantIDs = []
    draggedSubtreeDepth = 0
    activeListID = id
    activeEventPayload = nil
    activeEventDurationMinutes = nil
    activeHabitID = nil
    activeReferencePayload = nil
    proposal = .none
    proposalScope = nil
    self.sourceScope = sourceScope
    sourceIdentity = nil
    phase = .lifting
    lastDragCommitted = false
    stateRevision &+= 1
  }

  func beginEventDrag(payload: String, durationMinutes: Int? = nil, sourceScope: DropPresentationID? = nil) {
    #if os(macOS)
      WindowPointerRouter.dragBegan()
    #endif
    session &+= 1
    activeTaskIDs = []
    activeListID = nil
    activeEventPayload = payload
    activeEventDurationMinutes = durationMinutes
    activeHabitID = nil
    activeReferencePayload = nil
    proposal = .none
    proposalScope = nil
    self.sourceScope = sourceScope
    sourceIdentity = nil
    phase = .lifting
    lastDragCommitted = false
    stateRevision &+= 1
  }

  func beginHabitDrag(id: UUID, durationMinutes: Int? = nil, sourceScope: DropPresentationID? = nil) {
    #if os(macOS)
      WindowPointerRouter.dragBegan()
    #endif
    session &+= 1
    activeTaskIDs = []
    activeListID = nil
    activeEventPayload = nil
    activeEventDurationMinutes = durationMinutes
    activeHabitID = id
    activeReferencePayload = nil
    proposal = .none
    proposalScope = nil
    self.sourceScope = sourceScope
    sourceIdentity = nil
    phase = .lifting
    lastDragCommitted = false
    stateRevision &+= 1
  }

  func beginReferenceDrag(payload: String, sourceScope: DropPresentationID? = nil) {
    #if os(macOS)
      WindowPointerRouter.dragBegan()
    #endif
    session &+= 1
    activeTaskIDs = []
    activeListID = nil
    activeEventPayload = nil
    activeEventDurationMinutes = nil
    activeHabitID = nil
    activeReferencePayload = payload
    proposal = .none
    proposalScope = nil
    self.sourceScope = sourceScope
    sourceIdentity = nil
    phase = .lifting
    lastDragCommitted = false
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
    lastDragCommitted = committed
    session &+= 1
    localPayload = nil
    #if TASKS
      taskSnapshot = nil
    #endif
    springLoader.finish(committed: committed)
    guard isDragging || proposal != .none || proposalScope != nil || phase != .idle
      || draggedItemHeight != nil else { return }
    if !activeTaskIDs.isEmpty { activeTaskIDs = [] }
    carriedDescendantIDs = []
    draggedSubtreeDepth = 0
    if activeListID != nil { activeListID = nil }
    if activeEventPayload != nil { activeEventPayload = nil }
    activeEventDurationMinutes = nil
    if activeHabitID != nil { activeHabitID = nil }
    if activeReferencePayload != nil { activeReferencePayload = nil }
    if proposal != .none { proposal = .none }
    proposalScope = nil
    sourceScope = nil
    sourceIdentity = nil
    phase = .idle
    draggedItemHeight = nil
    draggedItemWidth = nil
    dragSourceKind = .other
    dragGrabOffset = nil
    dragSourceSize = nil
    previewGeometry = nil
    stateRevision &+= 1
    #if os(macOS)
      WindowPointerRouter.dragEnded()
    #endif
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
        } else {
          RoundedRectangle(cornerRadius: DragDropTuning.previewCornerRadius)
            .stroke(tint.opacity(0.28), lineWidth: 0.75)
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
/// so views can compute spatial proposals (before/after, task destinations, time slots)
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
    Self.load(providers) { strings in _ = onPerform(strings, location) }
    return true
  }

  static func load(_ providers: [NSItemProvider], preferURLs: Bool = false,
    completion: @escaping ([String]) -> Void) {
    // Hours assigns consecutive slots in source order. Provider latency must
    // never decide which task lands first.
    let group = DispatchGroup()
    let lock = NSLock()
    var strings = Array<String?>(repeating: nil, count: providers.count)
    for (index, provider) in providers.enumerated() {
      let text = provider.canLoadObject(ofClass: NSString.self)
      let url = provider.canLoadObject(ofClass: NSURL.self)
      guard text || url else { continue }
      group.enter()
      func finish(_ value: String?) {
        lock.lock()
        strings[index] = value
        lock.unlock()
        group.leave()
      }
      if url && (preferURLs || !text) {
        _ = provider.loadObject(ofClass: NSURL.self) { obj, _ in
          if let url = obj as? URL { finish(url.absoluteString) }
          else if text {
            _ = provider.loadObject(ofClass: NSString.self) { obj, _ in finish(obj as? String) }
          } else { finish(nil) }
        }
      } else {
        _ = provider.loadObject(ofClass: NSString.self) { obj, _ in finish(obj as? String) }
      }
    }
    group.notify(queue: .main) {
      completion(strings.compactMap { $0 }.filter { !$0.isEmpty })
    }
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
      /// Optional content rect within `sourceView` (for example excluding the
      /// list selection gutter) so pickup anchoring and settlement align to the
      /// exact snapshotted task bounds.
      var sourceContentRect: (() -> CGRect?)?
      var onBegin: () -> Void
      var onEnd: (Bool) -> Void

      convenience init(view: NSView, direct: Bool = false, isEnabled: @escaping () -> Bool,
        payload: @escaping () -> String, preview: @escaping () -> AnyView,
        nativePreview: (@MainActor () -> NSImage?)? = nil,
        sourceView: (() -> NSView?)? = nil,
        sourceContentRect: (() -> CGRect?)? = nil,
        onBegin: @escaping () -> Void, onEnd: @escaping (Bool) -> Void) {
        self.init(view: view, direct: direct, isEnabled: isEnabled, payload: payload,
          nativePreview: { [weak view] in
            if let snapshot = nativePreview?() { return snapshot }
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
          }, sourceView: sourceView, sourceContentRect: sourceContentRect, onBegin: onBegin, onEnd: onEnd)
      }

      init(
        view: NSView,
        direct: Bool,
        isEnabled: @escaping () -> Bool,
        payload: @escaping () -> String,
        nativePreview: @escaping @MainActor () -> NSImage,
        sourceView: (() -> NSView?)? = nil,
        sourceContentRect: (() -> CGRect?)? = nil,
        onBegin: @escaping () -> Void,
        onEnd: @escaping (Bool) -> Void
      ) {
        self.view = view
        self.direct = direct
        self.isEnabled = isEnabled
        self.payload = payload
        self.preview = nativePreview
        self.sourceView = sourceView
        self.sourceContentRect = sourceContentRect
        self.onBegin = onBegin
        self.onEnd = onEnd
      }
    }

    private struct ActiveNativeSession {
      let token: UInt64
      let onEnd: (Bool) -> Void
    }

    private var entries: [ObjectIdentifier: Entry] = [:]
    private var monitor: Any?
    private var pressRevision: UInt64 = 0
    private var pendingDownEvent: NSEvent?
    private var pendingEntry: Entry?
    private var activeSessions: [ObjectIdentifier: ActiveNativeSession] = [:]
    private var sessionActive = false

    #if HARU_BENCH
    var registrationCounts: [Int] { [entries.count, monitor == nil ? 0 : 1] }
    #endif

    private override init() { super.init() }

    func register(_ entry: Entry, for view: NSView) {
      installMonitor()
      entries[ObjectIdentifier(view)] = entry
    }

    func invalidatePress(for view: NSView) {
      if pendingEntry?.view === view || pendingEntry?.view?.isDescendant(of: view) == true { cancelPress() }
    }

    func unregister(for view: NSView) {
      invalidatePress(for: view)
      entries.removeValue(forKey: ObjectIdentifier(view))
      if entries.isEmpty, let monitor {
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
      }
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
          pressRevision = window.interaction.revision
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

        guard pressRevision == window.interaction.revision, window.interaction.permits(.beginDrag, anchorView),
          !anchorView.isHiddenOrHasHiddenAncestor, entry.isEnabled() else { return event }
        let text = entry.payload()
        guard !text.isEmpty else { return event }

        startDrag(
          text: text,
          preview: entry.preview(),
          anchorView: anchorView,
          sourceView: entry.sourceView?() ?? anchorView,
          sourceContentRect: entry.sourceContentRect?(),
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
        let entry = entries[ObjectIdentifier(hit)], entry.direct, window.interaction.permits(.beginDrag, hit), entry.isEnabled() {
        return entry
      }
      // Background anchors deliberately return nil from hitTest.

      var best: (entry: Entry, area: CGFloat)?
      for entry in entries.values {
        guard !entry.direct, let view = entry.view,
          view.window === window, window.interaction.permits(.beginDrag, view) else { continue }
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

    struct DragPipelineSnapshot: Sendable {
      let stage: String
      let sourceBounds: CGRect
      let sourceContentRect: CGRect
      let backingScale: CGFloat
      let layerTransformIsIdentity: Bool
      let imageSize: CGSize
      let pixelSize: CGSize
      let draggingFrame: CGRect
      let componentFrames: [CGRect]
      let componentImageSizes: [CGSize]
    }

    /// Optional hook for automated tests and live diagnostics to inspect
    /// Stage 1–4 drag preview geometry without modifying production flow.
    var diagnosticHandler: ((DragPipelineSnapshot) -> Void)?

    private var diagnosticsEnabled: Bool {
      diagnosticHandler != nil || ProcessInfo.processInfo.environment["HARU_DRAG_DIAG"] == "1"
    }

    private func emitDiagnostic(_ snapshot: DragPipelineSnapshot) {
      diagnosticHandler?(snapshot)
      if ProcessInfo.processInfo.environment["HARU_DRAG_DIAG"] == "1" {
        print(
          "[HaruDragDiag] stage=\(snapshot.stage) sourceBounds=\(snapshot.sourceBounds) "
            + "contentRect=\(snapshot.sourceContentRect) scale=\(snapshot.backingScale) "
            + "identityTransform=\(snapshot.layerTransformIsIdentity) imageSize=\(snapshot.imageSize) "
            + "pixelSize=\(snapshot.pixelSize) draggingFrame=\(snapshot.draggingFrame) "
            + "componentFrames=\(snapshot.componentFrames) componentImageSizes=\(snapshot.componentImageSizes)"
        )
      }
    }

    func startDrag(
      text: String,
      preview: NSImage,
      anchorView: NSView,
      sourceView: NSView,
      sourceContentRect: CGRect?,
      downEvent: NSEvent,
      currentEvent: NSEvent,
      onBegin: () -> Void,
      onEnd: @escaping (Bool) -> Void
    ) {
      let nsImage = preview
      let imageSize = preview.size
      // Capture immutable source geometry BEFORE `onBegin()` publishes drag
      // state that may hide, collapse or reconfigure `sourceView`.
      let geometry = DragSessionCoordinator.measurePreviewGeometry(
        view: sourceView,
        contentRect: sourceContentRect,
        snapshotSize: imageSize,
        downEvent: downEvent
      )
      // Always initiate native drags from a stable, non-recycled host view
      // (`window.contentView`) rather than a virtualized or hidden task cell.
      let hostView = sourceView.window?.contentView ?? anchorView.window?.contentView ?? anchorView
      let sourceRect = sourceContentRect ?? sourceView.bounds
      let contentRectInHost = hostView.convert(sourceRect, from: sourceView)
      let downPointInHost = hostView.convert(downEvent.locationInWindow, from: nil)
      let sourceBoundsSnapshot = sourceView.bounds
      let layerIdentity = sourceView.layer.map { CATransform3DIsIdentity($0.transform) } ?? true

      let pasteboardItem = NSPasteboardItem()
      pasteboardItem.setString(text, forType: .string)

      let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)

      // Compute the initial draggingFrame in `hostView` coordinates aligned
      // with `downEvent` (which AppKit uses to compute the drag offset).
      let sourceSize = geometry.sourceSize
      let grab = geometry.pointerOffset
      let horizontalPad = (imageSize.width - sourceSize.width) / 2
      let verticalPad = (imageSize.height - sourceSize.height) / 2
      let frame: NSRect
      if sourceSize.width > 1, sourceSize.height > 1,
        abs(horizontalPad - verticalPad) <= 0.75, horizontalPad >= 0, horizontalPad <= 40 {
        // Snapshot previews are the real source plus a symmetric shadow gutter.
        // Expanding the exact converted content rect places the preview 1:1
        // over the source view regardless of flippedness.
        frame = NSRect(
          x: contentRectInHost.minX - horizontalPad,
          y: contentRectInHost.minY - verticalPad,
          width: imageSize.width,
          height: imageSize.height
        )
      } else {
        let anchorX: CGFloat
        let anchorY: CGFloat
        if sourceSize.width > 1, sourceSize.height > 1 {
          anchorX = min(max(imageSize.width * (grab.x / sourceSize.width), 0), imageSize.width)
          let normalizedY = grab.y / sourceSize.height
          let hostY = hostView.isFlipped ? normalizedY : (1 - normalizedY)
          anchorY = min(max(imageSize.height * hostY, 0), imageSize.height)
        } else {
          anchorX = min(34, imageSize.width * 0.35)
          anchorY = imageSize.height * 0.5
        }
        frame = NSRect(
          x: downPointInHost.x - anchorX,
          y: downPointInHost.y - anchorY,
          width: imageSize.width,
          height: imageSize.height
        )
      }
      draggingItem.setDraggingFrame(frame, contents: nsImage)

      let pixelSize: CGSize
      if let rep = nsImage.representations.first {
        pixelSize = CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
      } else {
        pixelSize = .zero
      }
      if diagnosticsEnabled {
        NativeDragPreview.writeDiagnosticPNG(nsImage, label: "stage2-preview")
        let comps = draggingItem.imageComponents ?? []
        emitDiagnostic(DragPipelineSnapshot(
          stage: "stage3-item",
          sourceBounds: sourceBoundsSnapshot,
          sourceContentRect: sourceRect,
          backingScale: geometry.backingScale,
          layerTransformIsIdentity: layerIdentity,
          imageSize: imageSize,
          pixelSize: pixelSize,
          draggingFrame: draggingItem.draggingFrame,
          componentFrames: comps.map(\.frame),
          componentImageSizes: comps.compactMap { ($0.contents as? NSImage)?.size }
        ))
      }

      sessionActive = true
      onBegin()
      let coordinator = DragSessionCoordinator.shared
      let sessionToken = coordinator.session
      coordinator.applyPreviewGeometry(geometry)
      #if TASKS
      let card = DragCard.shared
      if card.isLifting {
        card.capture(contentRectInHost, in: hostView, at: downPointInHost)
        let pixel = NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }
        draggingItem.setDraggingFrame(CGRect(origin: downPointInHost, size: pixel.size), contents: pixel)
      }
      #endif
      coordinator.localPayload = text
      coordinator.beginDragging()

      let session = hostView.beginDraggingSession(
        with: [draggingItem],
        event: downEvent,
        source: self
      )
      session.draggingFormation = .none
      activeSessions[ObjectIdentifier(session)] = ActiveNativeSession(
        token: sessionToken,
        onEnd: onEnd
      )
      session.animatesToStartingPositionsOnCancelOrFail = true
      #if TASKS
      if card.isLifting {
        session.animatesToStartingPositionsOnCancelOrFail = false
        card.move(windowPoint: currentEvent.locationInWindow)
      }
      #endif

      if diagnosticsEnabled {
        session.enumerateDraggingItems(
          options: [], for: nil, classes: [NSPasteboardItem.self], searchOptions: [:]
        ) { item, _, _ in
          let comps = item.imageComponents ?? []
          self.emitDiagnostic(DragPipelineSnapshot(
            stage: "stage4-session-begin",
            sourceBounds: sourceBoundsSnapshot,
            sourceContentRect: sourceRect,
            backingScale: geometry.backingScale,
            layerTransformIsIdentity: layerIdentity,
            imageSize: imageSize,
            pixelSize: pixelSize,
            draggingFrame: item.draggingFrame,
            componentFrames: comps.map(\.frame),
            componentImageSizes: comps.compactMap { ($0.contents as? NSImage)?.size }
          ))
        }
      }
    }

    nonisolated func draggingSession(_ session: NSDraggingSession, willBeginAt screenPoint: NSPoint) {
      Task { @MainActor in
        guard self.diagnosticsEnabled else { return }
        session.enumerateDraggingItems(
          options: [], for: nil, classes: [NSPasteboardItem.self], searchOptions: [:]
        ) { item, _, _ in
          let comps = item.imageComponents ?? []
          let geom = DragSessionCoordinator.shared.previewGeometry
          self.emitDiagnostic(DragPipelineSnapshot(
            stage: "stage4-session-willBegin",
            sourceBounds: geom?.sourceContentRect ?? .zero,
            sourceContentRect: geom?.sourceContentRect ?? .zero,
            backingScale: geom?.backingScale ?? 1,
            layerTransformIsIdentity: true,
            imageSize: geom?.snapshotSize ?? .zero,
            pixelSize: .zero,
            draggingFrame: item.draggingFrame,
            componentFrames: comps.map(\.frame),
            componentImageSizes: comps.compactMap { ($0.contents as? NSImage)?.size }
          ))
        }
      }
    }

    func registerActiveSessionForTesting(key: ObjectIdentifier, token: UInt64, onEnd: @escaping (Bool) -> Void) {
      sessionActive = true
      activeSessions[key] = ActiveNativeSession(token: token, onEnd: onEnd)
    }

    #if TASKS
    nonisolated func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
      let key = ObjectIdentifier(session)
      Task { @MainActor in
        guard self.activeSessions[key] != nil else { return }
        DragCard.shared.move(screen: screenPoint)
      }
    }
    #endif

    /// Exposed for regression testing of token-safe session cleanup.
    func completeSession(key: ObjectIdentifier, committed: Bool) {
      guard let finished = activeSessions.removeValue(forKey: key) else { return }
      sessionActive = !activeSessions.isEmpty
      let coordinator = DragSessionCoordinator.shared
      // A newer drag may have begun while AppKit was finishing this one.
      // Never consume or clear another session's state.
      #if TASKS
      if !sessionActive { DragCard.shared.endSession(finished.token, committed: committed) }
      #endif
      guard coordinator.session == finished.token else { return }
      coordinator.localPayload = nil
      finished.onEnd(committed)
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
      let key = ObjectIdentifier(session)
      let committed = operation != []
      Task { @MainActor in
        self.completeSession(key: key, committed: committed)
      }
    }
  }

  /// Animates the native drag image directly onto `rect` (in screen coordinates).
  /// Pass `nil` to `enumerateDraggingItems(for:)` so AppKit interprets
  /// `item.draggingFrame` in screen coordinates rather than re-converting it
  /// through a view's local coordinate system. Expands `rect` by the preview's
  /// shadow padding so the content inside the snapshot lands 1:1 with no scale
  /// jump.
  @MainActor
  func settleDraggingItems(
    _ sender: NSDraggingInfo,
    toScreen rect: NSRect,
    padding: CGFloat? = nil
  ) {
    #if TASKS
    // A calendar lift owns the visible card. Wait for AppKit's result before
    // flying to the frozen slot, since the destination may reject the write.
    if DragCard.shared.prepareLanding(screen: rect) {
      sender.animatesToDestination = false
      return
    }
    #endif
    let pad = padding ?? DragSessionCoordinator.shared.previewGeometry?.imagePadding ?? 0
    let target = pad > 0 ? rect.insetBy(dx: -pad, dy: -pad) : rect
    sender.animatesToDestination = true
    sender.enumerateDraggingItems(
      options: [], for: nil, classes: [NSPasteboardItem.self], searchOptions: [:]
    ) { item, index, _ in
      item.draggingFrame = target.offsetBy(dx: CGFloat(index) * 6, dy: CGFloat(index) * 6)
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

#if os(iOS)
  import UIKit

  /// Native UIKit drag host for iOS and iPadOS. Uses `UIDragInteraction` so
  /// `onBegin` and `onEnd(committed)` fire reliably for successful drops,
  /// cancellations, drops outside Haru, and rejected destinations, while the
  /// lifting preview renders the live source view at full size.
  private struct IOSDragSourceHost<Content: View>: UIViewRepresentable {
    let enabled: Bool
    let payload: () -> String
    let onBegin: () -> Void
    let onEnd: (Bool) -> Void
    let content: Content

    final class Coordinator: NSObject, UIDragInteractionDelegate {
      var enabled: Bool
      var payload: () -> String
      var onBegin: () -> Void
      var onEnd: (Bool) -> Void
      var hostingController: UIHostingController<Content>?
      var dragInteraction: UIDragInteraction?
      private var activeTokens: [ObjectIdentifier: UInt64] = [:]

      init(enabled: Bool, payload: @escaping () -> String,
        onBegin: @escaping () -> Void, onEnd: @escaping (Bool) -> Void) {
        self.enabled = enabled
        self.payload = payload
        self.onBegin = onBegin
        self.onEnd = onEnd
      }

      #if TASKS
      func dragInteraction(_ interaction: UIDragInteraction, sessionDidMove session: UIDragSession) {
        if let window = interaction.view?.window {
          DragCard.shared.move(windowPoint: session.location(in: window))
        }
      }
      #endif

      func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
        guard enabled else { return [] }
        let text = payload()
        guard !text.isEmpty else { return [] }
        let coordinator = DragSessionCoordinator.shared
        onBegin()
        #if TASKS
        if let view = interaction.view {
          DragCard.shared.capture(view.bounds, in: view, at: session.location(in: view))
        }
        #endif
        let token = coordinator.session
        activeTokens[ObjectIdentifier(session)] = token
        coordinator.localPayload = text
        coordinator.beginDragging()
        let item = UIDragItem(itemProvider: NSItemProvider(object: text as NSString))
        item.localObject = text
        return [item]
      }

      func dragInteraction(_ interaction: UIDragInteraction,
        previewForLifting item: UIDragItem, session: UIDragSession) -> UITargetedDragPreview? {
        guard let view = interaction.view, view.window != nil,
          view.bounds.width > 1, view.bounds.height > 1 else { return nil }
        #if TASKS
        if DragCard.shared.isLifting {
          let proxy = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
          let config = UIDragPreviewParameters()
          config.backgroundColor = .clear
          config.shadowPath = UIBezierPath()
          return UITargetedDragPreview(view: proxy, parameters: config,
            target: UIDragPreviewTarget(container: view, center: session.location(in: view)))
        }
        #endif
        let parameters = UIDragPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(
          roundedRect: view.bounds,
          cornerRadius: DragDropTuning.previewCornerRadius
        )
        return UITargetedDragPreview(view: view, parameters: parameters)
      }

      func dragInteraction(_ interaction: UIDragInteraction,
        sessionAllowsMoveOperation session: UIDragSession) -> Bool {
        true
      }

      #if TASKS
      func dragInteraction(_ interaction: UIDragInteraction,
        session: UIDragSession, willEndWith operation: UIDropOperation) {
        if DragCard.shared.isLifting && (operation == .cancel || operation == .forbidden) {
          endSession(session, committed: false)
        }
      }
      #endif

      func dragInteraction(_ interaction: UIDragInteraction,
        session: UIDragSession, didEndWith operation: UIDropOperation) {
        endSession(session, committed: operation != .cancel)
      }

      private func endSession(_ session: UIDragSession, committed: Bool) {
        let key = ObjectIdentifier(session)
        guard let token = activeTokens.removeValue(forKey: key) else { return }
        let coordinator = DragSessionCoordinator.shared
        #if TASKS
        DragCard.shared.endSession(token, committed: committed)
        #endif
        guard coordinator.session == token else { return }
        coordinator.localPayload = nil
        onEnd(committed)
      }
    }

    func makeCoordinator() -> Coordinator {
      Coordinator(enabled: enabled, payload: payload, onBegin: onBegin, onEnd: onEnd)
    }

    func makeUIView(context: Context) -> UIView {
      let host = UIHostingController(rootView: content)
      host.view.backgroundColor = .clear
      host.sizingOptions = .intrinsicContentSize
      context.coordinator.hostingController = host
      let interaction = UIDragInteraction(delegate: context.coordinator)
      interaction.isEnabled = enabled
      host.view.addInteraction(interaction)
      context.coordinator.dragInteraction = interaction
      return host.view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
      context.coordinator.enabled = enabled
      context.coordinator.payload = payload
      context.coordinator.onBegin = onBegin
      context.coordinator.onEnd = onEnd
      context.coordinator.hostingController?.rootView = content
      context.coordinator.dragInteraction?.isEnabled = enabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIView, context: Context) -> CGSize? {
      guard let host = context.coordinator.hostingController else { return nil }
      let target = CGSize(
        width: proposal.width ?? UIView.layoutFittingExpandedSize.width,
        height: proposal.height ?? UIView.layoutFittingExpandedSize.height
      )
      return host.sizeThatFits(in: target)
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
  /// - On iOS, uses `UIDragInteraction` so `onBegin` and `onEnd` fire reliably on drop,
  ///   cancel, or rejection with full-size touch-native lift previews.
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
        IOSDragSourceHost(
          enabled: enabled,
          payload: payload,
          onBegin: onBegin,
          onEnd: onEnd,
          content: self
        )
      } else {
        self
      }
    #endif
  }
}

