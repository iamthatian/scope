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

    /// Executes an outline command (`moveUp`, `moveDown`, `promote`, `demote`) in Rust,
    /// atomically updating `documentJSON`, `revision`, and `outline`.
    @discardableResult
    public func applyOutlineCommand(_ commandJSON: [String: Any]) throws -> [HeadingOutlineItem] {
        guard let doc = documentJSON else {
            throw NSError(
                domain: "HaruDocument.EditorSession",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "No V3 document loaded"]
            )
        }
        let res = try callRust(
            op: "outlineCommand",
            payload: ["doc": doc, "command": commandJSON]
        )
        if let nextDoc = res["doc"] as? [String: Any] {
            documentJSON = nextDoc
            revision += 1
        }
        outline = Self.parseOutline(res["outline"])
        return outline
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

    /// Rebuilds `ProjectionIndex` from the current `documentJSON` and `visibility` mask.
    public func rebuildProjection() {
        guard let doc = documentJSON,
              let nodes = doc["nodes"] as? [[String: Any]] else {
            projection.rebuild(from: [])
            return
        }
        let mask = visibility.visibleNodeMask(nodeCount: nodes.count, outline: outline)
        var descriptors: [ProjectedNode] = []
        descriptors.reserveCapacity(nodes.count)
        for (i, node) in nodes.enumerated() {
            let id = node["id"] as? String ?? "n-\(i)"
            let typeName = node["kind"] as? String ?? "paragraph"
            let role: BlockSchema.EditingRole
            let textLen: Int
            switch typeName {
            case "paragraph", "heading":
                role = .textFlow
                let content = node["content"] as? [String: Any]
                textLen = (content?["text"] as? String)?.utf16.count ?? 0
            case "codeBlock":
                role = .editableContainer
                textLen = (node["source"] as? String)?.utf16.count ?? 0
            case "table":
                role = .interactiveObject
                textLen = 1 // U+FFFC attachment sentinel
            case "image", "video", "audio", "file", "equation", "diagram", "bookmark", "entityEmbed", "drawing", "divider":
                role = .atomicObject
                textLen = 1
            default:
                role = .editableContainer
                textLen = 0
            }
            let isVisible = i < mask.count ? mask[i] : true
            let postamble = (i + 1 < nodes.count) ? 1 : 0 // newline separator between top-level nodes
            descriptors.append(
                ProjectedNode(
                    nodeID: id,
                    parentID: nil,
                    depth: 0,
                    role: role,
                    preambleLength: 0,
                    textLength: textLen,
                    postambleLength: postamble,
                    isVisible: isVisible
                )
            )
        }
        projection.rebuild(from: descriptors)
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
