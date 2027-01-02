import Foundation

/// Shared cross-platform V3 editor session coordinating:
/// - `ProjectionIndex` (bidirectional native <-> semantic UTF-16 mapping + decorator cache)
/// - `CompositionCoordinator` (AppKit/UIKit IME state machine + remote deferral)
/// - `VisibilityState` (Org-mode `Folded -> Children -> Subtree` + narrowing)
/// - `ExtensionRegistry` (IME-safe input rules & non-semantic decorations)
/// - Rust `editorV3` engine calls via injected JSON executor (e.g. `haru_command`).
///
/// Shared by both macOS (`ListTextView`) and iOS (`MobileWriting`) (V3 Section 5.2).
final class EditorSession {
    typealias RustExecutor = (String) -> String

    /// One committed snapshot may be presented by several independent views.
    final class DocumentState {
        var replica = NativeEditorReplica()
        var replicaNeedsInput = true
        let localID = UUID()
        @MainActor lazy var history = EditorHistory.Ledger(replica: replica)
        fileprivate var revision: UInt64 = 0
        fileprivate var changeMap: SemanticChangeMap?
        fileprivate var documentJSON: [String: Any]?
        fileprivate var outline: [HeadingOutlineItem] = []
        fileprivate var sourceID: String?
        fileprivate var sourceRevision: Int64?
        fileprivate var installedSourceRevision: UInt64?
        fileprivate var sourceBody: String?
        fileprivate var sourceTyped: SemanticDocumentV3?
        fileprivate(set) var sourceBlocks: SemanticBlocks?
        var canRenderMarkdown: Bool { sourceBlocks == nil && sourceTyped == nil }

        func acknowledgeSavedRecord<Record: Entity>(_ updated: Record, replacing prior: Record) {
            guard sourceID == prior.id.uuidString,
                  sourceRevision == Int64(prior.revision),
                  sourceBody?.utf8.elementsEqual(prior.body.utf8) == true,
                  sourceBlocks == prior.richBlocks,
                  sourceTyped == prior.richDocumentV3
            else { return }
            sourceRevision = Int64(updated.revision)
            sourceTyped = updated.richDocumentV3
            recordProjection(body: updated.body, blocks: updated.richBlocks)
        }

        /// SQLite may lower the optimistic revision while preserving the
        /// accepted text. A different draft or a later command must not be
        /// acknowledged by this failure.
        func realignSource<Record: Entity>(preserving row: Record, failed: Int) {
            guard sourceID == row.id.uuidString, installedSourceRevision == revision,
                  let loaded = sourceRevision, loaded >= Int64(failed), Int64(row.revision) < loaded,
                  sourceBody?.utf8.elementsEqual(row.body.utf8) == true, sourceBlocks == row.richBlocks,
                  sourceTyped == row.richDocumentV3 else { return }
            sourceRevision = Int64(row.revision)
        }

        func recordProjection(body: String, blocks: SemanticBlocks?) {
            sourceBody = body
            sourceBlocks = blocks
        }
    }

    let document: DocumentState
    var revision: UInt64 { document.revision }
    var documentJSON: [String: Any]? { document.documentJSON }
    var outline: [HeadingOutlineItem] { document.outline }
    private(set) var selection: [String: Any]?
    private(set) var projectedRevision: UInt64?

    static func textSelection(anchor: SemanticTextPoint, head: SemanticTextPoint) -> [String: Any] {
        func point(_ value: SemanticTextPoint) -> [String: Any] {
            ["node_id": value.nodeID, "offset": value.utf16Offset,
             "affinity": value.affinity == .upstream ? "upstream" : "downstream"]
        }
        return ["kind": "text", "anchor": point(anchor), "head": point(head)]
    }

    func adoptSelection(anchor: Int, head: Int) throws {
        guard projectedRevision == revision,
              let mapped = SelectionProjection.semantic(anchor: anchor, head: head, in: projection)
        else { throw CocoaError(.coderInvalidValue) }
        selection = mapped
    }

    var lastChangeMap: SemanticChangeMap? {
        guard let change = document.changeMap, change.revision == revision else { return nil }
        return change
    }

    // Native V2 compatibility storage reserves marker UTF-16 units before text.
    // This mapping belongs to the view, never to the shared semantic document.
    var markerLengths: [String: Int] = [:]
    var projection = ProjectionIndex()
    var composition = CompositionCoordinator()
    var visibility = VisibilityState()
    let extensions: ExtensionRegistry

    private let executor: RustExecutor?

    public init(
        document: DocumentState = DocumentState(),
        extensions: ExtensionRegistry = .haruDefaults(),
        executor: RustExecutor? = nil
    ) {
        self.document = document
        self.extensions = extensions
        self.executor = executor
    }

    /// Native input can contain uncommitted characters. Validate those in isolation
    /// so a failed structural command never publishes its intermediate V2 snapshot.
    func draftForNativeInput() -> EditorSession {
        let draft = EditorSession(extensions: extensions, executor: executor)
        draft.document.replica = document.replica
        draft.document.sourceID = document.sourceID
        return draft
    }

    func publishNativeInput(_ draft: EditorSession) throws {
        guard revision < UInt64.max, draft.revision == revision + 1,
              draft.projectedRevision == draft.revision, let result = draft.selection,
              let doc = draft.documentJSON else { throw CocoaError(.coderInvalidValue) }
        document.documentJSON = doc
        document.replicaNeedsInput = draft.document.replicaNeedsInput
        document.revision = draft.revision
        document.changeMap = draft.lastChangeMap
        document.outline = draft.outline
        markerLengths = draft.markerLengths
        rebuildProjection()
        selection = result
    }

    /// Calls the Rust `editorV3` engine over UniFFI (`action: "editorV3"`).
    public func callRust(op: String, payload: [String: Any] = [:]) throws -> [String: Any] {
        guard let executor else {
            throw NSError(
                domain: "HaruDocument.EditorSession",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "No Rust executor configured"]
            )
        }
        var req = payload
        req["action"] = "editorV3"
        req["op"] = op
        let data = try JSONSerialization.data(withJSONObject: req)
        let input = String(decoding: data, as: UTF8.self)
        let raw = executor(input)
        guard let outData = raw.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: outData) as? [String: Any] else {
            throw NSError(
                domain: "HaruDocument.EditorSession",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Invalid JSON response from editorV3"]
            )
        }
        if let err = obj["error"] as? String {
            throw NSError(
                domain: "HaruDocument.EditorSession",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: err]
            )
        }
        return obj
    }

    /// Both native views and the outline subscribe to the same record snapshot.
    /// Loading a second view of the same revision must never roll back a command
    /// that has already committed while the library echo is in flight.
    func synchronizeRecord(id: String, revision incoming: Int64, body: String,
                           blocks: SemanticBlocks?, typed: SemanticDocumentV3?,
                           refreshingConflict: Bool = false) throws {
        let sameRecord = document.sourceID == id
        if sameRecord, let loaded = document.sourceRevision {
            // The host reads a conflict refresh directly from the current
            // record. It can supersede a coalesced echo, but never a structural
            // command that has advanced beyond the installed library version.
            let refresh = refreshingConflict && document.installedSourceRevision == revision
            if incoming < loaded || (incoming == loaded && document.documentJSON != nil && !refresh) {
                if projectedRevision != revision { rebuildProjection() }
                return
            }
            if document.sourceBody?.utf8.elementsEqual(body.utf8) == true && document.sourceBlocks == blocks && document.sourceTyped == typed {
                document.sourceRevision = incoming
                if projectedRevision != revision { rebuildProjection() }
                return
            }
        }
        guard revision < UInt64.max else { throw CocoaError(.coderInvalidValue) }
        let nextRevision = max(documentJSON == nil ? 0 : revision + 1, UInt64(clamping: incoming))
        if sameRecord, let typed, document.installedSourceRevision == revision,
           let previous = document.sourceTyped,
           try updateRoots(typed, from: previous, changed: typed.changedRoots(from: previous),
                           revision: nextRevision, allowStructural: typed.isLocalSplice) {
            document.sourceRevision = incoming
            document.installedSourceRevision = nextRevision
            document.sourceTyped = typed
            document.recordProjection(body: body, blocks: blocks)
            return
        }
        let next: [String: Any]
        if let typed {
            next = try typed.dictionary()
        } else {
            let input = try Self.v2BlockDictionaries(body: body, richBlocks: blocks)
            guard let migrated = try callRust(op: "migrateV2", payload: ["blocks": input])["doc"] as? [String: Any]
            else { throw CocoaError(.coderReadCorrupt) }
            next = migrated
        }
        try install(next, revision: nextRevision)
        document.installedSourceRevision = nextRevision
        document.sourceID = id
        document.sourceRevision = incoming
        document.sourceTyped = typed
        document.recordProjection(body: body, blocks: blocks)
    }

    func openReplica(for record: UUID) throws {
        guard !document.replica.isOpen, let documentJSON else { return }
        try document.replica.openIfNeeded(documentID: record, document: documentJSON)
        document.replicaNeedsInput = false
    }

    // A coalesced storage revision may describe several different edits. Check
    // both the view generation and the exact record that supplied its content.
    func matchesSource<Record: Entity>(_ row: Record, generation: UInt64?) -> Bool {
        generation == revision && projectedRevision == revision
            && document.sourceRevision == Int64(row.revision)
            && matchesSourceContent(row)
    }

    /// Fields outside the document (title, properties, links) advance the
    /// record revision without touching the document payload. Adopt that
    /// revision so the next matching publication is not refused as a stale
    /// edit needing recovery.
    func acceptsSource<Record: Entity>(_ row: Record, generation: UInt64?) -> Bool {
        guard generation == revision, projectedRevision == revision, matchesSourceContent(row)
        else { return false }
        document.sourceRevision = Int64(row.revision)
        return true
    }

    private func matchesSourceContent<Record: Entity>(_ row: Record) -> Bool {
        document.sourceID == row.id.uuidString
            && document.sourceBody?.utf8.elementsEqual(row.body.utf8) == true
            && document.sourceBlocks == row.richBlocks && document.sourceTyped == row.richDocumentV3
    }

    /// The host re-reads the row when the shared document was synchronized to
    /// another record, another provenance revision or another view's splice.
    func isSynchronized<Record: Entity>(_ row: Record) -> Bool {
        document.sourceID == row.id.uuidString && document.sourceRevision == Int64(row.revision)
            && projectedRevision == revision
    }

    /// Prepare the view projection privately. The shared generation advances
    /// only on a matching acknowledgement from the library and session.
    @MainActor func publishProjection(_ next: SemanticDocumentV3, record: UUID,
                                      history: [EditorHistory.PendingEntry] = [], accept: @escaping () -> Bool) throws {
        guard let doc = documentJSON, revision < UInt64.max else { throw CocoaError(.coderInvalidValue) }
        let installed = document.installedSourceRevision == revision ? document.sourceTyped : nil
        let previous = try installed ?? SemanticDocumentV3(validating: doc)
        let (start, end, stop) = next.changedRoots(from: previous)
        func publish(_ removed: [[String: Any]], _ inserted: [[String: Any]], target: UInt64) throws -> [String: Any] {
            let result = try document.replica.dispatch(documentID: record, source: doc, operation: "sessionPreparePublication",
                fields: ["start": start, "removed": removed, "inserted": inserted,
                         "history": try history.map { try $0.fields(for: document.history) }, "baseRevision": revision],
                needsInput: document.replicaNeedsInput, accept: accept)
            guard (result["revision"] as? NSNumber)?.uint64Value == target else { throw CocoaError(.coderReadCorrupt) }
            try EditorHistory.installPublished(history, response: result, document: record)
            return result
        }
        // A structural command already applied to the session needs only its
        // host acknowledgement. Keep its selection and position map intact.
        if start == end && start == stop {
            if history.isEmpty {
                guard accept() else { throw CocoaError(.fileWriteUnknown) }
            } else {
                _ = try publish([], [], target: revision)
                document.replicaNeedsInput = false
            }
            return
        }
        let draft = draftForNativeInput()
        draft.document.revision = revision
        draft.document.documentJSON = doc
        draft.document.outline = outline
        draft.visibility = visibility
        draft.markerLengths = markerLengths
        draft.projection = projection
        draft.projectedRevision = projectedRevision
        let target = revision + 1
        // The replica validates the replacement before this draft can be published.
        if try !draft.updateRoots(next, from: previous, changed: (start, end, stop),
                                  revision: target, allowStructural: true) {
            try draft.install(next.dictionary(), revision: target)
        }
        guard let before = doc["nodes"] as? [[String: Any]],
              let after = draft.documentJSON?["nodes"] as? [[String: Any]],
              before.count == previous.nodes.count, after.count == next.nodes.count
        else { throw CocoaError(.coderInvalidValue) }
        let result = try publish(Array(before[start..<end]), Array(after[start..<stop]), target: target)
        document.documentJSON = draft.documentJSON
        document.revision = target
        document.outline = draft.outline
        document.replicaNeedsInput = false
        document.changeMap = result["positionMap"] is [[String: Any]]
            ? SemanticChangeMap(response: result, revision: target) : nil
        projection = draft.projection
        projectedRevision = target
        selection = selection.flatMap { lastChangeMap?.mapSelection($0, in: projection) }
    }

    func acknowledgeProjection<Record: Entity>(_ row: Record) {
        document.sourceRevision = Int64(row.revision)
        document.installedSourceRevision = revision
        document.sourceTyped = row.richDocumentV3
        document.recordProjection(body: row.body, blocks: row.richBlocks)
    }

    // Preserve unknown attributes without encoding changed roots to JSON
    // bytes and parsing them back before the replica call.
    private static func jsonValue(_ value: SemanticDocumentV3.Value) throws -> Any {
        switch value {
        case .null: return NSNull()
        case .bool(let b): return b
        case .integer(let n): return NSNumber(value: n)
        case .unsigned(let n): return NSNumber(value: n)
        case .number(let n):
            guard n.isFinite else { throw CocoaError(.coderInvalidValue) }
            return NSNumber(value: n)
        case .string(let text): return text
        case .array(let values): return try values.map(jsonValue)
        case .object(let fields): return try fields.mapValues(jsonValue)
        }
    }

    private func updateRoots(_ next: SemanticDocumentV3, from previous: SemanticDocumentV3,
                             changed: (start: Int, end: Int, stop: Int), revision nextRevision: UInt64,
                             allowStructural: Bool) throws -> Bool {
        let (start, end, stop) = changed
        guard projectedRevision == revision, start != end || start != stop,
              var nodes = documentJSON?["nodes"] as? [[String: Any]],
              nodes.count == previous.nodes.count else { return false }
        let raw = try next.nodes[start..<stop].map { try $0.mapValues(Self.jsonValue) }
        if end != stop || !updateTextRoots(nodes[start..<end], raw) {
            guard allowStructural,
                  previous.nodes[start..<end].allSatisfy({ $0["kind"] != .string("heading") }),
                  next.nodes[start..<stop].allSatisfy({ $0["kind"] != .string("heading") }),
                  spliceProjection(previous, changed: changed, inserted: raw) else { return false }
        }
        nodes.replaceSubrange(start..<end, with: raw)
        document.documentJSON?["nodes"] = nodes
        document.replicaNeedsInput = true
        document.revision = nextRevision
        document.changeMap = nil
        projectedRevision = nextRevision
        selection = nil
        return true
    }

    /// Same-shape text and mark edits preserve heading ancestry and native
    /// descriptors, including the text leaves inside lists and callouts.
    private func updateTextRoots(_ oldRoots: ArraySlice<[String: Any]>, _ newRoots: [[String: Any]]) -> Bool {
        var updated = projection
        func patch(_ old: [String: Any], _ new: [String: Any]) -> Bool {
            guard let id = new["id"] as? String, old["id"] as? String == id,
                  let kind = new["kind"] as? String, old["kind"] as? String == kind,
                  old["level"] as? Int == new["level"] as? Int,
                  let projected = updated.node(forID: id), projected.isVisible,
                  projected.preambleLength == markerLengths[id, default: 0] else { return false }
            for key in ["items", "children"] {
                let before = old[key] as? [[String: Any]] ?? []
                let after = new[key] as? [[String: Any]] ?? []
                guard before.count == after.count else { return false }
                for (a, b) in zip(before, after) where !patch(a, b) { return false }
            }
            let delta = Self.ownTextLength(of: new, typeName: kind) - projected.textLength
            return delta == 0 || updated.applyTextDelta(nodeID: id, deltaUTF16: delta)
        }
        for (a, b) in zip(oldRoots, newRoots) where !patch(a, b) { return false }
        projection = updated
        return true
    }

    /// Descriptors are in preorder. The next unchanged root bounds the entire
    /// removed forest, even for a pure insertion or a deeply nested list.
    private func spliceProjection(_ previous: SemanticDocumentV3,
                                  changed: (start: Int, end: Int, stop: Int), inserted: [[String: Any]]) -> Bool {
        let (start, end, stop) = changed
        func boundary(_ root: Int) -> Int? {
            if root == previous.nodes.count { return projection.nodes.count }
            guard case .string(let id) = previous.nodes[root]["id"] else { return nil }
            return projection.rootIndex(forID: id)
        }
        guard let lower = boundary(start), let upper = boundary(end), lower <= upper else { return false }
        let removed = Set(projection.nodes[lower..<upper].map(\.nodeID))
        var replacement: [ProjectedNode] = []
        appendRoots(inserted, to: &replacement)
        var ids = Set<String>()
        for node in replacement {
            guard ids.insert(node.nodeID).inserted,
                  removed.contains(node.nodeID) || projection.node(forID: node.nodeID) == nil else { return false }
        }
        // Only top-level headings delimit sections. At an insertion before a
        // heading, both its start and the preceding section's exclusive end move.
        var shifted = outline
        let delta = stop - end
        if delta != 0 {
            shifted = outline.map { item in
                HeadingOutlineItem(headingID: item.headingID, level: item.level,
                    startNodeIndex: item.startNodeIndex >= end ? item.startNodeIndex + delta : item.startNodeIndex,
                    endNodeIndex: item.endNodeIndex >= end ? item.endNodeIndex + delta : item.endNodeIndex,
                    directChildHeadingIDs: item.directChildHeadingIDs)
            }
        }
        document.outline = shifted
        if !projection.hasHiddenNodes && visibility.sectionState.isEmpty && visibility.narrowedHeadingID == nil {
            projection.replaceVisibleRoots(lower..<upper, with: replacement)
        } else {
            var descriptors = projection.nodes
            descriptors.replaceSubrange(lower..<upper, with: replacement)
            indexDescriptors(&descriptors, rootCount: previous.nodes.count + delta)
        }
        return true
    }

    /// Converts live `SemanticBlocks` (or plain Markdown text) into V2 block JSON for Rust `migrateV2`.
    private static func v2BlockDictionaries(body: String, richBlocks: SemanticBlocks?) throws -> [[String: Any]] {
        if let richBlocks, !richBlocks.blocks.isEmpty {
            let encoded = try JSONEncoder().encode(richBlocks)
            guard let blocks = try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]] else {
                throw CocoaError(.coderReadCorrupt)
            }
            return blocks
        }
        // A line separator is an inline break. CRLF is one paragraph boundary.
        let lines = body.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: CharacterSet(charactersIn: "\r\n\u{2029}"))
        var out: [[String: Any]] = []
        out.reserveCapacity(lines.count)
        for (i, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#") {
                let hashes = trimmed.prefix { $0 == "#" }.count
                if (1...6).contains(hashes) {
                    let rest = String(trimmed.dropFirst(hashes)).trimmingCharacters(in: .whitespaces)
                    if !rest.isEmpty {
                        out.append([
                            "id": "h-\(i)",
                            "kind": "heading",
                            "text": rest + "\n",
                            "marks": [["kind": "heading", "start": 0, "length": rest.utf16.count, "value": "\(hashes)"]],
                            "objects": [] as [[String: Any]],
                        ])
                        continue
                    }
                }
            }
            out.append([
                "id": "p-\(i)",
                "kind": "paragraph",
                "text": line + "\n",
                "marks": [] as [[String: Any]],
                "objects": [] as [[String: Any]],
            ])
        }
        return out
    }

    /// Migrates V2 semantic blocks into an authoritative Rust V3 document and refreshes outline.
    @discardableResult
    public func loadFromV2Blocks(_ blocks: [[String: Any]]) throws -> [String: Any] {
        let res = try callRust(op: "migrateV2", payload: ["blocks": blocks])
        guard let doc = res["doc"] as? [String: Any] else {
            throw NSError(
                domain: "HaruDocument.EditorSession",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Missing doc in migrateV2 response"]
            )
        }
        try install(doc)
        return doc
    }

    func install(_ doc: [String: Any], revision: UInt64 = 0) throws {
        let index = try callRust(op: "outline", payload: ["doc": doc])
        document.documentJSON = doc
        document.replicaNeedsInput = true
        document.revision = revision
        document.changeMap = nil
        document.outline = Self.parseOutline(index["outline"])
        selection = nil
        rebuildProjection()
    }

    /// Refreshes the derived Org-mode heading outline from the authoritative Rust V3 document.
    public func refreshOutline() throws {
        guard let doc = documentJSON else {
            document.outline = []
            return
        }
        let res = try callRust(op: "outline", payload: ["doc": doc])
        document.outline = Self.parseOutline(res["outline"])
    }

    /// Executes an outline command (`moveUp`, `moveDown`, `promote`, `demote`, `relocate`)
    /// through the shared Rust transaction engine, atomically updating `documentJSON`,
    /// `revision`, and `outline`.
    @discardableResult
    public func applyOutlineCommand(_ commandJSON: [String: Any]) throws -> [HeadingOutlineItem] {
        let step = try Self.outlineStep(from: commandJSON)
        try dispatchStructural(steps: [step], origin: "outline")
        return outline
    }

    /// Stable semantic anchor for node moves. Maps to Rust's `MoveAnchor`.
    public enum MoveAnchor: Equatable, Sendable {
        case before(String)
        case after(String)
        case startOf(parent: String?)
        case endOf(parent: String?)

        var json: [String: Any] {
            switch self {
            case .before(let target):
                return ["anchor": "before", "target_id": target]
            case .after(let target):
                return ["anchor": "after", "target_id": target]
            case .startOf(let parent):
                return ["anchor": "startOf", "parent_id": parent ?? NSNull()]
            case .endOf(let parent):
                return ["anchor": "endOf", "parent_id": parent ?? NSNull()]
            }
        }
    }

    /// Relocates a whole heading section (including folded/hidden descendants in the
    /// native view) relative to a semantic heading or sibling node.
    @discardableResult
    public func relocateSection(
        headingID: String,
        destination: [String: Any]
    ) throws -> [HeadingOutlineItem] {
        try applyOutlineCommand([
            "Relocate": ["section": headingID, "destination": destination]
        ])
    }

    /// Moves one semantic node using a stable before/after anchor instead of a raw
    /// offset. Runs through the shared transaction engine so validation, history,
    /// and undo/redo behave identically to every other structural operation.
    ///
    /// Dragging a heading relocates its complete logical section (including folded
    /// and hidden descendants), not just the heading node; moving a list item or
    /// container carries its nested subtree with it.
    @discardableResult
    public func moveNode(
        _ nodeID: String,
        anchor: MoveAnchor
    ) throws -> [String: Any] {
        if isHeading(nodeID) {
            let destination: Any
            switch anchor {
            case .before(let target):
                destination = ["Before": target]
            case .after(let target):
                destination = ["After": target]
            case .startOf(let parent):
                destination = parent.map { ["FirstChildOf": $0] as [String: Any] } ?? "RootStart"
            case .endOf(let parent):
                destination = parent.map { ["LastChildOf": $0] as [String: Any] } ?? "RootEnd"
            }
            let step: [String: Any] = [
                "step": "outline",
                "outlineOp": "relocate",
                "heading_id": nodeID,
                "destination": destination,
            ]
            let res = try dispatchStructural(steps: [step], origin: "outline")
            return res
        }
        let step: [String: Any] = [
            "step": "moveNodeAnchored",
            "node_id": nodeID,
            "anchor": anchor.json,
        ]
        return try dispatchStructural(steps: [step], origin: "command")
    }

    /// Whether `nodeID` is a heading in the current semantic document.
    public func isHeading(_ nodeID: String) -> Bool {
        guard let nodes = documentJSON?["nodes"] as? [[String: Any]] else { return false }
        return nodes.contains { ($0["id"] as? String) == nodeID && ($0["kind"] as? String) == "heading" }
    }

    /// Dispatches a batch of semantic `Step` payloads as one atomic transaction.
    @discardableResult
    public func dispatchStructural(
        steps: [[String: Any]],
        origin: String = "command",
        historyGroup: String? = nil,
        selectionBefore: [String: Any]? = nil,
        selectionAfter: [String: Any]? = nil
    ) throws -> [String: Any] {
        guard let doc = documentJSON else {
            throw NSError(
                domain: "HaruDocument.EditorSession",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "No V3 document loaded"]
            )
        }
        guard projectedRevision == revision, revision < UInt64.max,
              let first = projection.nodes.first(where: { $0.isVisible }) else {
            throw CocoaError(.coderInvalidValue)
        }
        // Outline-only views have a structural boundary rather than a text caret.
        let boundary: [String: Any] = ["kind": "boundary",
            "position": ["node_id": first.nodeID, "side": "before"]]
        let before = selectionBefore ?? selection ?? boundary
        let base = revision
        var tx: [String: Any] = [
            "base_revision": base, "steps": steps, "selection_before": before, "origin": origin
        ]
        // Omit the override when Rust should map the live selection through the steps.
        if let selectionAfter { tx["selection_after"] = selectionAfter }
        if let historyGroup { tx["history_group"] = historyGroup }
        let res = try document.replica.dispatch(
            documentID: document.sourceID.flatMap(UUID.init(uuidString:)) ?? document.localID,
            source: doc, transaction: tx, needsInput: document.replicaNeedsInput)
        return try accept(res, base: base)
    }

    func replaceSlice(_ fields: [String: Any]) throws -> [String: Any] {
        let base = revision
        guard projectedRevision == base, base < UInt64.max, let doc = documentJSON,
              let selection else { throw CocoaError(.coderInvalidValue) }
        var payload = fields
        payload["baseRevision"] = base
        payload["selection"] = selection
        let result = try document.replica.dispatch(
            documentID: document.sourceID.flatMap(UUID.init(uuidString:)) ?? document.localID,
            source: doc, operation: "sessionReplaceSlice", fields: payload, needsInput: document.replicaNeedsInput)
        return try accept(result, base: base)
    }

    private func accept(_ res: [String: Any], base: UInt64) throws -> [String: Any] {
        guard revision == base,
              let nextDoc = res["doc"] as? [String: Any],
              let nextRevision = res["revision"] as? NSNumber, nextRevision.uint64Value == base + 1,
              let result = res["selection"] as? [String: Any], result["kind"] is String else {
            throw CocoaError(.coderReadCorrupt)
        }
        document.documentJSON = nextDoc
        document.revision = base + 1
        document.changeMap = SemanticChangeMap(response: res, revision: base + 1)
        document.outline = Self.parseOutline(res["outline"])
        document.replicaNeedsInput = false
        rebuildProjection()
        selection = result
        return res
    }

    private static func outlineStep(from commandJSON: [String: Any]) throws -> [String: Any] {
        guard let (name, value) = commandJSON.first else {
            throw NSError(
                domain: "HaruDocument.EditorSession",
                code: 6,
                userInfo: [NSLocalizedDescriptionKey: "Empty outline command"]
            )
        }
        switch name {
        case "MoveUp", "MoveDown", "Promote", "Demote":
            guard let headingID = value as? String else {
                throw NSError(
                    domain: "HaruDocument.EditorSession",
                    code: 6,
                    userInfo: [NSLocalizedDescriptionKey: "Outline command needs a heading id"]
                )
            }
            let op: String
            switch name {
            case "MoveUp": op = "moveUp"
            case "MoveDown": op = "moveDown"
            case "Promote": op = "promote"
            default: op = "demote"
            }
            return ["step": "outline", "outlineOp": op, "heading_id": headingID]
        case "Relocate":
            guard let payload = value as? [String: Any],
                  let section = payload["section"] as? String,
                  let destination = payload["destination"] as? [String: Any] else {
                throw NSError(
                    domain: "HaruDocument.EditorSession",
                    code: 6,
                    userInfo: [NSLocalizedDescriptionKey: "Malformed Relocate command"]
                )
            }
            return [
                "step": "outline",
                "outlineOp": "relocate",
                "heading_id": section,
                "destination": destination,
            ]
        default:
            throw NSError(
                domain: "HaruDocument.EditorSession",
                code: 6,
                userInfo: [NSLocalizedDescriptionKey: "Unknown outline command \(name)"]
            )
        }
    }

    /// Unified semantic search across all V3 fields (prose, code, equations, diagrams, tables).
    public func search(query: String, caseSensitive: Bool = false, wholeWord: Bool = false) throws -> [[String: Any]] {
        guard let doc = documentJSON, !query.isEmpty else { return [] }
        let res = try callRust(
            op: "search",
            payload: [
                "doc": doc,
                "query": query,
                "caseSensitive": caseSensitive,
                "wholeWord": wholeWord,
            ]
        )
        return res["matches"] as? [[String: Any]] ?? []
    }

    /// Atomic revision-validated Replace All across all V3 fields.
    @discardableResult
    public func replaceAll(
        query: String,
        replacement: String,
        caseSensitive: Bool = false,
        wholeWord: Bool = false
    ) throws -> [String] {
        guard let doc = documentJSON, !query.isEmpty else { return [] }
        let res = try callRust(
            op: "planReplaceAll",
            payload: [
                "doc": doc,
                "query": query,
                "replacement": replacement,
                "caseSensitive": caseSensitive,
                "wholeWord": wholeWord,
            ]
        )
        guard let steps = res["steps"] as? [[String: Any]], !steps.isEmpty else {
            throw CocoaError(.coderReadCorrupt)
        }
        let result = try dispatchStructural(steps: steps)
        return result["changedNodes"] as? [String] ?? []
    }

    /// Rebuilds `ProjectionIndex` from the current `documentJSON` and `visibility`
    /// mask. Recurses through nested semantic nodes and containers (lists, list items,
    /// callouts, blockquotes) so every node has accurate depth, parent, native span,
    /// and container geometry usable for subtree moves and anchor resolution.
    public func rebuildProjection() {
        guard let doc = documentJSON,
              let nodes = doc["nodes"] as? [[String: Any]] else {
            projection.rebuild(from: [])
            return
        }
        var descriptors: [ProjectedNode] = []
        descriptors.reserveCapacity(nodes.count)
        appendRoots(nodes, to: &descriptors)
        indexDescriptors(&descriptors, rootCount: nodes.count)
        // A second window owns its endpoints. The editing window installs the
        // accepted result after rebuilding. Never reuse a stale range across
        // a reload or missing intermediate position maps.
        if let previous = projectedRevision, previous != revision, let existing = selection {
            selection = previous < revision && revision - previous == 1
                ? lastChangeMap?.mapSelection(existing, in: projection) : nil
        }
        projectedRevision = revision
    }

    private func appendRoots(_ nodes: [[String: Any]], to descriptors: inout [ProjectedNode]) {
        func append(
            _ raw: [String: Any],
            parentID: String?,
            depth: Int,
            roleHint: ProjectedBlockRole = .ordinary
        ) {
            let id = raw["id"] as? String ?? "n-\(descriptors.count)"
            let typeName = raw["kind"] as? String ?? "paragraph"
            let schemaKind = Self.schemaKind(for: typeName)
            let role = schemaKind.map { BlockSchema.spec(for: $0).editingRole } ?? .editableContainer
            let isSection = typeName == "section"
            let ownTextLength = Self.ownTextLength(of: raw, typeName: typeName)
            let level = typeName == "heading" ? (raw["level"] as? Int ?? 1) : 0
            descriptors.append(
                ProjectedNode(
                    nodeID: id,
                    parentID: parentID,
                    depth: depth,
                    role: role,
                    blockRole: isSection ? .section : roleHint,
                    level: level,
                    preambleLength: markerLengths[id] ?? 0,
                    textLength: ownTextLength,
                    postambleLength: 0
                )
            )
            let children: [[String: Any]]
            if let items = raw["items"] as? [[String: Any]] {
                children = items
            } else if let kids = raw["children"] as? [[String: Any]] {
                children = kids
            } else {
                children = []
            }
            for (index, child) in children.enumerated() {
                let childRole: ProjectedBlockRole
                if isSection {
                    childRole = index == 0
                        ? .sectionTitle(sectionID: id) : .sectionBody(sectionID: id)
                } else {
                    childRole = .ordinary
                }
                append(child, parentID: id, depth: depth + 1, roleHint: childRole)
            }
        }

        for node in nodes {
            append(node, parentID: nil, depth: 0)
        }
    }

    /// Every visible leaf except the last owns a newline. A splice can transfer
    /// that newline to an unchanged sibling across a folded or narrowed section.
    /// Disclosure visibility is resolved by ancestry: section titles stay
    /// visible while their own section is collapsed, and every descendant of a
    /// collapsed section is hidden without mutating the canonical tree.
    private func indexDescriptors(_ descriptors: inout [ProjectedNode], rootCount: Int) {
        let mask = visibility.visibleNodeMask(nodeCount: rootCount, outline: outline)
        let collapsed = visibility.collapsedDisclosureIDs
        var root = -1
        var lastLine: Int?
        var ownHidden: [String: Bool] = [:]
        var roles: [String: ProjectedBlockRole] = [:]
        for i in descriptors.indices {
            let node = descriptors[i]
            if node.depth == 0 { root += 1 }
            var hidden = node.parentID.flatMap { ownHidden[$0] } ?? false
            if node.depth == 0 {
                hidden = hidden || root < 0 || root >= mask.count || !mask[root]
            }
            if let parentID = node.parentID, collapsed.contains(parentID),
                roles[parentID] == .section
            {
                if case .sectionTitle(let sectionID) = node.blockRole, sectionID == parentID {
                    // A collapsed section keeps its own title visible.
                } else {
                    hidden = true
                }
            }
            ownHidden[node.nodeID] = hidden
            roles[node.nodeID] = node.blockRole
            descriptors[i].isVisible = !hidden
            descriptors[i].postambleLength = 0
            if !hidden,
                i + 1 == descriptors.count || descriptors[i + 1].depth <= node.depth
            {
                if let lastLine { descriptors[lastLine].postambleLength = 1 }
                lastLine = i
            }
        }
        projection.rebuild(from: descriptors)
    }

    private static func schemaKind(for typeName: String) -> SemanticBlocks.Kind? {
        switch typeName {
        case "paragraph": return .paragraph
        case "section": return .section
        case "heading": return .heading
        case "bulletList", "orderedList", "checklist", "listItem": return .list
        case "blockquote", "callout": return .quote
        case "codeBlock": return .code
        case "divider": return .divider
        case "table": return .table
        case "equation": return .equation
        case "diagram": return .diagram
        case "image": return .image
        case "video", "audio", "file", "bookmark", "entityEmbed", "drawing": return .media
        default: return nil
        }
    }

    private static func ownTextLength(of raw: [String: Any], typeName: String) -> Int {
        switch typeName {
        case "paragraph", "heading":
            let content = raw["content"] as? [String: Any]
            return (content?["text"] as? String)?.utf16.count ?? 0
        case "codeBlock":
            return (raw["source"] as? String)?.utf16.count ?? 0
        case "equation", "diagram", "table", "image", "video", "audio", "file",
             "bookmark", "entityEmbed", "drawing", "divider":
            return 1 // rendered attachment / object sentinel in native storage
        default:
            return 0 // container; descendants carry the editable spans
        }
    }

    private static func parseOutline(_ raw: Any?) -> [HeadingOutlineItem] {
        guard let dict = raw as? [String: Any],
              let sections = dict["sections"] as? [[String: Any]] else {
            return []
        }
        return sections.compactMap { s in
            guard let headingID = s["heading_id"] as? String ?? s["headingId"] as? String,
                  let level = s["level"] as? Int else {
                return nil
            }
            let rangeDict = s["node_range"] as? [String: Any]
            guard let start = rangeDict?["start"] as? Int ?? s["start_index"] as? Int ?? s["startIndex"] as? Int,
                  let end = rangeDict?["end"] as? Int ?? s["end_index"] as? Int ?? s["endIndex"] as? Int else {
                return nil
            }
            let children = s["children"] as? [String] ?? []
            return HeadingOutlineItem(
                headingID: headingID,
                level: level,
                startNodeIndex: start,
                endNodeIndex: end,
                directChildHeadingIDs: children
            )
        }
    }
}
