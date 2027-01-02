import Foundation

/// Semantic text position in UTF-16 code units within a specific V3 node.
public struct SemanticTextPoint: Equatable, Hashable, Sendable {
    public enum Affinity: Sendable {
        case upstream
        case downstream
    }

    public let nodeID: String
    public let utf16Offset: Int
    public let affinity: Affinity

    public init(nodeID: String, utf16Offset: Int, affinity: Affinity = .downstream) {
        self.nodeID = nodeID
        self.utf16Offset = max(0, utf16Offset)
        self.affinity = affinity
    }
}

/// Semantic presentation role of a projected native block. Sections are
/// ordinary body typography grouped by explicit containment, never headings.
enum ProjectedBlockRole: Equatable, Sendable {
    case ordinary
    case section
    case sectionTitle(sectionID: String)
    case sectionBody(sectionID: String)
}

/// lexical-ios `RangeCacheItem`-inspired entry storing exact UTF-16 component lengths
/// (`preamble`, `text`, `postamble`) so bidirectional native <-> semantic mapping
/// and incremental splices avoid full-document rescans (V3 Section 15.1).
struct ProjectedNode: Equatable, Sendable {
    let nodeID: String
    let parentID: String?
    let depth: Int
    let role: BlockSchema.EditingRole
    let blockRole: ProjectedBlockRole
    /// Heading level (1...6) for heading nodes, `0` for every other node.
    let level: Int
    var location: Int
    var preambleLength: Int
    var textLength: Int
    var postambleLength: Int
    var isVisible: Bool

    init(
        nodeID: String,
        parentID: String? = nil,
        depth: Int = 0,
        role: BlockSchema.EditingRole = .textFlow,
        blockRole: ProjectedBlockRole = .ordinary,
        level: Int = 0,
        location: Int = 0,
        preambleLength: Int = 0,
        textLength: Int = 0,
        postambleLength: Int = 0,
        isVisible: Bool = true
    ) {
        self.nodeID = nodeID
        self.parentID = parentID
        self.depth = depth
        self.role = role
        self.blockRole = blockRole
        self.level = level
        self.location = location
        self.preambleLength = preambleLength
        self.textLength = textLength
        self.postambleLength = postambleLength
        self.isVisible = isVisible
    }

    var sectionID: String? {
        switch blockRole {
        case .section: return nodeID
        case .sectionTitle(let id), .sectionBody(let id): return id
        case .ordinary: return nil
        }
    }

    var isSectionTitle: Bool {
        if case .sectionTitle = blockRole { return true }
        return false
    }

    /// Total UTF-16 span occupied by this node in native storage.
    public var totalLength: Int {
        isVisible ? (preambleLength + textLength + postambleLength) : 0
    }

    /// Full native range (preamble + text + postamble).
    public var nativeRange: NSRange {
        NSRange(location: location, length: totalLength)
    }

    /// Editable text content range inside native storage.
    public var contentRange: NSRange {
        NSRange(location: location + preambleLength, length: isVisible ? textLength : 0)
    }
}

/// Bidirectional index mapping between native `NSTextStorage` UTF-16 offsets and
/// semantic V3 `NodeId` + local offsets, plus `lexical-ios`-style decorator position cache
/// for stable embedded view reuse (V3 Sections 15.1 & 29).
struct ProjectionIndex: Equatable, Sendable {
    private(set) var nodes: [ProjectedNode] = []
    private var indexByID: [String: Int] = [:]
    private(set) var hasHiddenNodes = false
    /// Cached native UTF-16 attachment location per interactive/atomic decorator node ID.
    private(set) var decoratorPositions: [String: Int] = [:]

    init() {}

    var totalUTF16Length: Int {
        guard let last = nodes.last else { return 0 }
        return last.location + last.totalLength
    }

    /// Rebuilds the entire projection index from ordered node descriptors.
    mutating func rebuild(from descriptors: [ProjectedNode]) {
        hasHiddenNodes = false
        nodes.removeAll(keepingCapacity: true)
        indexByID.removeAll(keepingCapacity: true)
        decoratorPositions.removeAll(keepingCapacity: true)
        nodes.reserveCapacity(descriptors.count)
        indexByID.reserveCapacity(descriptors.count)
        var cursor = 0
        for var entry in descriptors {
            if !entry.isVisible { hasHiddenNodes = true }
            entry.location = cursor
            let idx = nodes.count
            indexByID[entry.nodeID] = idx
            if entry.isVisible && (entry.role == .atomicObject || entry.role == .interactiveObject) {
                decoratorPositions[entry.nodeID] = cursor + entry.preambleLength
            }
            cursor += entry.totalLength
            nodes.append(entry)
        }
    }

    func rootIndex(forID id: String) -> Int? {
        guard indexByID.count == nodes.count, let index = indexByID[id],
              nodes[index].parentID == nil else { return nil }
        return index
    }

    /// Replace whole roots in an unfolded view. Only the previous root's
    /// last leaf can gain or lose a newline outside the replacement.
    mutating func replaceVisibleRoots(_ range: Range<Int>, with replacement: [ProjectedNode]) {
        for index in range {
            let id = nodes[index].nodeID
            indexByID.removeValue(forKey: id)
            decoratorPositions.removeValue(forKey: id)
        }
        nodes.replaceSubrange(range, with: replacement)
        let start = range.lowerBound
        let end = start + replacement.count
        if start > 0 { nodes[start - 1].postambleLength = start < nodes.count ? 1 : 0 }
        var cursor = start == 0 ? 0 : nodes[start - 1].location + nodes[start - 1].totalLength
        for i in start..<nodes.count {
            if i < end {
                let leaf = i + 1 == nodes.count || nodes[i + 1].depth <= nodes[i].depth
                nodes[i].postambleLength = leaf && i + 1 < nodes.count ? 1 : 0
            }
            if i < end || range.count != replacement.count { indexByID[nodes[i].nodeID] = i }
            nodes[i].location = cursor
            if nodes[i].role == .atomicObject || nodes[i].role == .interactiveObject {
                decoratorPositions[nodes[i].nodeID] = cursor + nodes[i].preambleLength
            }
            cursor += nodes[i].totalLength
        }
    }

    /// Incrementally updates a single node's `textLength` (e.g. optimistic native typing)
    /// and shifts only subsequent node locations in O(K) where K is trailing nodes,
    /// without re-parsing or recreating unrelated entries.
    @discardableResult
    public mutating func applyTextDelta(nodeID: String, deltaUTF16: Int) -> Bool {
        guard let idx = indexByID[nodeID] else { return false }
        let nextLen = nodes[idx].textLength + deltaUTF16
        guard nextLen >= 0 else { return false }
        nodes[idx].textLength = nextLen
        if deltaUTF16 != 0 && idx + 1 < nodes.count {
            for i in (idx + 1)..<nodes.count {
                nodes[i].location += deltaUTF16
                if nodes[i].isVisible && (nodes[i].role == .atomicObject || nodes[i].role == .interactiveObject) {
                    decoratorPositions[nodes[i].nodeID] = nodes[i].location + nodes[i].preambleLength
                }
            }
        }
        return true
    }

    /// Looks up a projected node by semantic ID in O(1).
    func node(forID nodeID: String) -> ProjectedNode? {
        guard let idx = indexByID[nodeID] else { return nil }
        return nodes[idx]
    }

    /// All direct child nodes of `nodeID` in document order.
    func children(of nodeID: String) -> [ProjectedNode] {
        nodes.filter { $0.parentID == nodeID }
    }

    /// Full native span of `nodeID` including every nested descendant, used for
    /// subtree moves (list items, containers) and heading section selection.
    /// Nodes are stored in preorder, so descendants are contiguous after the node.
    func subtreeRange(for nodeID: String) -> NSRange? {
        guard let startIdx = indexByID[nodeID], nodes[startIdx].isVisible else { return nil }
        let root = nodes[startIdx]
        var end = root.location + root.totalLength
        var i = startIdx + 1
        while i < nodes.count, isDescendant(nodes[i], of: nodeID) {
            if nodes[i].isVisible {
                end = max(end, nodes[i].location + nodes[i].totalLength)
            }
            i += 1
        }
        return NSRange(location: root.location, length: max(0, end - root.location))
    }

    /// Container span for a projected node, including child nodes. Returns `nil`
    /// for unknown IDs. For leaf nodes this equals the node's own native range.
    func containerRange(for nodeID: String) -> NSRange? {
        subtreeRange(for: nodeID)
    }

    private func isDescendant(_ candidate: ProjectedNode, of ancestorID: String) -> Bool {
        var parent = candidate.parentID
        while let current = parent {
            if current == ancestorID { return true }
            guard let idx = indexByID[current] else { return false }
            parent = nodes[idx].parentID
        }
        return false
    }

    /// Full native span of a logical heading section: the heading plus every
    /// following visible node up to (but excluding) the next heading at the same
    /// or higher level, bounded by the parent container. Used when dragging a
    /// heading handle so folded/hidden descendants travel with the section.
    func sectionRange(for headingNodeID: String) -> NSRange? {
        guard let startIdx = indexByID[headingNodeID],
              nodes[startIdx].isVisible,
              nodes[startIdx].level > 0 else { return nil }
        let heading = nodes[startIdx]
        var end = heading.location + heading.totalLength
        var i = startIdx + 1
        while i < nodes.count {
            let n = nodes[i]
            if n.depth < heading.depth { break }
            if n.depth == heading.depth {
                if n.level > 0 && n.level <= heading.level { break }
                // A sibling at a shallower structural content boundary still belongs
                // to the section unless it begins a new heading of equal/higher rank.
            }
            if n.isVisible {
                end = max(end, n.location + n.totalLength)
            }
            i += 1
        }
        return NSRange(location: heading.location, length: max(0, end - heading.location))
    }

    /// Returns the move span for a structural drag source within this projection.
    func moveRange(for source: BlockSchema.StructuralDragSource) -> NSRange? {
        switch source {
        case .node(let id):
            guard let idx = indexByID[id] else { return nil }
            let node = nodes[idx]
            // Nodes that own nested descendants (containers, callouts, list items)
            // move their complete container, not only the container's own span.
            return subtreeRange(for: id) ?? node.nativeRange
        case .subtree(let id):
            return subtreeRange(for: id)
        case .section(let id):
            return sectionRange(for: id)
        }
    }

    /// Returns the innermost projected node whose native range covers `offset`,
    /// or the nearest visible node at that boundary.
    func deepestNode(atNativeOffset offset: Int) -> ProjectedNode? {
        guard !nodes.isEmpty else { return nil }
        var lo = 0
        var hi = nodes.count - 1
        var match = nodes.count - 1
        let clamped = min(max(0, offset), totalUTF16Length)
        while lo <= hi {
            let mid = (lo + hi) / 2
            let n = nodes[mid]
            if clamped < n.location {
                hi = mid - 1
            } else if clamped >= n.location + n.totalLength && mid < nodes.count - 1 {
                lo = mid + 1
            } else {
                match = mid
                break
            }
        }
        if nodes[match].isVisible { return nodes[match] }
        if let next = nodes[match...].first(where: { $0.isVisible }) { return next }
        return nodes[..<match].last(where: { $0.isVisible })
    }

    /// Resolves a semantic `SemanticTextPoint` to its native UTF-16 offset in O(1).
    public func nativeOffset(for point: SemanticTextPoint) -> Int? {
        guard let node = node(forID: point.nodeID), node.isVisible else { return nil }
        let clamped = min(max(0, point.utf16Offset), node.textLength)
        return node.location + node.preambleLength + clamped
    }

    /// Resolves a native UTF-16 offset to a semantic `SemanticTextPoint` in O(log N)
    /// using binary search over non-overlapping preorder projected spans. Nested
    /// containers own no text; their leaf descendants carry the editable spans.
    public func semanticPoint(forNativeOffset offset: Int, affinity: SemanticTextPoint.Affinity = .downstream) -> SemanticTextPoint? {
        guard let target = deepestNode(atNativeOffset: offset) else { return nil }
        let local = min(max(0, offset - (target.location + target.preambleLength)), target.textLength)
        return SemanticTextPoint(nodeID: target.nodeID, utf16Offset: local, affinity: affinity)
    }

    /// Returns all visible projected nodes intersecting `nativeRange`.
    func nodesIntersecting(_ nativeRange: NSRange) -> [ProjectedNode] {
        guard nativeRange.location >= 0, nativeRange.length >= 0,
              nativeRange.location <= Int.max - nativeRange.length else { return [] }
        let start = nativeRange.location, end = NSMaxRange(nativeRange)
        let caret = nativeRange.length == 0
        // Projection spans are laid out in preorder. Containers with no own
        // text share an edge, so include every equal endpoint for a caret.
        var lo = 0, hi = nodes.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            let edge = nodes[mid].location + nodes[mid].totalLength
            if edge < start || (!caret && edge == start) { lo = mid + 1 }
            else { hi = mid }
        }
        var result: [ProjectedNode] = []
        for node in nodes[lo...] {
            if node.location > end || (!caret && node.location == end) { break }
            if node.isVisible { result.append(node) }
        }
        return result
    }
}
