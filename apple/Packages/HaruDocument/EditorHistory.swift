import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - Typed Semantic Operations

/// Represents a localized, reversible attributed-text replacement.
/// Stores only the removed and inserted fragments — never a full document snapshot.
struct TextReplacementOp {
  let range: NSRange
  let removed: NSAttributedString
  let inserted: NSAttributedString

  var insertedRange: NSRange {
    NSRange(location: range.location, length: inserted.length)
  }

  var estimatedBytes: Int {
    // UTF-16 backing + conservative attribute overhead estimate
    let chars = removed.length + inserted.length
    return 128 + chars * 4
  }

  func mapped(through map: EditorPositionMap) -> TextReplacementOp {
    let newLoc = map.map(range.location)
    return TextReplacementOp(
      range: NSRange(location: newLoc, length: range.length),
      removed: removed,
      inserted: inserted
    )
  }

  func collectEmbedIDs(into ids: inout Set<String>) {
    for fragment in [removed, inserted] where fragment.length > 0 {
      fragment.enumerateAttribute(.attachment, in: NSRange(location: 0, length: fragment.length)) { value, _, _ in
        if let embed = value as? HaruEmbedAttachment {
          ids.insert(embed.embedID)
        }
      }
      fragment.enumerateAttribute(RichRun.key("embed"), in: NSRange(location: 0, length: fragment.length)) { value, _, _ in
        if let id = value as? String {
          ids.insert(id)
        }
      }
    }
  }
}

/// Lossless in-place semantic attribute mutation (bold, italic, highlight, strike, underline, code, link).
struct AttributeChangeOp {
  struct Span {
    let range: NSRange
    let value: Any?
  }

  let range: NSRange
  let key: NSAttributedString.Key
  let before: [Span]
  let after: [Span]

  var estimatedBytes: Int {
    128 + (before.count + after.count) * 48
  }

  func mapped(through map: EditorPositionMap) -> AttributeChangeOp {
    let mappedRange = map.map(range)
    return AttributeChangeOp(
      range: mappedRange,
      key: key,
      before: before.map { Span(range: map.map($0.range), value: $0.value) },
      after: after.map { Span(range: map.map($0.range), value: $0.value) }
    )
  }
}

/// Semantic table edit referencing table identity + immutable payloads,
/// never a live `HaruTableAttachment` or `HaruTableView` instance.
struct TableHistoryChange: Equatable, Sendable {
  let tableID: UUID
  let offset: Int
  let before: HaruTableBlock
  let after: HaruTableBlock

  var estimatedBytes: Int {
    let cells = before.totalRowCount * before.columnCount + after.totalRowCount * after.columnCount
    return 256 + cells * 32
  }

  func mapped(through map: EditorPositionMap) -> TableHistoryChange {
    TableHistoryChange(
      tableID: tableID,
      offset: map.map(offset),
      before: before,
      after: after
    )
  }
}

/// Semantic attachment resize change recorded once on gesture completion.
/// Stores the user-visible display fraction (relative to the container width),
/// never pixels, decoded bitmaps, or a live attachment object.
struct AttachmentResizeChange: Equatable, Sendable {
  let attachmentID: String
  let offset: Int
  let previousFraction: Double
  let updatedFraction: Double

  var estimatedBytes: Int { 128 }

  func mapped(through map: EditorPositionMap) -> AttachmentResizeChange {
    AttachmentResizeChange(
      attachmentID: attachmentID,
      offset: map.map(offset),
      previousFraction: previousFraction,
      updatedFraction: updatedFraction
    )
  }
}

enum EditorOperation {
  case replaceText(TextReplacementOp)
  case setAttributes(AttributeChangeOp)
  case updateTable(TableHistoryChange)
  case resizeAttachment(AttachmentResizeChange)
  case batch([EditorOperation])

  var estimatedBytes: Int {
    switch self {
    case .replaceText(let op): return op.estimatedBytes
    case .setAttributes(let op): return op.estimatedBytes
    case .updateTable(let op): return op.estimatedBytes
    case .resizeAttachment(let op): return op.estimatedBytes
    case .batch(let ops): return 64 + ops.reduce(0) { $0 + $1.estimatedBytes }
    }
  }

  func mapped(through map: EditorPositionMap) -> EditorOperation {
    switch self {
    case .replaceText(let op): return .replaceText(op.mapped(through: map))
    case .setAttributes(let op): return .setAttributes(op.mapped(through: map))
    case .updateTable(let op): return .updateTable(op.mapped(through: map))
    case .resizeAttachment(let op): return .resizeAttachment(op.mapped(through: map))
    case .batch(let ops): return .batch(ops.map { $0.mapped(through: map) })
    }
  }

  func collectEmbedIDs(into ids: inout Set<String>) {
    switch self {
    case .replaceText(let op):
      op.collectEmbedIDs(into: &ids)
    case .resizeAttachment(let op):
      ids.insert(op.attachmentID)
    case .batch(let ops):
      for op in ops { op.collectEmbedIDs(into: &ids) }
    case .setAttributes, .updateTable:
      break
    }
  }

  /// True when the external replacement overlaps text this operation owns, so
  /// mapping it forward would corrupt the stored range.
  func conflicts(with map: EditorPositionMap) -> Bool {
    let removed = map.removed
    let insertedPoint = map.inserted.location
    func conflicts(_ range: NSRange) -> Bool {
      if removed.length > 0 {
        return NSIntersectionRange(range, removed).length > 0
      }
      return range.length > 0 && insertedPoint > range.location && insertedPoint < NSMaxRange(range)
    }
    switch self {
    case .replaceText(let op):
      return conflicts(op.range) || conflicts(op.insertedRange)
    case .setAttributes(let op):
      return conflicts(op.range)
    case .updateTable(let change):
      return conflicts(NSRange(location: change.offset, length: 1))
    case .resizeAttachment(let change):
      return conflicts(NSRange(location: change.offset, length: 1))
    case .batch(let ops):
      return ops.contains { $0.conflicts(with: map) }
    }
  }
}

// MARK: - History Event & Policy

struct HistoryRecord {
  let documentID: UUID
  let origin: EditOrigin
  let intent: EditIntent
  let policy: HistoryPolicy
  let timestamp: ContinuousClock.Instant
  let operation: EditorOperation
  let selectionBefore: SelectionBookmark
  let selectionAfter: SelectionBookmark
  /// Optional locality metadata for coalescing checks.
  let editStart: Int?
  let removedLength: Int
  let insertedLength: Int

  init(
    documentID: UUID,
    origin: EditOrigin,
    intent: EditIntent,
    policy: HistoryPolicy,
    timestamp: ContinuousClock.Instant,
    operation: EditorOperation,
    selectionBefore: SelectionBookmark,
    selectionAfter: SelectionBookmark,
    editStart: Int? = nil,
    removedLength: Int = 0,
    insertedLength: Int = 0
  ) {
    self.documentID = documentID
    self.origin = origin
    self.intent = intent
    self.policy = policy
    self.timestamp = timestamp
    self.operation = operation
    self.selectionBefore = selectionBefore
    self.selectionAfter = selectionAfter
    if let editStart {
      self.editStart = editStart
      self.removedLength = removedLength
      self.insertedLength = insertedLength
    } else if case .replaceText(let rep) = operation {
      self.editStart = rep.range.location
      self.removedLength = rep.removed.length
      self.insertedLength = rep.inserted.length
    } else {
      self.editStart = nil
      self.removedLength = 0
      self.insertedLength = 0
    }
  }
}

struct HistoryEvent {
  let id: UUID
  let documentID: UUID
  let origin: EditOrigin
  let intent: EditIntent
  var operations: [EditorOperation]
  var selectionBefore: SelectionBookmark
  var selectionAfter: SelectionBookmark
  let createdAt: ContinuousClock.Instant
  var lastEditTime: ContinuousClock.Instant
  var lastEditStart: Int?
  var lastInsertedEnd: Int?
  var hasSelectionBoundary: Bool = false
  var isClosed: Bool = false
  var estimatedBytes: Int

  init(from record: HistoryRecord) {
    self.id = UUID()
    self.documentID = record.documentID
    self.origin = record.origin
    self.intent = record.intent
    self.operations = [record.operation]
    self.selectionBefore = record.selectionBefore
    self.selectionAfter = record.selectionAfter
    self.createdAt = record.timestamp
    self.lastEditTime = record.timestamp
    self.lastEditStart = record.editStart
    self.lastInsertedEnd = record.editStart.map { $0 + record.insertedLength }
    self.isClosed = record.policy == .isolate || !record.intent.isCoalescable
    self.estimatedBytes = 256 + record.operation.estimatedBytes
  }

  /// Checks strict edit locality so edits at different paragraphs or non-adjacent
  /// positions never merge even when milliseconds apart.
  func isAdjacent(to incoming: HistoryRecord) -> Bool {
    guard let incomingStart = incoming.editStart,
      let prevStart = lastEditStart,
      let prevEnd = lastInsertedEnd
    else { return false }

    switch incoming.intent {
    case .typing, .composition:
      // Adjacent pure insertion directly at the previous insertion end.
      return incoming.removedLength == 0 && incoming.insertedLength > 0 && incomingStart == prevEnd
    case .deleteBackward:
      // Contiguous backward deletion immediately before the previous deletion point.
      return incoming.insertedLength == 0 && incoming.removedLength > 0
        && (incomingStart + incoming.removedLength) == prevStart
    case .deleteForward:
      // Contiguous forward deletion at the exact same offset.
      return incoming.insertedLength == 0 && incoming.removedLength > 0
        && incomingStart == prevStart
    default:
      return false
    }
  }

  mutating func append(_ record: HistoryRecord) {
    operations.append(record.operation)
    selectionAfter = record.selectionAfter
    lastEditTime = record.timestamp
    lastEditStart = record.editStart
    lastInsertedEnd = record.editStart.map { $0 + record.insertedLength }
    estimatedBytes += record.operation.estimatedBytes
    if record.policy == .isolate {
      isClosed = true
    }
  }

  mutating func map(through map: EditorPositionMap) {
    operations = operations.map { $0.mapped(through: map) }
    selectionBefore = selectionBefore.mapped(through: map)
    selectionAfter = selectionAfter.mapped(through: map)
    if let s = lastEditStart { lastEditStart = map.map(s) }
    if let e = lastInsertedEnd { lastInsertedEnd = map.map(e) }
  }
}

struct EditorHistoryPolicy: Equatable, Sendable {
  var groupingInterval: Duration = .milliseconds(500)
  var maxDepth: Int = 100
  var maxMemoryBytes: Int = 32 * 1024 * 1024

  func shouldMerge(previous: HistoryEvent, incoming: HistoryRecord) -> Bool {
    if incoming.policy == .appendToCurrent {
      return previous.documentID == incoming.documentID && !previous.isClosed
    }
    guard incoming.policy == .coalesce else { return false }
    guard incoming.intent.isCoalescable else { return false }
    guard previous.documentID == incoming.documentID else { return false }
    guard previous.intent == incoming.intent else { return false }
    guard !previous.isClosed && !previous.hasSelectionBoundary else { return false }
    guard incoming.timestamp - previous.lastEditTime <= groupingInterval else { return false }
    return previous.isAdjacent(to: incoming)
  }
}

// MARK: - Authoritative Editor History

/// Single authoritative undo/redo stack for an active editing session.
/// Shared across macOS (`ListTextView`) and iOS (`MobileWriting`).
@MainActor final class EditorHistory {
  var policy: EditorHistoryPolicy
  private(set) var documentID: UUID
  private(set) var undoStack: [HistoryEvent] = []
  private(set) var redoStack: [HistoryEvent] = []
  private(set) var isReplaying: Bool = false
  private(set) var totalMemoryBytes: Int = 0
  private var explicitGroupDepth: Int = 0
  private var explicitGroupHasEvent: Bool = false

  /// Injectable monotonic clock for deterministic testing of grouping intervals.
  var clockNow: () -> ContinuousClock.Instant = { ContinuousClock.now }

  init(documentID: UUID = UUID(), policy: EditorHistoryPolicy = EditorHistoryPolicy()) {
    self.documentID = documentID
    self.policy = policy
  }

  /// Explicitly opens a compound history group (e.g. `group_start()`).
  /// All edits recorded before the matching `endExplicitGroup()` merge into one atomic event.
  func beginExplicitGroup() {
    if explicitGroupDepth == 0 {
      closeGroup()
      explicitGroupHasEvent = false
    }
    explicitGroupDepth += 1
  }

  /// Closes the innermost explicit compound history group.
  func endExplicitGroup() {
    guard explicitGroupDepth > 0 else { return }
    explicitGroupDepth -= 1
    if explicitGroupDepth == 0 {
      if explicitGroupHasEvent { closeGroup() }
      explicitGroupHasEvent = false
    }
  }

  var canUndo: Bool { !undoStack.isEmpty }
  var canRedo: Bool { !redoStack.isEmpty }
  var undoDepth: Int { undoStack.count }
  var redoDepth: Int { redoStack.count }

  /// All embed/attachment IDs referenced by live undo or redo history so
  /// garbage collection does not purge assets that can still be restored.
  var referencedEmbedIDs: Set<String> {
    var ids = Set<String>()
    for event in undoStack {
      for op in event.operations { op.collectEmbedIDs(into: &ids) }
    }
    for event in redoStack {
      for op in event.operations { op.collectEmbedIDs(into: &ids) }
    }
    return ids
  }

  /// Records a committed semantic edit. Returns `true` if added/merged into undo history.
  @discardableResult
  func record(
    origin: EditOrigin,
    intent: EditIntent,
    policy editPolicy: HistoryPolicy,
    operation: EditorOperation,
    selectionBefore: SelectionBookmark,
    selectionAfter: SelectionBookmark,
    timestamp: ContinuousClock.Instant? = nil
  ) -> Bool {
    guard !isReplaying, editPolicy != .exclude else { return false }
    let now = timestamp ?? clockNow()
    let record = HistoryRecord(
      documentID: documentID,
      origin: origin,
      intent: intent,
      policy: editPolicy,
      timestamp: now,
      operation: operation,
      selectionBefore: selectionBefore,
      selectionAfter: selectionAfter
    )

    // Any new undoable local edit invalidates the redo stack.
    if !redoStack.isEmpty {
      for dropped in redoStack { totalMemoryBytes = max(0, totalMemoryBytes - dropped.estimatedBytes) }
      redoStack.removeAll(keepingCapacity: true)
    }

    if explicitGroupDepth > 0 {
      if explicitGroupHasEvent, !undoStack.isEmpty {
        let beforeBytes = undoStack[undoStack.count - 1].estimatedBytes
        undoStack[undoStack.count - 1].append(record)
        // Keep the group open until `endExplicitGroup()` is called.
        undoStack[undoStack.count - 1].isClosed = false
        totalMemoryBytes += undoStack[undoStack.count - 1].estimatedBytes - beforeBytes
      } else {
        var event = HistoryEvent(from: record)
        event.isClosed = false
        undoStack.append(event)
        totalMemoryBytes += event.estimatedBytes
        explicitGroupHasEvent = true
      }
    } else if !undoStack.isEmpty, policy.shouldMerge(previous: undoStack[undoStack.count - 1], incoming: record) {
      let beforeBytes = undoStack[undoStack.count - 1].estimatedBytes
      undoStack[undoStack.count - 1].append(record)
      totalMemoryBytes += undoStack[undoStack.count - 1].estimatedBytes - beforeBytes
    } else {
      let event = HistoryEvent(from: record)
      undoStack.append(event)
      totalMemoryBytes += event.estimatedBytes
    }

    enforceLimits()
    return true
  }

  /// Marks an explicit selection movement boundary (arrow key, mouse click) without
  /// creating an undo event. Prevents subsequent typing from merging into the prior group.
  func noteSelectionBoundary() {
    guard !isReplaying, !undoStack.isEmpty else { return }
    undoStack[undoStack.count - 1].hasSelectionBoundary = true
  }

  /// Explicitly closes the active history group (equivalent to ProseMirror `closeHistory()`).
  func closeGroup() {
    guard !undoStack.isEmpty else { return }
    undoStack[undoStack.count - 1].isClosed = true
  }

  /// Performs one atomic undo event. Calls `apply` with the event; moves the event
  /// to `redoStack` only if `apply` succeeds.
  @discardableResult
  func performUndo(_ apply: (HistoryEvent) -> Bool) -> HistoryEvent? {
    guard !isReplaying, let event = undoStack.last else { return nil }
    guard event.documentID == documentID else {
      // Never replay another document's history event.
      clear()
      return nil
    }
    isReplaying = true
    defer { isReplaying = false }
    guard apply(event) else { return nil }
    _ = undoStack.popLast()
    var closed = event
    closed.isClosed = true
    redoStack.append(closed)
    return closed
  }

  /// Performs one atomic redo event. Calls `apply` with the event; moves the event
  /// back to `undoStack` only if `apply` succeeds.
  @discardableResult
  func performRedo(_ apply: (HistoryEvent) -> Bool) -> HistoryEvent? {
    guard !isReplaying, let event = redoStack.last else { return nil }
    guard event.documentID == documentID else {
      clear()
      return nil
    }
    isReplaying = true
    defer { isReplaying = false }
    guard apply(event) else { return nil }
    _ = redoStack.popLast()
    var closed = event
    closed.isClosed = true
    undoStack.append(closed)
    return closed
  }

  /// Maps existing undo and redo ranges/selection bookmarks across an incoming
  /// external/remote edit on the same document so remote sync preserves local
  /// undo continuity. Events whose operations overlap the external replacement
  /// are dropped rather than replayed at a corrupted range.
  func mapThroughExternalEdit(_ map: EditorPositionMap) {
    closeGroup()
    var keptUndo: [HistoryEvent] = []
    for var event in undoStack {
      if event.operations.contains(where: { $0.conflicts(with: map) }) {
        totalMemoryBytes = max(0, totalMemoryBytes - event.estimatedBytes)
      } else {
        event.map(through: map)
        keptUndo.append(event)
      }
    }
    undoStack = keptUndo
    var keptRedo: [HistoryEvent] = []
    for var event in redoStack {
      if event.operations.contains(where: { $0.conflicts(with: map) }) {
        totalMemoryBytes = max(0, totalMemoryBytes - event.estimatedBytes)
      } else {
        event.map(through: map)
        keptRedo.append(event)
      }
    }
    redoStack = keptRedo
  }

  /// Resets history when switching to a different document or performing a full reset.
  func reset(documentID newDocumentID: UUID? = nil) {
    if let newDocumentID {
      documentID = newDocumentID
    }
    clear()
  }

  func clear() {
    undoStack.removeAll(keepingCapacity: false)
    redoStack.removeAll(keepingCapacity: false)
    totalMemoryBytes = 0
    explicitGroupDepth = 0
    explicitGroupHasEvent = false
  }

  private func enforceLimits() {
    while undoStack.count > policy.maxDepth {
      let dropped = undoStack.removeFirst()
      totalMemoryBytes = max(0, totalMemoryBytes - dropped.estimatedBytes)
    }
    while undoStack.count > 1 && totalMemoryBytes > policy.maxMemoryBytes {
      let dropped = undoStack.removeFirst()
      totalMemoryBytes = max(0, totalMemoryBytes - dropped.estimatedBytes)
    }
  }
}

// MARK: - Platform UndoManager Bridge

/// Bridges AppKit/UIKit `UndoManager` responder calls, menus, and shortcuts
/// directly into the single authoritative `EditorHistory`, while swallowing
/// native storage undo registrations so competing stacks cannot form.
@MainActor final class EditorUndoManagerBridge: UndoManager {
  weak var history: EditorHistory?
  var onUndo: (() -> Void)?
  var onRedo: (() -> Void)?
  private(set) var replayingUndo = false
  private(set) var replayingRedo = false

  override var canUndo: Bool { history?.canUndo ?? false }
  override var canRedo: Bool { history?.canRedo ?? false }
  override var isUndoing: Bool { replayingUndo }
  override var isRedoing: Bool { replayingRedo }

  override func undo() {
    guard canUndo, !replayingUndo, !replayingRedo else { return }
    replayingUndo = true
    defer { replayingUndo = false }
    onUndo?()
  }

  override func undoNestedGroup() {
    undo()
  }

  override func redo() {
    guard canRedo, !replayingUndo, !replayingRedo else { return }
    replayingRedo = true
    defer { replayingRedo = false }
    onRedo?()
  }

  // Grouping is owned by `EditorHistory`, never by `NSUndoManager`'s
  // per-event automatic grouping. Forwarding `beginUndoGrouping` here would
  // turn every typing event into an isolated undo step.

  override func removeAllActions() {
    history?.clear()
  }

  override func removeAllActions(withTarget target: Any) {
    history?.clear()
  }

  // Intentionally swallow platform-level undo registrations so NSTextView /
  // UITextView never build a competing native undo stack.
  override func registerUndo(withTarget target: Any, selector: Selector, object anObject: Any?) {}
  override func prepare(withInvocationTarget target: Any) -> Any {
    NoOpUndoInvocationTarget.shared
  }
}

private final class NoOpUndoInvocationTarget: NSObject {
  static let shared = NoOpUndoInvocationTarget()
}
