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

/// lexical-ios `RangeCacheItem`-inspired entry storing exact UTF-16 component lengths
/// (`preamble`, `text`, `postamble`) so bidirectional native <-> semantic mapping
/// and incremental splices avoid full-document rescans (V3 Section 15.1).
struct ProjectedNode: Equatable, Sendable {
    let nodeID: String
    let parentID: String?
    let depth: Int
    let role: BlockSchema.EditingRole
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
        self.location = location
        self.preambleLength = preambleLength
        self.textLength = textLength
        self.postambleLength = postambleLength
        self.isVisible = isVisible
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
    /// Cached native UTF-16 attachment location per interactive/atomic decorator node ID.
    private(set) var decoratorPositions: [String: Int] = [:]

    init() {}

    var totalUTF16Length: Int {
        guard let last = nodes.last else { return 0 }
        return last.location + last.totalLength
    }

    /// Rebuilds the entire projection index from ordered node descriptors.
    mutating func rebuild(from descriptors: [ProjectedNode]) {
        nodes.removeAll(keepingCapacity: true)
        indexByID.removeAll(keepingCapacity: true)
        decoratorPositions.removeAll(keepingCapacity: true)
        var cursor = 0
        for var entry in descriptors {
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

    /// Resolves a semantic `SemanticTextPoint` to its native UTF-16 offset in O(1).
    public func nativeOffset(for point: SemanticTextPoint) -> Int? {
        guard let node = node(forID: point.nodeID), node.isVisible else { return nil }
        let clamped = min(max(0, point.utf16Offset), node.textLength)
        return node.location + node.preambleLength + clamped
    }

    /// Resolves a native UTF-16 offset to a semantic `SemanticTextPoint` in O(log N)
    /// using binary search over projected node locations.
    public func semanticPoint(forNativeOffset offset: Int, affinity: SemanticTextPoint.Affinity = .downstream) -> SemanticTextPoint? {
        guard !nodes.isEmpty else { return nil }
        let clamped = min(max(0, offset), totalUTF16Length)
        var lo = 0
        var hi = nodes.count - 1
        var matchIdx = nodes.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            let n = nodes[mid]
            let start = n.location
            let end = start + n.totalLength
            if clamped < start {
                hi = mid - 1
            } else if clamped >= end && mid < nodes.count - 1 {
                lo = mid + 1
            } else {
                matchIdx = mid
                break
            }
        }
        // If we landed on a hidden node (totalLength == 0), walk to nearest visible neighbor.
        if !nodes[matchIdx].isVisible {
            if let nextVis = nodes[matchIdx...].first(where: { $0.isVisible }) {
                return SemanticTextPoint(nodeID: nextVis.nodeID, utf16Offset: 0, affinity: affinity)
            }
            if let prevVis = nodes[..<matchIdx].last(where: { $0.isVisible }) {
                return SemanticTextPoint(nodeID: prevVis.nodeID, utf16Offset: prevVis.textLength, affinity: affinity)
            }
            return nil
        }
        let target = nodes[matchIdx]
        let local = min(max(0, clamped - (target.location + target.preambleLength)), target.textLength)
        return SemanticTextPoint(nodeID: target.nodeID, utf16Offset: local, affinity: affinity)
    }

    /// Returns all visible projected nodes intersecting `nativeRange`.
    func nodesIntersecting(_ nativeRange: NSRange) -> [ProjectedNode] {
        guard !nodes.isEmpty else { return [] }
        let start = nativeRange.location
        let end = NSMaxRange(nativeRange)
        return nodes.filter { node in
            guard node.isVisible else { return false }
            let nStart = node.location
            let nEnd = nStart + node.totalLength
            if nativeRange.length == 0 {
                return start >= nStart && start <= nEnd
            }
            return nEnd > start && nStart < end
        }
    }
}
