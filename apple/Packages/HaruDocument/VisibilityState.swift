import Foundation

/// Minimal heading outline node used by `VisibilityState` to compute Org-mode
/// `Folded -> Children -> Subtree` cycling and section-focused narrowing
/// without coupling to any platform view (V3 Sections 21–26).
public struct HeadingOutlineItem: Equatable, Sendable {
    public let headingID: String
    public let level: Int
    public let startNodeIndex: Int
    /// Exclusive end node index covering this heading and its full subtree.
    public let endNodeIndex: Int
    public let directChildHeadingIDs: [String]

    public init(
        headingID: String,
        level: Int,
        startNodeIndex: Int,
        endNodeIndex: Int,
        directChildHeadingIDs: [String] = []
    ) {
        self.headingID = headingID
        self.level = level
        self.startNodeIndex = startNodeIndex
        self.endNodeIndex = endNodeIndex
        self.directChildHeadingIDs = directChildHeadingIDs
    }
}

/// Org-mode three-state visibility cycle for a heading section (V3 Section 22.1).
public enum SectionVisibility: Equatable, Sendable {
    /// Only the heading line is shown; body and child headings are hidden.
    case folded
    /// Heading line and immediate child headings are shown; bodies and grandchildren folded.
    case children
    /// Entire heading subtree is expanded and visible.
    case subtree
}

/// Local view state for heading folding and Org-mode narrowing (V3 Sections 22 & 25).
///
/// Folding and narrowing are strictly local view state — they NEVER mutate the
/// semantic document, NEVER enter undo history, and NEVER trigger CRDT publication.
public struct VisibilityState: Equatable, Sendable {
    public private(set) var sectionState: [String: SectionVisibility] = [:]
    public private(set) var narrowedHeadingID: String?
    /// Independently collapsed disclosure sections, keyed by stable node ID.
    /// Toggling a parent never mutates a descendant's entry, so reopening the
    /// parent restores each child's previous collapsed state.
    public private(set) var collapsedDisclosureIDs: Set<String> = []

    public init() {}

    public func isDisclosureCollapsed(_ sectionID: String) -> Bool {
        collapsedDisclosureIDs.contains(sectionID)
    }

    /// Toggles one disclosure section and returns whether it is now collapsed.
    @discardableResult
    public mutating func toggleDisclosure(_ sectionID: String) -> Bool {
        if collapsedDisclosureIDs.contains(sectionID) {
            collapsedDisclosureIDs.remove(sectionID)
            return false
        }
        collapsedDisclosureIDs.insert(sectionID)
        return true
    }

    public mutating func setDisclosureCollapsed(_ sectionID: String, _ collapsed: Bool) {
        if collapsed {
            collapsedDisclosureIDs.insert(sectionID)
        } else {
            collapsedDisclosureIDs.remove(sectionID)
        }
    }

    /// Expands ancestors required to reveal a hidden disclosure target.
    public mutating func revealDisclosures(ancestorIDs: [String]) {
        for id in ancestorIDs { collapsedDisclosureIDs.remove(id) }
    }

    public mutating func expandAllDisclosures() {
        collapsedDisclosureIDs.removeAll()
    }

    public func state(for headingID: String) -> SectionVisibility {
        sectionState[headingID] ?? .subtree
    }

    public var collapsedHeadingIDs: Set<String> {
        Set(sectionState.compactMap { $0.value == .folded ? $0.key : nil })
    }

    /// Org-mode Tab cycle on a heading:
    /// - If heading has direct child headings: `subtree -> folded -> children -> subtree`
    /// - If leaf heading: `subtree -> folded -> subtree`
    @discardableResult
    public mutating func cycleVisibility(
        headingID: String,
        outline: [HeadingOutlineItem]
    ) -> SectionVisibility {
        let item = outline.first(where: { $0.headingID == headingID })
        let hasChildren = !(item?.directChildHeadingIDs.isEmpty ?? true)
        let current = state(for: headingID)
        let next: SectionVisibility
        switch current {
        case .subtree:
            next = .folded
        case .folded:
            next = hasChildren ? .children : .subtree
        case .children:
            next = .subtree
        }
        if next == .subtree {
            sectionState.removeValue(forKey: headingID)
        } else {
            sectionState[headingID] = next
        }
        return next
    }

    /// Global Shift-Tab cycle across all top-level headings:
    /// all expanded -> all folded -> top-level + children -> all expanded.
    public mutating func cycleGlobalVisibility(outline: [HeadingOutlineItem]) {
        guard !outline.isEmpty else { return }
        let anyFolded = outline.contains { state(for: $0.headingID) == .folded }
        let anyChildren = outline.contains { state(for: $0.headingID) == .children }
        if !anyFolded && !anyChildren {
            for item in outline {
                sectionState[item.headingID] = .folded
            }
        } else if anyFolded && !anyChildren {
            for item in outline {
                sectionState[item.headingID] = item.directChildHeadingIDs.isEmpty ? .folded : .children
            }
        } else {
            sectionState.removeAll()
        }
    }

    /// Narrows the editor view to a single heading's subtree (V3 Section 25).
    public mutating func narrow(to headingID: String) {
        narrowedHeadingID = headingID
        // Automatically unfold the narrowed root so its content is visible.
        if sectionState[headingID] == .folded {
            sectionState.removeValue(forKey: headingID)
        }
    }

    /// Widens the editor view back to the entire document.
    public mutating func widen() {
        narrowedHeadingID = nil
    }

    /// Automatically unfolds any ancestor headings needed to reveal `targetNodeIndex`
    /// (e.g. when jumping to a Find match or outline heading — V3 Section 22.3).
    public mutating func reveal(nodeIndex: Int, outline: [HeadingOutlineItem]) {
        for item in outline where nodeIndex > item.startNodeIndex && nodeIndex < item.endNodeIndex {
            if sectionState[item.headingID] != nil {
                sectionState.removeValue(forKey: item.headingID)
            }
        }
    }

    /// Computes a visibility mask (one Bool per top-level node index in `0..<nodeCount`)
    /// honoring both narrowing and Org-mode folding rules.
    public func visibleNodeMask(nodeCount: Int, outline: [HeadingOutlineItem]) -> [Bool] {
        guard nodeCount > 0 else { return [] }
        var visible = Array(repeating: true, count: nodeCount)

        // 1. Apply narrowing window first.
        if let narrowID = narrowedHeadingID,
           let target = outline.first(where: { $0.headingID == narrowID }) {
            for i in 0..<nodeCount {
                if i < target.startNodeIndex || i >= target.endNodeIndex {
                    visible[i] = false
                }
            }
        }

        // 2. Apply folded / children visibility rules.
        let headingIndices = Dictionary(uniqueKeysWithValues: outline.map { ($0.headingID, $0.startNodeIndex) })
        for item in outline {
            let st = state(for: item.headingID)
            guard st != .subtree else { continue }
            let allowedChildIndices: Set<Int> = st == .children
                ? Set(item.directChildHeadingIDs.compactMap { headingIndices[$0] })
                : []
            if item.startNodeIndex + 1 < item.endNodeIndex {
                for i in (item.startNodeIndex + 1)..<min(item.endNodeIndex, nodeCount) {
                    if !allowedChildIndices.contains(i) {
                        visible[i] = false
                    }
                }
            }
        }
        return visible
    }
}
