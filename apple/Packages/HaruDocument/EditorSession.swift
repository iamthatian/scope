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

    private(set) var revision: UInt64 = 0
    private(set) var documentJSON: [String: Any]?
    private(set) var outline: [HeadingOutlineItem] = []
    var projection = ProjectionIndex()
    var composition = CompositionCoordinator()
    var visibility = VisibilityState()
    var extensions: ExtensionRegistry

    private let executor: RustExecutor?

    public init(
        extensions: ExtensionRegistry = .haruDefaults(),
        executor: RustExecutor? = nil
    ) {
        self.extensions = extensions
        self.executor = executor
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
        documentJSON = doc
        revision = 0
        try refreshOutline()
        return doc
    }

    /// Refreshes the derived Org-mode heading outline from the authoritative Rust V3 document.
    public func refreshOutline() throws {
        guard let doc = documentJSON else {
            outline = []
            return
        }
        let res = try callRust(op: "outline", payload: ["doc": doc])
        outline = Self.parseOutline(res["outline"])
    }

    /// Executes an outline command (`moveUp`, `moveDown`, `promote`, `demote`, `relocate`)
    /// through the shared Rust transaction engine, atomically updating `documentJSON`,
    /// `revision`, and `outline`.
    @discardableResult
    public func applyOutlineCommand(_ commandJSON: [String: Any]) throws -> [HeadingOutlineItem] {
        let step = try Self.outlineStep(from: commandJSON)
        let res = try dispatchStructural(steps: [step], origin: "outline")
        if let raw = res["outline"] {
            outline = Self.parseOutline(raw)
        } else {
            try refreshOutline()
        }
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
            try refreshOutline()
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
        historyGroup: String? = nil
    ) throws -> [String: Any] {
        guard let doc = documentJSON else {
            throw NSError(
                domain: "HaruDocument.EditorSession",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "No V3 document loaded"]
            )
        }
        let tx: [String: Any] = [
            "base_revision": revision,
            "steps": steps,
            "selection_before": ["kind": "all"],
            "selection_after": NSNull(),
            "origin": origin,
            "history_group": historyGroup ?? NSNull(),
        ]
        let res = try callRust(
            op: "dispatch",
            payload: ["doc": doc, "tx": tx, "revision": revision]
        )
        if let nextDoc = res["doc"] as? [String: Any] {
            documentJSON = nextDoc
        }
        if let nextRevision = res["revision"] as? NSNumber {
            revision = nextRevision.uint64Value
        } else {
            revision += 1
        }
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
            op: "replaceAll",
            payload: [
                "doc": doc,
                "query": query,
                "replacement": replacement,
                "caseSensitive": caseSensitive,
                "wholeWord": wholeWord,
            ]
        )
        if let nextDoc = res["doc"] as? [String: Any] {
            documentJSON = nextDoc
            revision += 1
        }
        return res["changedNodes"] as? [String] ?? []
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
                    preambleLength: 0,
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
