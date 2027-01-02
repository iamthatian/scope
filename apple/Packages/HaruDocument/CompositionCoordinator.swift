import Foundation

/// Platform-agnostic IME composition state machine shared by AppKit (`ListTextView`)
/// and UIKit (`MobileWriting`), modeled after `lexical-ios` `MarkedTextOperation`
/// (V3 Sections 17.1–17.3).
///
/// Guarantees:
/// - Provisional composition never triggers publication, Markdown input rules,
///   or destructive storage reconciliation.
/// - Remote updates arriving during active composition are classified: non-conflicting
///   updates apply immediately; conflicting updates are deferred until composition
///   commits or cancels, and then rebased safely.
public struct CompositionCoordinator: Equatable, Sendable {
    public struct ActiveComposition: Equatable, Sendable {
        public let nodeID: String
        public let originSelection: SemanticTextPoint
        public var markedRange: NSRange
        public var provisionalText: String
    }

    public enum DeferredRemotePolicy: Equatable, Sendable {
        case applyImmediately
        case deferUntilCommit
    }

    public enum CommitRecovery: Equatable, Sendable {
        case commitInPlace(nodeID: String, text: String)
        case insertRecoveredParagraph(text: String)
    }

    public private(set) var active: ActiveComposition?
    public private(set) var deferredRemoteRevisions: [UInt64] = []

    public init() {}

    public var isComposing: Bool { active != nil }

    /// Native edits during active composition must NOT be published to persistence/CRDT
    /// and must NOT trigger Markdown input rules or structural normalization.
    public var shouldPublishNativeEdit: Bool { !isComposing }
    public var shouldTriggerInputRules: Bool { !isComposing }
    public var shouldReconcileSelection: Bool { !isComposing }

    public mutating func beginComposition(
        nodeID: String,
        originSelection: SemanticTextPoint,
        markedRange: NSRange,
        provisionalText: String
    ) {
        active = ActiveComposition(
            nodeID: nodeID,
            originSelection: originSelection,
            markedRange: markedRange,
            provisionalText: provisionalText
        )
    }

    public mutating func updateComposition(markedRange: NSRange, provisionalText: String) {
        guard var current = active else { return }
        current.markedRange = markedRange
        current.provisionalText = provisionalText
        active = current
    }

    /// Commits composition and returns any deferred remote revisions that must now be reconciled.
    @discardableResult
    public mutating func commitComposition(
        finalText: String,
        survivingNodeIDs: Set<String>
    ) -> (recovery: CommitRecovery, deferredRevisions: [UInt64]) {
        let deferred = deferredRemoteRevisions
        deferredRemoteRevisions.removeAll()
        guard let current = active else {
            return (.insertRecoveredParagraph(text: finalText), deferred)
        }
        active = nil
        if survivingNodeIDs.contains(current.nodeID) {
            return (.commitInPlace(nodeID: current.nodeID, text: finalText), deferred)
        }
        // V3 Section 17.2: if another device deleted the composing paragraph, never silently
        // discard the user's composed Korean/CJK text — recover it into a new paragraph.
        return (.insertRecoveredParagraph(text: finalText), deferred)
    }

    /// Cancels active composition (e.g. Escape key) and drains deferred remote revisions.
    @discardableResult
    public mutating func cancelComposition() -> [UInt64] {
        active = nil
        let deferred = deferredRemoteRevisions
        deferredRemoteRevisions.removeAll()
        return deferred
    }

    /// Classifies an incoming remote update while IME composition may be active.
    public mutating func classifyRemoteUpdate(
        revision: UInt64,
        affectedNodeIDs: Set<String>
    ) -> DeferredRemotePolicy {
        guard let current = active else { return .applyImmediately }
        if affectedNodeIDs.contains(current.nodeID) {
            if deferredRemoteRevisions.last.map({ revision > $0 }) ?? true {
                deferredRemoteRevisions.append(revision)
            }
            return .deferUntilCommit
        }
        return .applyImmediately
    }
}
