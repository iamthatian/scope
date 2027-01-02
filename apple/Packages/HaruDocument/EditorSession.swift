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
        if sameRecord, let typed, try updateParagraph(typed, revision: nextRevision)
            || updateParagraphRange(typed, revision: nextRevision) {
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

    /// A paragraph edit leaves the outline and sibling identities intact.
    /// Convert only that node and move the following UTF-16 positions.
    private func updateParagraph(_ next: SemanticDocumentV3, revision nextRevision: UInt64) throws -> Bool {
        guard document.installedSourceRevision == revision, projectedRevision == revision,
              let previous = document.sourceTyped, previous.nodes.count == next.nodes.count,
              var nodes = documentJSON?["nodes"] as? [[String: Any]], nodes.count == next.nodes.count
        else { return false }
        var changed: Int?
        for index in next.nodes.indices where previous.nodes[index] != next.nodes[index] {
            guard changed == nil else { return false }
            changed = index
        }
        guard let index = changed, case .string(let id) = next.nodes[index]["id"],
              previous.nodes[index]["id"] == .string(id),
              previous.nodes[index]["kind"] == .string("paragraph"),
              next.nodes[index]["kind"] == .string("paragraph"),
              let projected = projection.node(forID: id), projected.isVisible,
              let raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(next.nodes[index])) as? [String: Any]
        else { return false }
        let length = Self.ownTextLength(of: raw, typeName: "paragraph")
        guard projection.applyTextDelta(nodeID: id, deltaUTF16: length - projected.textLength) else { return false }
        nodes[index] = raw
        document.documentJSON?["nodes"] = nodes
        document.replicaNeedsInput = true
        document.revision = nextRevision
        projectedRevision = nextRevision
        selection = nil
        return true
    }

    /// A coalesced local edit can split or join several top-level paragraphs.
    /// Heading ancestry stays unchanged. Shift its root offsets and reuse the
    /// projected descriptors of all unchanged siblings, including containers.
    private func updateParagraphRange(_ next: SemanticDocumentV3, revision nextRevision: UInt64) throws -> Bool {
        guard next.isLocalSplice, document.installedSourceRevision == revision, projectedRevision == revision,
              visibility == VisibilityState(), let previous = document.sourceTyped,
              var nodes = documentJSON?["nodes"] as? [[String: Any]], nodes.count == previous.nodes.count
        else { return false }
        let old = previous.nodes, new = next.nodes
        var start = 0, end = old.count, stop = new.count
        while start < min(end, stop), old[start] == new[start] { start += 1 }
        while start < min(end, stop), old[end - 1] == new[stop - 1] { end -= 1; stop -= 1 }
        if start == end || start == stop {
            // Include a shared line to carry the trailing separator on Return.
            if start > 0, old[start - 1]["kind"] == .string("paragraph") { start -= 1 }
            else if end < old.count, stop < new.count { end += 1; stop += 1 }
            else { return false }
        }
        guard old[start..<end].allSatisfy({ $0["kind"] == .string("paragraph") }),
              new[start..<stop].allSatisfy({ $0["kind"] == .string("paragraph") }),
              case .string(let first) = old[start]["id"],
              let offset = projection.nodes.firstIndex(where: { $0.nodeID == first }),
              offset + end - start <= projection.nodes.count else { return false }
        let removed = offset..<(offset + end - start)
        for (root, index) in zip(start..<end, removed) {
            let descriptor = projection.nodes[index]
            guard descriptor.parentID == nil, descriptor.isVisible, old[root]["id"] == .string(descriptor.nodeID)
            else { return false }
        }
        guard let raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(Array(new[start..<stop])))
            as? [[String: Any]] else { return false }
        var descriptors = projection.nodes
        let oldIDs = Set(descriptors[removed].map(\.nodeID))
        var inserted = [ProjectedNode]()
        var ids = Set<String>()
        for (index, node) in raw.enumerated() {
            guard let id = node["id"] as? String, ids.insert(id).inserted,
                  oldIDs.contains(id) || projection.node(forID: id) == nil else { return false }
            inserted.append(ProjectedNode(nodeID: id, preambleLength: markerLengths[id] ?? 0,
                textLength: Self.ownTextLength(of: node, typeName: "paragraph"),
                postambleLength: start + index == new.count - 1 ? 0 : 1))
        }
        descriptors.replaceSubrange(removed, with: inserted)
        nodes.replaceSubrange(start..<end, with: raw)
        let delta = stop - end
        if delta != 0 {
            document.outline = outline.map { item in
                HeadingOutlineItem(headingID: item.headingID, level: item.level,
                    startNodeIndex: item.startNodeIndex >= end ? item.startNodeIndex + delta : item.startNodeIndex,
                    endNodeIndex: item.endNodeIndex >= end ? item.endNodeIndex + delta : item.endNodeIndex,
                    directChildHeadingIDs: item.directChildHeadingIDs)
            }
        }
        projection.rebuild(from: descriptors)
        document.documentJSON?["nodes"] = nodes
        document.replicaNeedsInput = true
        document.revision = nextRevision
        document.changeMap = nil
        projectedRevision = nextRevision
        selection = nil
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
        let mask = visibility.visibleNodeMask(nodeCount: nodes.count, outline: outline)
        var descriptors: [ProjectedNode] = []
        descriptors.reserveCapacity(nodes.count)

        func append(_ raw: [String: Any], parentID: String?, depth: Int, visible: Bool) {
            let id = raw["id"] as? String ?? "n-\(descriptors.count)"
            let typeName = raw["kind"] as? String ?? "paragraph"
            let schemaKind = Self.schemaKind(for: typeName)
            let role = schemaKind.map { BlockSchema.spec(for: $0).editingRole } ?? .editableContainer
            let ownTextLength = Self.ownTextLength(of: raw, typeName: typeName)
            let level = typeName == "heading" ? (raw["level"] as? Int ?? 1) : 0
            descriptors.append(
                ProjectedNode(
                    nodeID: id,
                    parentID: parentID,
                    depth: depth,
                    role: role,
                    level: level,
                    preambleLength: markerLengths[id] ?? 0,
                    textLength: ownTextLength,
                    postambleLength: 0,
                    isVisible: visible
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
            for child in children {
                append(child, parentID: id, depth: depth + 1, visible: visible)
            }
        }

        for (i, node) in nodes.enumerated() {
            let isVisible = i < mask.count ? mask[i] : true
            append(node, parentID: nil, depth: 0, visible: isVisible)
        }

        // Every visible leaf line owns a trailing separator newline in native
        // storage; containers carry only their descendants' spans. Leaf lines are
        // descriptors that are not parents of any other descriptor.
        let parentIDs = Set(descriptors.compactMap { $0.parentID })
        let lineIndices = descriptors.indices.filter { idx in
            descriptors[idx].isVisible && !parentIDs.contains(descriptors[idx].nodeID)
        }
        if let lastLine = lineIndices.last {
            for idx in lineIndices where idx != lastLine {
                descriptors[idx].postambleLength = 1
            }
        }
        projection.rebuild(from: descriptors)
        // A second window owns its endpoints. The editing window installs the
        // accepted result after rebuilding. Never reuse a stale range across
        // a reload or missing intermediate position maps.
        if let previous = projectedRevision, previous != revision, let existing = selection {
            selection = previous < revision && revision - previous == 1
                ? lastChangeMap?.mapSelection(existing, in: projection) : nil
        }
        projectedRevision = revision
    }

    private static func schemaKind(for typeName: String) -> SemanticBlocks.Kind? {
        switch typeName {
        case "paragraph": return .paragraph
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
