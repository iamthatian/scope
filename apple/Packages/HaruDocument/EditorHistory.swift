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
}

/// The enclosing event supplies the document ID. Without a verified native
/// projection an occurrence can only follow its original attachment.
enum AttachmentOccurrence: Codable, Equatable, Sendable {
  case object(String)
  case native(UUID)
}

/// Semantic table edit referencing table identity + immutable payloads,
/// never a live `HaruTableAttachment` or `HaruTableView` instance.
struct TableHistoryChange: Codable, Equatable, Sendable {
  let occurrence: AttachmentOccurrence
  let offset: Int
  let before: HaruTableBlock
  let after: HaruTableBlock

  var estimatedBytes: Int {
    let cells = before.totalRowCount * before.columnCount + after.totalRowCount * after.columnCount
    return 256 + cells * 32
  }
}

/// Semantic attachment resize change recorded once on gesture completion.
/// Stores the user-visible display fraction (relative to the container width),
/// never pixels, decoded bitmaps, or a live attachment object.
struct AttachmentResizeChange: Codable, Equatable, Sendable {
  let occurrence: AttachmentOccurrence
  let attachmentID: String
  let kind: String
  let mediaKey: String
  let offset: Int
  let previousFraction: Double
  let updatedFraction: Double

  var estimatedBytes: Int { 128 }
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

struct HistoryEvent {
  let originatingView: UUID
  let id: UUID
  let documentID: UUID
  let origin: EditOrigin
  let intent: EditIntent
  let operations: [EditorOperation]
  let selectionBefore: SelectionBookmark
  let selectionAfter: SelectionBookmark
}

struct EditorHistoryPolicy: Equatable, Sendable {
  var groupingInterval: Duration = .milliseconds(500)
  var maxDepth: Int = 100
  var maxMemoryBytes: Int = 32 * 1024 * 1024
}

// MARK: - Replica history projection

/// Keep native providers, fonts and other nonportable attribute values alive
/// without retaining any text, ranges, bookmarks or operations in the view.
private final class NativeValues {
  private var values: [UUID: Any] = [:]
  func retain(_ value: Any) -> UUID {
    let id = UUID()
    values[id] = value
    return id
  }
  func resolve(_ id: UUID) throws -> Any {
    guard let value = values[id] else { throw CocoaError(.coderReadCorrupt) }
    return value
  }
  func absorb(_ incoming: NativeValues) {
    for (id, value) in incoming.values { values[id] = value }
  }
}

private enum StoredValue: Codable {
  case string(String)
  case flag(Bool)
  case native(UUID)

  init(_ value: Any, in cache: NativeValues) {
    if let text = value as? String { self = .string(text) }
    else if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
      self = .flag(number.boolValue)
    } else { self = .native(cache.retain(value)) }
  }

  func resolve(in cache: NativeValues) throws -> Any {
    switch self {
    case .string(let text): return text
    case .flag(let value): return value
    case .native(let id): return try cache.resolve(id)
    }
  }
}

private struct StoredFragment: Codable {
  struct Run: Codable {
    let range: NSRange
    let values: [String: StoredValue]
  }
  let text: String
  let runs: [Run]

  init(_ fragment: NSAttributedString, in cache: NativeValues) {
    text = fragment.string
    var result: [Run] = []
    fragment.enumerateAttributes(in: NSRange(location: 0, length: fragment.length)) { attributes, range, _ in
      if !attributes.isEmpty {
        let values = Dictionary(uniqueKeysWithValues: attributes.map { ($0.key.rawValue, StoredValue($0.value, in: cache)) })
        result.append(Run(range: range, values: values))
      }
    }
    runs = result
  }

  func resolve(in cache: NativeValues) throws -> NSAttributedString {
    let fragment = NSMutableAttributedString(string: text)
    for run in runs {
      guard run.range.location >= 0, run.range.length >= 0,
        run.range.location <= fragment.length - run.range.length else { throw CocoaError(.coderReadCorrupt) }
      for (key, value) in run.values {
        fragment.addAttribute(NSAttributedString.Key(key), value: try value.resolve(in: cache), range: run.range)
      }
    }
    return fragment
  }
}

private enum StoredOperation: Codable {
  struct Span: Codable {
    let range: NSRange
    let value: StoredValue?
  }
  case replaceText(range: NSRange, removed: StoredFragment, inserted: StoredFragment, identity: SemanticBlocks.IdentityChange?)
  case setAttributes(range: NSRange, key: String, before: [Span], after: [Span])
  case updateTable(TableHistoryChange)
  case resizeAttachment(AttachmentResizeChange)
  case batch([StoredOperation])

  init(_ op: EditorOperation, in cache: NativeValues) {
    func store(_ span: AttributeChangeOp.Span) -> Span {
      Span(range: span.range, value: span.value.map { StoredValue($0, in: cache) })
    }
    switch op {
    case .replaceText(let text):
      self = .replaceText(range: text.range, removed: StoredFragment(text.removed, in: cache),
        inserted: StoredFragment(text.inserted, in: cache), identity: text.identityChange)
    case .setAttributes(let edit):
      self = .setAttributes(range: edit.range, key: edit.key.rawValue, before: edit.before.map(store), after: edit.after.map(store))
    case .updateTable(let edit): self = .updateTable(edit)
    case .resizeAttachment(let edit): self = .resizeAttachment(edit)
    case .batch(let ops): self = .batch(ops.map { StoredOperation($0, in: cache) })
    }
  }

  func resolve(in cache: NativeValues) throws -> EditorOperation {
    func restore(_ span: Span) throws -> AttributeChangeOp.Span {
      .init(range: span.range, value: try span.value?.resolve(in: cache))
    }
    switch self {
    case .replaceText(let range, let removed, let inserted, let identity):
      return try .replaceText(.init(range: range, removed: removed.resolve(in: cache),
        inserted: inserted.resolve(in: cache), identityChange: identity))
    case .setAttributes(let range, let key, let before, let after):
      return try .setAttributes(.init(range: range, key: NSAttributedString.Key(key),
        before: before.map(restore), after: after.map(restore)))
    case .updateTable(let edit): return .updateTable(edit)
    case .resizeAttachment(let edit): return .resizeAttachment(edit)
    case .batch(let ops): return try .batch(ops.map { try $0.resolve(in: cache) })
    }
  }
}

private struct StoredPayload: Codable {
  let before: SelectionBookmark
  let after: SelectionBookmark
  let operations: [StoredOperation]
}

private struct StoredEvent: Decodable {
  let view: UUID
  let origin: EditOrigin
  let intent: EditIntent
  let payload: StoredPayload

  func resolve(id: UUID, documentID: UUID, in cache: NativeValues) throws -> HistoryEvent {
    try HistoryEvent(originatingView: view, id: id, documentID: documentID, origin: origin, intent: intent,
      operations: payload.operations.map { try $0.resolve(in: cache) },
      selectionBefore: payload.before, selectionAfter: payload.after)
  }
}

private struct NativeRecord: Encodable {
  let view: UUID
  let origin: EditOrigin
  let intent: EditIntent
  let policy: HistoryPolicy
  let group: UUID?
  let time: Int64
  let interval: Int64
  let bytes: Int
  let before: SelectionBookmark
  let after: SelectionBookmark
  let operation: StoredOperation
}

private func historyJSON(_ value: some Encodable) throws -> Any {
  try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
}

final class NativeEditorReplica {
  let id = UUID().uuidString
  private lazy var bridge = EditorSession(executor: { haruCommand(input: $0) })
  private var revision: UInt64?
  private(set) var documentRevision: UInt64 = 0
  private var replayToken: String?
  var isOpen: Bool { revision != nil }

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
                fields: [String: Any], needsInput: Bool, accept: (() -> Bool)? = nil) throws -> [String: Any] {
    let wasOpen = revision != nil
    try openIfNeeded(documentID: documentID, document: source)
    guard let revision, revision < UInt64.max else { throw CocoaError(.coderInvalidValue) }
    var payload: [String: Any] = [
      "sessionId": id, "expectedRevision": revision,
      "operationId": UUID().uuidString, "expectedDocumentRevision": documentRevision
    ]
    payload.merge(fields) { current, _ in current }
    if accept != nil { payload["replayToken"] = replayToken }
    if wasOpen && needsInput { payload["input"] = source }
    var response = try bridge.callRust(op: operation, payload: payload)
    if let accept {
      var finish: [String: Any] = ["sessionId": id, "expectedRevision": revision,
        "expectedDocumentRevision": documentRevision]
      finish["operationId"] = payload["operationId"]
      let accepted = response["operationId"] as? String == payload["operationId"] as? String && accept()
      finish["accepted"] = accepted
      let receipt = try bridge.callRust(op: "sessionFinishPublication", payload: finish)
      guard accepted else { throw CocoaError(.fileWriteUnknown) }
      response.merge(receipt) { _, value in value }
    }
    guard response["operationId"] as? String == payload["operationId"] as? String,
      let next = response["sessionRevision"] as? NSNumber, next.uint64Value == revision + 1,
      let committed = response["revision"] as? NSNumber
    else { throw CocoaError(.coderReadCorrupt) }
    self.revision = next.uint64Value
    documentRevision = committed.uint64Value
    return response
  }

  fileprivate func snapshot() throws -> [String: StoredEvent] {
    guard let revision else { throw CocoaError(.coderInvalidValue) }
    let response = try bridge.callRust(op: "historySnapshot", payload: ["sessionId": id, "expectedRevision": revision])
    guard let events = response["events"] else { throw CocoaError(.coderReadCorrupt) }
    return try JSONDecoder().decode([String: StoredEvent].self, from: JSONSerialization.data(withJSONObject: events))
  }

  fileprivate func request(_ operation: String, _ fields: [String: Any] = [:]) throws -> (([UUID], [UUID]), StoredEvent?) {
    var input = fields
    input["sessionId"] = id
    guard let revision else { throw CocoaError(.coderInvalidValue) }
    input["baseRevision"] = revision
    input["expectedRevision"] = revision
    let response = try bridge.callRust(op: operation, payload: input)
    guard let nextRevision = response["revision"] as? NSNumber else { throw CocoaError(.coderReadCorrupt) }
    self.revision = nextRevision.uint64Value
    if operation == "historyPrepare" { replayToken = fields["token"] as? String }
    if operation == "historyFinish" { replayToken = nil }
    let event = try response["event"].map {
      try JSONDecoder().decode(StoredEvent.self, from: JSONSerialization.data(withJSONObject: $0))
    }
    return (try Self.historyOrder(response), event)
  }

  static func identifiers(_ response: [String: Any], _ name: String) throws -> [UUID] {
    guard let raw = response[name] as? [String] else { throw CocoaError(.coderReadCorrupt) }
    return try raw.map {
      guard let id = UUID(uuidString: $0) else { throw CocoaError(.coderReadCorrupt) }
      return id
    }
  }

  static func historyOrder(_ response: [String: Any]) throws -> ([UUID], [UUID]) {
    (try identifiers(response, "undo"), Array(try identifiers(response, "redo").reversed()))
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
    fileprivate let epoch = ContinuousClock.now
    fileprivate var values: [UUID: NativeValues] = [:]
    fileprivate var sizes: [UUID: Int] = [:]
    fileprivate var embeds: [UUID: Set<String>] = [:]
    fileprivate var order: ([UUID], [UUID]) = ([], [])
    fileprivate func install(_ order: ([UUID], [UUID])) {
      let live = Set(order.0 + order.1)
      self.order = order
      for id in Array(sizes.keys) where !live.contains(id) {
        values[id] = nil
        sizes[id] = nil
        embeds[id] = nil
      }
      failure = nil
    }
    fileprivate var replaying = false
    fileprivate var recordedDocument: UUID?
    fileprivate var boundarySent = false
    fileprivate var failure: Error?
    var projectedBody: String?
    fileprivate let endpoints = NSMapTable<NSUUID, EditorHistory>.strongToWeakObjects()
  }
  private let local = Ledger()
  private var localDocumentID: UUID
  private let viewID = UUID()
  var replayInView: ((HistoryEvent, Bool) -> Bool?)?
  weak var projection: EditorProjection?
  var documentID: UUID { projection?.recordID ?? localDocumentID }
  private var ledger: Ledger { projection?.sharedLedger ?? local }
  private var order: ([UUID], [UUID]) { ledger.order }
  var lastFailure: Error? { ledger.failure }
  func originatedHere(_ event: HistoryEvent) -> Bool { event.originatingView == viewID }
  func detachResponder() {
    ledger.endpoints.removeObject(forKey: viewID as NSUUID)
  }

  var undoStack: [HistoryEvent] { snapshot(order.0) }
  var redoStack: [HistoryEvent] { snapshot(order.1) }

  private func snapshot(_ ids: [UUID]) -> [HistoryEvent] {
    guard !ids.isEmpty else { return [] }
    do {
      let events = try ledger.replica.snapshot()
      return try ids.map { id in
        guard let event = events[id.uuidString], let cache = ledger.values[id] else { throw CocoaError(.coderReadCorrupt) }
        return try event.resolve(id: id, documentID: documentID, in: cache)
      }
    } catch {
      ledger.failure = error
      return []
    }
  }

  @discardableResult private func commit(_ op: String, _ fields: [String: Any],
    on owner: Ledger? = nil) -> Bool {
    let ledger = owner ?? self.ledger
    do {
      let replica = ledger.replica
      try replica.openIfNeeded(documentID: documentID, document: projection?.session.documentJSON)
      let (order, _) = try replica.request(op, fields)
      ledger.install(order)
      return true
    } catch {
      ledger.failure = error
      NSLog("Editor history request %@ failed: %@", op, error.localizedDescription)
      return false
    }
  }

  var isReplaying: Bool { ledger.replaying }
  var totalMemoryBytes: Int { ledger.sizes.values.reduce(0, +) }
  private var explicitGroupDepth = 0
  private var group: UUID?
  var clockNow: () -> ContinuousClock.Instant = { ContinuousClock.now }

  init(documentID: UUID = UUID(), policy: EditorHistoryPolicy = EditorHistoryPolicy()) {
    self.localDocumentID = documentID
    self.policy = policy
  }

  func beginExplicitGroup() {
    if explicitGroupDepth == 0 { group = UUID() }
    explicitGroupDepth += 1
  }

  func endExplicitGroup() {
    guard explicitGroupDepth > 0 else { return }
    explicitGroupDepth -= 1
    if explicitGroupDepth == 0 {
      group = nil
      closeGroup()
    }
  }

  var canUndo: Bool { !order.0.isEmpty }
  var canRedo: Bool { !order.1.isEmpty }
  var undoDepth: Int { order.0.count }
  var redoDepth: Int { order.1.count }
  var referencedEmbedIDs: Set<String> {
    ledger.embeds.values.reduce(into: Set<String>()) { $0.formUnion($1) }
  }

  @discardableResult
  func record(
    origin: EditOrigin,
    intent: EditIntent,
    policy editPolicy: HistoryPolicy,
    operation: EditorOperation,
    selectionBefore: SelectionBookmark,
    selectionAfter: SelectionBookmark,
    timestamp: ContinuousClock.Instant? = nil,
    awaitingPublication: Bool = false
  ) -> Bool {
    guard !isReplaying, editPolicy != .exclude,
      ledger.recordedDocument == nil || ledger.recordedDocument == documentID else { return false }
    func micros(_ duration: Duration) -> Int64 {
      let parts = duration.components
      return parts.seconds * 1_000_000 + parts.attoseconds / 1_000_000_000_000
    }
    let cache = NativeValues()
    let record = NativeRecord(view: viewID, origin: origin, intent: intent, policy: editPolicy,
      group: group, time: micros((timestamp ?? clockNow()) - ledger.epoch), interval: micros(policy.groupingInterval),
      bytes: operation.estimatedBytes,
      before: selectionBefore, after: selectionAfter, operation: StoredOperation(operation, in: cache))
    let entry = PendingEntry(endpoint: self, owner: ledger, record: record, cache: cache, operation: operation)
    if awaitingPublication, projection?.stageHistory(entry) == true { return true }
    do {
      guard commit("historyRecord", try entry.fields(for: ledger)), let id = order.0.last else { return false }
      entry.install(id, document: documentID)
      enforceLimits()
      return true
    } catch {
      ledger.failure = error
      return false
    }
  }

  @MainActor struct PendingEntry {
    private let candidate = UUID()
    fileprivate let endpoint: EditorHistory
    fileprivate let owner: Ledger
    fileprivate let record: NativeRecord
    fileprivate let cache: NativeValues
    fileprivate let operation: EditorOperation

    func fields(for ledger: Ledger) throws -> [String: Any] {
      guard owner === ledger else { throw CocoaError(.coderInvalidValue) }
      return ["txId": candidate.uuidString, "record": try historyJSON(record)]
    }

    fileprivate func install(_ id: UUID, document: UUID) {
      owner.recordedDocument = document
      owner.boundarySent = false
      owner.endpoints.setObject(endpoint, forKey: record.view as NSUUID)
      if let previous = owner.values[id] { previous.absorb(cache) }
      else { owner.values[id] = cache }
      owner.sizes[id, default: 256] += record.bytes
      operation.collectEmbedIDs(into: &owner.embeds[id, default: []])
    }
  }

  static func installPublished(_ entries: [PendingEntry], response: [String: Any], document: UUID) throws {
    guard let last = entries.last else { return }
    let ids = try NativeEditorReplica.identifiers(response, "historyIds")
    guard ids.count == entries.count else { throw CocoaError(.coderReadCorrupt) }
    last.owner.install(try NativeEditorReplica.historyOrder(response))
    for (entry, id) in zip(entries, ids) { entry.install(id, document: document) }
    if last.endpoint.ledger === last.owner { last.endpoint.enforceLimits() }
  }

  func noteSelectionBoundary() { closeGroup() }

  func closeGroup() {
    guard !isReplaying, group == nil, canUndo, !ledger.boundarySent else { return }
    ledger.boundarySent = commit("historyClose", [:])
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
    guard !isReplaying, ledger.recordedDocument == documentID, let id = (undo ? order.0 : order.1).last,
      let cache = ledger.values[id] else { return nil }
    let owner = ledger
    owner.replaying = true
    defer { owner.replaying = false }
    let token = UUID().uuidString
    let event: HistoryEvent
    do {
      let (order, stored) = try owner.replica.request("historyPrepare",
        ["token": token, "txId": id.uuidString, "undo": undo])
      guard order == owner.order, let stored else { throw CocoaError(.coderReadCorrupt) }
      event = try stored.resolve(id: id, documentID: documentID, in: cache)
    } catch {
      owner.failure = error
      _ = try? owner.replica.request("historyFinish", ["token": token, "applied": false])
      return nil
    }
    let endpoint = owner.endpoints.object(forKey: event.originatingView as NSUUID)
    let routed: Bool?
    if let endpoint, endpoint !== self, endpoint.ledger === owner {
      routed = endpoint.replayInView?(event, undo)
    } else {
      routed = nil
    }
    let applied = routed ?? apply(event)
    guard commit("historyFinish", ["token": token, "applied": applied], on: owner),
      applied else { return nil }
    return event
  }

  /// A second view may still display an older snapshot after another view
  /// advanced the shared history. Always map from the ledger's coordinates.
  func projectHistory(from current: String, to body: String) {
    let shared = projection?.sharedLedger
    let before = shared?.projectedBody ?? current
    if canUndo || canRedo {
      guard mapHistory(Writing.positionMaps(from: before, to: body)) else { return }
    }
    shared?.projectedBody = body
  }

  /// Maps existing undo and redo ranges/selection bookmarks across an incoming
  /// external/remote edit on the same document so remote sync preserves local
  /// undo continuity. Events whose operations overlap the external replacement
  /// are dropped rather than replayed at a corrupted range.
  func mapThroughExternalEdit(_ map: EditorPositionMap) {
    _ = mapHistory([map])
  }

  private func mapHistory(_ maps: [EditorPositionMap]) -> Bool {
    guard !maps.isEmpty, canUndo || canRedo else { return true }
    guard !isReplaying else { return false }
    return commit("historyMap", ["maps": maps.map {
      ["start": $0.removed.location, "removed": $0.removed.length, "inserted": $0.insertedLength]
    }])
  }

  /// Resets history when switching to a different document or performing a full reset.
  func reset(documentID newDocumentID: UUID? = nil) {
    if let newDocumentID {
      localDocumentID = newDocumentID
    }
    if projection?.sharedLedger == nil { clear() }
    explicitGroupDepth = 0
    group = nil
  }

  func clear() {
    if !order.0.isEmpty || !order.1.isEmpty { guard commit("historyClear", [:]) else { return } }
    ledger.failure = nil
    ledger.endpoints.removeAllObjects()
    ledger.recordedDocument = nil
    ledger.projectedBody = nil
    explicitGroupDepth = 0
    group = nil
  }

  private func enforceLimits() {
    var bytes = totalMemoryBytes
    var count = order.0.count
    var dropped: [String] = []
    for id in order.0 {
      guard count > max(0, policy.maxDepth) || (count > 1 && bytes > policy.maxMemoryBytes) else { break }
      bytes -= ledger.sizes[id] ?? 0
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

  // Grouping is owned by the replica session, never by `NSUndoManager`'s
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
