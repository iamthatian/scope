import Foundation

/// Native selection is authoritative during tracking. Only an exact, current
/// projection may supply semantic endpoints for a command.
enum SelectionProjection {
    @MainActor static func resolve(ranges: [NSRange], in storage: NSAttributedString) -> BlockSelection? {
        guard ranges.count == 1, let range = ranges.first,
              range.location >= 0, range.length >= 0, range.location <= storage.length - range.length
        else { return nil }
        return BlockSelection.resolve(selection: range, in: storage)
    }

    static func semantic(anchor: Int, head: Int, in index: ProjectionIndex) -> [String: Any]? {
        let lower = min(anchor, head), upper = max(anchor, head)
        guard lower >= 0, upper <= index.totalUTF16Length,
              let first = index.deepestNode(atNativeOffset: lower) else { return nil }
        if index.decoratorPositions[first.nodeID] != nil {
            if first.contentRange == NSRange(location: lower, length: upper - lower) {
                return ["kind": "object", "id": first.nodeID]
            }
            if lower == upper {
                let side = lower <= first.contentRange.location ? "before" : "after"
                return ["kind": "boundary", "position": ["node_id": first.nodeID, "side": side]]
            }
        }
        if lower == 0 && upper == index.totalUTF16Length && upper > 0 {
            return ["kind": "all"]
        }
        guard let a = index.semanticPoint(forNativeOffset: anchor),
              let h = index.semanticPoint(forNativeOffset: head),
              index.decoratorPositions[a.nodeID] == nil, index.decoratorPositions[h.nodeID] == nil
        else { return nil }
        return EditorSession.textSelection(anchor: a, head: h)
    }
}

/// The ordered maps use node-relative UTF-16 coordinates. Removals are checked
/// after joins, since the removed endpoint may now live in its surviving sibling.
struct SemanticChangeMap {
    let revision: UInt64
    let transforms: [[String: Any]]
    let removed: Set<String>
    let structuralChanges: [[String: Any]]

    init(response: [String: Any], revision: UInt64) {
        self.revision = revision
        transforms = response["positionMap"] as? [[String: Any]] ?? []
        removed = Set(response["removedNodes"] as? [String] ?? [])
        structuralChanges = response["structuralChanges"] as? [[String: Any]] ?? []
    }

    func mapSelection(_ selection: [String: Any], in index: ProjectionIndex) -> [String: Any]? {
        func visible(_ id: String) -> Bool {
            !removed.contains(id) && index.node(forID: id)?.isVisible == true
        }
        func endpoint(_ key: String) -> SemanticTextPoint? {
            guard let point = selection[key] as? [String: Any],
                  let id = point["node_id"] as? String, let offset = point["offset"] as? Int,
                  let projected = map(SemanticTextPoint(nodeID: id, utf16Offset: offset,
                    affinity: point["affinity"] as? String == "upstream" ? .upstream : .downstream)),
                  let node = index.node(forID: projected.nodeID), node.isVisible,
                  projected.utf16Offset <= node.textLength else { return nil }
            return projected
        }
        switch selection["kind"] as? String {
        case "text":
            guard let a = endpoint("anchor"), let h = endpoint("head") else { return nil }
            return EditorSession.textSelection(anchor: a, head: h)
        case "object":
            guard let id = selection["id"] as? String, visible(id) else { return nil }
        case "boundary":
            guard let position = selection["position"] as? [String: Any],
                  let id = position["node_id"] as? String, visible(id) else { return nil }
        case "all": break
        default: return nil // Cell endpoint validity belongs to the refreshed grid.
        }
        return selection
    }

    func map(_ point: SemanticTextPoint) -> SemanticTextPoint? {
        var id = point.nodeID, offset = point.utf16Offset
        for transform in transforms {
            switch transform["kind"] as? String {
            case "replaceText":
                guard transform["nodeId"] as? String == id else { continue }
                guard let start = transform["start"] as? Int, let old = transform["removedLen"] as? Int,
                      let new = transform["insertedLen"] as? Int else { return nil }
                if offset < start { continue }
                if offset > start + old { offset += new - old }
                else if offset > start || (old == 0 && point.affinity == .downstream) { offset = start + new }
            case "splitNode":
                guard transform["originalId"] as? String == id else { continue }
                guard let split = transform["splitOffset"] as? Int, let new = transform["newId"] as? String else { return nil }
                if offset > split || (offset == split && point.affinity == .downstream) {
                    id = new
                    offset -= split
                }
            case "joinNodes":
                guard transform["removedId"] as? String == id else { continue }
                guard let start = transform["joinOffset"] as? Int, let survivor = transform["survivingId"] as? String else { return nil }
                id = survivor
                offset += start
            default: return nil
            }
        }
        guard !removed.contains(id) else { return nil }
        return SemanticTextPoint(nodeID: id, utf16Offset: offset, affinity: point.affinity)
    }
}
