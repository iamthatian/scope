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
  var identityChange: SemanticBlocks.IdentityChange? = nil

  var insertedRange: NSRange {
    NSRange(location: range.location, length: inserted.length)
  }

  var estimatedBytes: Int {
    // UTF-16 backing + conservative attribute overhead estimate
    let chars = removed.length + inserted.length
    return 128 + chars * 4
  }

  func mapped(through map: EditorPositionMap) -> TextReplacementOp {
    let newLoc = map.map(range.location, followInsertion: true)
    return TextReplacementOp(
      range: NSRange(location: newLoc, length: range.length),
      removed: removed,
      inserted: inserted, identityChange: identityChange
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

/// The enclosing event supplies the document ID. Without a verified native
/// projection an occurrence can only follow its original attachment.
enum AttachmentOccurrence: Equatable, Sendable {
  case object(String)
  case native(UUID)
}

/// Semantic table edit referencing table identity + immutable payloads,
/// never a live `HaruTableAttachment` or `HaruTableView` instance.
struct TableHistoryChange: Equatable, Sendable {
  let occurrence: AttachmentOccurrence
  let offset: Int
  let before: HaruTableBlock
  let after: HaruTableBlock

  var estimatedBytes: Int {
    let cells = before.totalRowCount * before.columnCount + after.totalRowCount * after.columnCount
    return 256 + cells * 32
  }

  func mapped(through map: EditorPositionMap) -> TableHistoryChange {
    TableHistoryChange(
      occurrence: occurrence,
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
  let occurrence: AttachmentOccurrence
  let attachmentID: String
  let kind: String
  let mediaKey: String
  let offset: Int
  let previousFraction: Double
  let updatedFraction: Double

  var estimatedBytes: Int { 128 }

  func mapped(through map: EditorPositionMap) -> AttachmentResizeChange {
    AttachmentResizeChange(
      occurrence: occurrence,
      attachmentID: attachmentID,
      kind: kind,
      mediaKey: mediaKey,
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

/// Resolve the entire group before touching TextKit. The scratch string shares
/// providers with storage, so stage their mutable values separately.
@MainActor enum ReplayStep {
  case replaceText(NSRange, NSAttributedString, SemanticBlocks.IdentityChange?)
  case setAttributes(AttributeChangeOp, [AttributeChangeOp.Span])
  case resize(HaruEmbedAttachment, Int, Double)
  #if os(macOS)
    case table(HaruTableAttachment, Int, HaruTableBlock)
  #endif

  static func prepare(_ event: HistoryEvent, undo: Bool, in storage: NSTextStorage,
    projection: EditorProjection
  ) -> [Self]? {
    guard projection.recordID == nil || projection.recordID == event.documentID else { return nil }
    var steps: [Self] = []
    var scratch: NSMutableAttributedString?
    var length = HaruBlockSentinel.logicalLength(of: storage)
    var fractions: [ObjectIdentifier: Double] = [:]
    #if os(macOS)
      var tables: [ObjectIdentifier: HaruTableBlock] = [:]
    #endif

    func valid(_ range: NSRange) -> Bool {
      range.location >= 0 && range.location <= length && range.length >= 0 && range.length <= length - range.location
    }

    func unique<T>(_ match: (Any?) -> T?) -> (T, Int)? {
      let text: NSAttributedString = scratch ?? storage
      var found: (T, Int)?
      text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: length)) { value, range, stop in
        guard let target = match(value) else { return }
        guard found == nil, range.length == 1,
          (text.string as NSString).character(at: range.location) == 0xFFFC
        else {
          found = nil
          stop.pointee = true
          return
        }
        found = (target, range.location)
      }
      return found
    }

    func needsTargets(_ op: EditorOperation) -> Bool {
      switch op {
      case .batch(let ops): return ops.contains(where: needsTargets)
      case .resizeAttachment, .updateTable: return true
      case .replaceText, .setAttributes: return false
      }
    }
    // Replay can reach a remounted responder whose text has changed without
    // changing length. Check exact UTF-16 content before mutating any range.
    // For grouped typing, expand only the edited window. Outside that window
    // the prefix is untouched and the suffix has moved by the cumulative delta.
    let originalLength = length
    var windowStart: Int?
    let window = NSMutableString(capacity: 0)
    func stageText(_ range: NSRange, expected: NSAttributedString, replacement: NSAttributedString) -> Bool {
      let original = storage.mutableString
      if event.operations.count == 1, case .replaceText = event.operations.first {
        return original.compare(expected.string, options: .literal, range: range) == .orderedSame
      }
      var start = windowStart ?? range.location
      if range.location < start {
        window.insert(original.substring(with: NSRange(location: range.location, length: start - range.location)), at: 0)
        start = range.location
      }
      windowStart = start
      let end = start + window.length
      if NSMaxRange(range) > end {
        let suffix = NSRange(location: end + (originalLength - length), length: NSMaxRange(range) - end)
        window.append(original.substring(with: suffix))
      }
      let local = NSRange(location: range.location - start, length: range.length)
      guard window.compare(expected.string, options: .literal, range: local) == .orderedSame else { return false }
      window.replaceCharacters(in: local, with: replacement.string)
      return true
    }
    let trackTargets = event.operations.contains(where: needsTargets)
    if trackTargets && !projection.canResolveOccurrences { return nil }
    func visit(_ operations: [EditorOperation]) -> Bool {
      let ordered = undo ? Array(operations.reversed()) : operations
      for operation in ordered {
        switch operation {
        case .batch(let nested):
          guard visit(nested) else { return false }
        case .replaceText(let op):
          let range = undo ? op.insertedRange : op.range
          let replacement = undo ? op.removed : op.inserted
          let expected = undo ? op.inserted : op.removed
          guard valid(range), expected.length == range.length,
            stageText(range, expected: expected, replacement: replacement) else { return false }
          if trackTargets {
            if scratch == nil { scratch = NSMutableAttributedString(attributedString: storage) }
            scratch?.replaceCharacters(in: range, with: replacement)
          }
          length += replacement.length - range.length
          steps.append(.replaceText(range, replacement, undo ? op.identityChange?.inverse : op.identityChange))
        case .setAttributes(let op):
          let spans = undo ? op.before : op.after
          guard valid(op.range), spans.allSatisfy({ valid($0.range) }),
            op.key != .attachment, op.key != RichRun.key("payload"), op.key != RichRun.key("tableHeader")
          else { return false }
          steps.append(.setAttributes(op, spans))
        case .resizeAttachment(let change):
          guard let (embed, offset) = unique({ value -> HaruEmbedAttachment? in
            guard let embed = value as? HaruEmbedAttachment,
              projection.matches(change.occurrence, attachment: embed) else { return nil }
            return embed
          }), embed.embedID == change.attachmentID, embed.kindRaw == change.kind, embed.mediaKey == change.mediaKey,
            (0.1...1).contains(change.previousFraction), (0.1...1).contains(change.updatedFraction)
          else { return false }
          let key = ObjectIdentifier(embed)
          let expected = undo ? change.updatedFraction : change.previousFraction
          guard abs((fractions[key] ?? embed.displayFraction) - expected) < 0.000001 else { return false }
          let fraction = undo ? change.previousFraction : change.updatedFraction
          fractions[key] = fraction
          steps.append(.resize(embed, offset, fraction))
        case .updateTable(let change):
          #if os(macOS)
            guard let (attachment, offset) = unique({ value -> HaruTableAttachment? in
              guard let table = value as? HaruTableAttachment,
                projection.matches(change.occurrence, attachment: table) else { return nil }
              return table
            }) else { return false }
            let text: NSAttributedString = scratch ?? storage
            let key = ObjectIdentifier(attachment)
            let expected = undo ? change.after : change.before
            let payload = text.attribute(RichRun.key("payload"), at: offset, effectiveRange: nil)
            guard text.attribute(RichRun.key("tableHeader"), at: offset, effectiveRange: nil) != nil,
              (tables[key] ?? attachment.table) == expected,
              (tables[key] ?? HaruTablePayload.table(in: payload)) == expected
            else { return false }
            let table = undo ? change.before : change.after
            tables[key] = table
            steps.append(.table(attachment, offset, table))
          #else
            // UIKit's payload has no table UUID. An offset cannot establish identity.
            return false
          #endif
        }
      }
      return true
    }
    guard visit(event.operations), !steps.isEmpty else { return nil }
    return steps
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
  var originatingView: UUID?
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

// MARK: - Replica history projection

/// Rust owns ordering and branch invalidation. Only the platform can retain
/// attributed fragments and live attachment references, indexed by event ID.
final class NativeEditorReplica {
  let id = UUID().uuidString
  private lazy var bridge = EditorSession(executor: { haruCommand(input: $0) })
  private var revision: UInt64?
  private var documentRevision: UInt64 = 0

  func openIfNeeded(documentID: UUID, document: [String: Any]?) throws {
    guard revision == nil else { return }
    let initial: [String: Any]
    if let document { initial = document }
    else {
      // Untitled, empty and source editors do not yet have semantic blocks.
      let block: [String: Any] = ["id": documentID.uuidString, "kind": "paragraph",
        "text": "", "marks": [], "objects": []]
      guard let empty = try bridge.callRust(op: "migrateV2", payload: ["blocks": [block]])["doc"] as? [String: Any]
      else { throw CocoaError(.coderReadCorrupt) }
      initial = empty
    }
    let response = try bridge.callRust(op: "sessionOpen", payload: [
      "sessionId": id, "documentId": documentID.uuidString, "doc": initial,
      "peerId": UInt64.random(in: 1...UInt64(Int64.max))
    ])
    guard let value = response["revision"] as? NSNumber else { throw CocoaError(.coderReadCorrupt) }
    revision = value.uint64Value
  }

  func dispatch(documentID: UUID, source: [String: Any], transaction: [String: Any],
                needsInput: Bool) throws -> [String: Any] {
    try dispatch(documentID: documentID, source: source, operation: "sessionDispatch",
      fields: ["tx": transaction], needsInput: needsInput)
  }

  func dispatch(documentID: UUID, source: [String: Any], operation: String,
                fields: [String: Any], needsInput: Bool) throws -> [String: Any] {
    let wasOpen = revision != nil
    try openIfNeeded(documentID: documentID, document: source)
    guard let revision, revision < UInt64.max else { throw CocoaError(.coderInvalidValue) }
    var payload: [String: Any] = [
      "sessionId": id, "expectedRevision": revision,
      "operationId": UUID().uuidString, "expectedDocumentRevision": documentRevision
    ]
    payload.merge(fields) { current, _ in current }
    if wasOpen && needsInput { payload["input"] = source }
    let response = try bridge.callRust(op: operation, payload: payload)
    guard let next = response["sessionRevision"] as? NSNumber, next.uint64Value == revision + 1,
      let committed = response["revision"] as? NSNumber
    else { throw CocoaError(.coderReadCorrupt) }
    self.revision = next.uint64Value
    documentRevision = committed.uint64Value
    return response
  }

  func request(_ operation: String, _ fields: [String: Any] = [:]) throws -> ([UUID], [UUID]) {
    var input = fields
    input["sessionId"] = id
    guard let revision else { throw CocoaError(.coderInvalidValue) }
    input["baseRevision"] = revision
    input["expectedRevision"] = revision
    let response = try bridge.callRust(op: operation, payload: input)
    guard let nextRevision = response["revision"] as? NSNumber else { throw CocoaError(.coderReadCorrupt) }
    self.revision = nextRevision.uint64Value
    func identifiers(_ name: String) throws -> [UUID] {
      guard let raw = response[name] as? [String] else { throw CocoaError(.coderReadCorrupt) }
      return try raw.map {
        guard let id = UUID(uuidString: $0) else { throw CocoaError(.coderReadCorrupt) }
        return id
      }
    }
    return (try identifiers("undo"), Array(try identifiers("redo").reversed()))
  }

  deinit {
    if revision != nil { _ = try? bridge.callRust(op: "sessionClose", payload: ["sessionId": id]) }
  }
}

@MainActor final class EditorHistory {
  var policy: EditorHistoryPolicy
  /// One Rust session per live document. Responders and composition remain
  /// view-local, and mounting another responder cannot reset the ledger.
  final class Ledger {
    fileprivate let replica: NativeEditorReplica
    init(replica: NativeEditorReplica = NativeEditorReplica()) { self.replica = replica }
    fileprivate var payloads: [UUID: HistoryEvent] = [:]
    fileprivate var order: ([UUID], [UUID]) = ([], [])
    fileprivate var replaying = false
    fileprivate var bytes = 0
    fileprivate var failure: Error?
    var projectedBody: String?
    fileprivate let endpoints = NSMapTable<NSUUID, EditorHistory>.strongToWeakObjects()
  }
  private let local = Ledger()
  private var localDocumentID: UUID
  private let viewID = UUID()
  /// Return nil when detached. A mounted editor can refuse replay during IME.
  var replayInView: ((HistoryEvent, Bool) -> Bool?)?
  weak var projection: EditorProjection?
  var documentID: UUID { projection?.recordID ?? localDocumentID }
  private var ledger: Ledger { projection?.sharedLedger ?? local }
  private var payloads: [UUID: HistoryEvent] {
    get { ledger.payloads }
    _modify { yield &ledger.payloads }
  }
  private var order: ([UUID], [UUID]) {
    get { ledger.order }
    set { ledger.order = newValue }
  }
  var lastFailure: Error? { ledger.failure }
  func originatedHere(_ event: HistoryEvent) -> Bool { event.originatingView == viewID }
  func detachResponder() {
    ledger.endpoints.removeObject(forKey: viewID as NSUUID)
  }

  var undoStack: [HistoryEvent] { order.0.compactMap { payloads[$0] } }
  var redoStack: [HistoryEvent] { order.1.compactMap { payloads[$0] } }

  @discardableResult private func commit(_ op: String, _ fields: [String: Any],
    on owner: Ledger? = nil) -> Bool {
    let ledger = owner ?? self.ledger
    do {
      let replica = ledger.replica
      try replica.openIfNeeded(documentID: documentID, document: projection?.session.documentJSON)
      let result = try replica.request(op, fields)
      if op == "historyPrepare" {
        guard ledger.order == result else { throw CocoaError(.coderReadCorrupt) }
        ledger.failure = nil
        return true
      }
      let live = Set(result.0 + result.1)
      guard live.count == result.0.count + result.1.count,
        live.allSatisfy({ ledger.payloads[$0] != nil }) else { throw CocoaError(.coderReadCorrupt) }
      ledger.order = result
      for id in Array(ledger.payloads.keys) where !live.contains(id) { ledger.payloads[id] = nil }
      ledger.failure = nil
      ledger.bytes = ledger.payloads.values.reduce(0) { $0 + $1.estimatedBytes }
      return true
    } catch {
      // Preserve the last acknowledged projection for recovery. Never replay
      // an unacknowledged event as if the Rust session had accepted it.
      ledger.failure = error
      NSLog("Editor history request %@ failed: %@", op, error.localizedDescription)
      return false
    }
  }
  var isReplaying: Bool { ledger.replaying }
  var totalMemoryBytes: Int { ledger.bytes }
  private var explicitGroupDepth: Int = 0
  private var explicitGroupHasEvent: Bool = false

  /// Injectable monotonic clock for deterministic testing of grouping intervals.
  var clockNow: () -> ContinuousClock.Instant = { ContinuousClock.now }

  init(documentID: UUID = UUID(), policy: EditorHistoryPolicy = EditorHistoryPolicy()) {
    self.localDocumentID = documentID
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

  var canUndo: Bool { !order.0.isEmpty }
  var canRedo: Bool { !order.1.isEmpty }
  var undoDepth: Int { order.0.count }
  var redoDepth: Int { order.1.count }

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

    let previous = order.0.last.flatMap { payloads[$0] }
    let merge = previous.map {
      originatedHere($0) && (explicitGroupDepth > 0 ? explicitGroupHasEvent : policy.shouldMerge(previous: $0, incoming: record))
    } ?? false
    var event = HistoryEvent(from: record)
    if merge, let previous {
      event = previous
      event.append(record)
    }
    if explicitGroupDepth > 0 { event.isClosed = false }
    ledger.endpoints.setObject(self, forKey: viewID as NSUUID)
    event.originatingView = viewID
    payloads[event.id] = event
    guard commit("historyRecord", ["txId": event.id.uuidString, "merge": merge]),
      order.0.last == event.id else {
      payloads[event.id] = merge ? previous : nil
      return false
    }
    if explicitGroupDepth > 0 { explicitGroupHasEvent = true }
    enforceLimits()
    return true
  }

  func noteSelectionBoundary() {
    guard !isReplaying, let id = order.0.last else { return }
    payloads[id]?.hasSelectionBoundary = true
  }

  func closeGroup() {
    guard let id = order.0.last else { return }
    payloads[id]?.isClosed = true
  }

  @discardableResult
  func performUndo(_ apply: (HistoryEvent) -> Bool) -> HistoryEvent? {
    replay(undo: true, apply)
  }

  @discardableResult
  func performRedo(_ apply: (HistoryEvent) -> Bool) -> HistoryEvent? {
    replay(undo: false, apply)
  }

  private func replay(undo: Bool, _ apply: (HistoryEvent) -> Bool) -> HistoryEvent? {
    guard !isReplaying, let id = (undo ? order.0 : order.1).last,
      var event = payloads[id] else { return nil }
    guard event.documentID == documentID else { clear(); return nil }
    let owner = ledger
    owner.replaying = true
    defer { owner.replaying = false }
    // Reserve without moving the ID. A responder can refuse before applying
    // the inverse, and a synchronous publication can rebind this view.
    let token = UUID().uuidString
    guard commit("historyPrepare", ["token": token, "txId": id.uuidString, "undo": undo],
      on: owner) else {
      // A malformed response may have arrived after Rust reserved the ID.
      // Only this attempt's token can release it. Keep the original error.
      _ = try? owner.replica.request("historyFinish", ["token": token, "applied": false])
      return nil
    }
    let endpoint = event.originatingView.flatMap { owner.endpoints.object(forKey: $0 as NSUUID) }
    let routed: Bool?
    if let endpoint, endpoint !== self, endpoint.ledger === owner {
      routed = endpoint.replayInView?(event, undo)
    } else {
      routed = nil
    }
    let applied = routed ?? apply(event)
    guard commit("historyFinish", ["token": token, "applied": applied], on: owner),
      applied else { return nil }
    event.isClosed = true
    owner.payloads[id] = event
    return event
  }

  /// A second view may still display an older snapshot after another view
  /// advanced the shared history. Always map from the ledger's coordinates.
  func projectHistory(from current: String, to body: String) {
    let shared = projection?.sharedLedger
    let before = shared?.projectedBody ?? current
    if canUndo || canRedo {
      for map in Writing.positionMaps(from: before, to: body) {
        mapThroughExternalEdit(map)
      }
    }
    shared?.projectedBody = body
  }

  /// Maps existing undo and redo ranges/selection bookmarks across an incoming
  /// external/remote edit on the same document so remote sync preserves local
  /// undo continuity. Events whose operations overlap the external replacement
  /// are dropped rather than replayed at a corrupted range.
  func mapThroughExternalEdit(_ map: EditorPositionMap) {
    closeGroup()
    var dropped: [String] = []
    for (id, event) in payloads {
      if event.operations.contains(where: { $0.conflicts(with: map) }) {
        dropped.append(id.uuidString)
      } else {
        payloads[id]?.map(through: map)
      }
    }
    if !dropped.isEmpty { commit("historyDrop", ["ids": dropped]) }
  }

  /// Resets history when switching to a different document or performing a full reset.
  func reset(documentID newDocumentID: UUID? = nil) {
    if let newDocumentID {
      localDocumentID = newDocumentID
    }
    if projection?.sharedLedger == nil { clear() }
    explicitGroupDepth = 0
    explicitGroupHasEvent = false
  }

  func clear() {
    if !order.0.isEmpty || !order.1.isEmpty { guard commit("historyClear", [:]) else { return } }
    ledger.failure = nil
    ledger.endpoints.removeAllObjects()
    ledger.projectedBody = nil
    payloads.removeAll()
    order = ([], [])
    ledger.bytes = 0
    explicitGroupDepth = 0
    explicitGroupHasEvent = false
  }

  private func enforceLimits() {
    var bytes = totalMemoryBytes
    var count = order.0.count
    var dropped: [String] = []
    for id in order.0 {
      guard count > max(0, policy.maxDepth) || (count > 1 && bytes > policy.maxMemoryBytes) else { break }
      bytes -= payloads[id]?.estimatedBytes ?? 0
      count -= 1
      dropped.append(id.uuidString)
    }
    if !dropped.isEmpty { commit("historyDrop", ["ids": dropped]) }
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
    // Native registrations are suppressed. Detaching one view cannot clear the document ledger.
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
