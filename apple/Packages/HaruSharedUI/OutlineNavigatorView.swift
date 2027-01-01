import SwiftUI

extension Notification.Name {
    static let haruOutlineJumpToOffset = Notification.Name("HaruOutlineJumpToOffset")
}

/// Live V3 Outline Navigator state backed by `EditorSession` (Rust `editorV3` engine)
/// and local-only `VisibilityState` (Org-mode `Folded -> Children -> Subtree` + narrowing).
@MainActor
final class OutlineNavigatorModel: ObservableObject {
    struct Entry: Identifiable, Equatable {
        let id: String
        let level: Int
        let title: String
        let utf16Offset: Int
        let hasChildren: Bool
        let visibility: SectionVisibility
        let isNarrowedRoot: Bool
        let isHiddenByAncestor: Bool
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var narrowedTitle: String?
    @Published private(set) var lastError: String?

    private(set) var session: EditorSession
    private(set) var nativeBlocks: SemanticBlocks?
    private(set) var committedPayload: SemanticDocumentV3?

    init(executor: @escaping EditorSession.RustExecutor = { haruCommand(input: $0) }) {
        self.session = EditorSession(executor: executor)
    }

    /// Synchronizes the Rust V3 `EditorSession` from a live note's body/blocks.
    func sync(noteID: String, revision: Int64, body: String, richBlocks: SemanticBlocks?,
              document: EditorSession.DocumentState? = nil, typed: SemanticDocumentV3? = nil) {
        if let document, document !== session.document {
            session = EditorSession(document: document, executor: { haruCommand(input: $0) })
        }
        lastError = nil
        do {
            try session.synchronizeRecord(id: noteID, revision: revision, body: body,
                blocks: richBlocks, typed: typed)
            nativeBlocks = session.document.sourceBlocks
            rebuildEntries()
        } catch {
            lastError = error.localizedDescription
            entries = []
        }
    }

    func cycleVisibility(headingID: String) {
        _ = session.visibility.cycleVisibility(headingID: headingID, outline: session.outline)
        session.rebuildProjection()
        rebuildEntries()
    }

    func cycleGlobalVisibility() {
        session.visibility.cycleGlobalVisibility(outline: session.outline)
        session.rebuildProjection()
        rebuildEntries()
    }

    func toggleNarrow(headingID: String) {
        if session.visibility.narrowedHeadingID == headingID {
            session.visibility.widen()
        } else {
            session.visibility.narrow(to: headingID)
        }
        session.rebuildProjection()
        rebuildEntries()
    }

    func widen() {
        session.visibility.widen()
        session.rebuildProjection()
        rebuildEntries()
    }

    /// Executes an atomic Rust V3 outline transformation (`MoveUp`, `MoveDown`, `Promote`, `Demote`)
    /// and returns the reprojected plain/Markdown body so the host editor can commit it.
    func applyOutlineCommand(_ opName: String, headingID: String) -> String? {
        lastError = nil
        do {
            guard let original = session.documentJSON, session.projectedRevision == session.revision
            else { throw CocoaError(.coderInvalidValue) }
            let draft = session.draftForNativeInput()
            try draft.install(original, revision: session.revision)
            _ = try draft.applyOutlineCommand([opName: headingID])
            let result: String
            let nextBlocks: SemanticBlocks?
            if let nativeBlocks {
                let reordered = try Self.reorder(nativeBlocks, using: draft)
                result = reordered.blocks.map(\.text).joined()
                nextBlocks = reordered
            } else {
                guard session.document.canRenderMarkdown, let text = Self.renderMarkdownBody(from: draft.documentJSON)
                else { throw CocoaError(.coderReadCorrupt) }
                result = text
                nextBlocks = nil
            }
            guard let json = draft.documentJSON else { throw CocoaError(.coderReadCorrupt) }
            let typed = try SemanticDocumentV3(validating: json)
            try session.publishNativeInput(draft)
            committedPayload = typed
            session.document.recordProjection(body: result, blocks: nextBlocks)
            nativeBlocks = nextBlocks
            rebuildEntries()
            return result
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    private func rebuildEntries() {
        guard let doc = session.documentJSON,
              let nodes = doc["nodes"] as? [[String: Any]] else {
            entries = []
            narrowedTitle = nil
            return
        }
        let mask = session.visibility.visibleNodeMask(nodeCount: nodes.count, outline: session.outline)
        var result: [Entry] = []
        result.reserveCapacity(session.outline.count)
        var activeNarrowTitle: String?
        // Jump coordinates address the full native document even when the
        // outline is narrowed and list markers have no semantic text offsets.
        var nativeStarts: [String: Int] = [:]
        var position = 0
        for block in nativeBlocks?.blocks ?? [] {
            nativeStarts[block.id] = position
            position += block.text.utf16.count
        }

        for item in session.outline {
            let idx = item.startNodeIndex
            let title: String
            if idx < nodes.count,
               let content = nodes[idx]["content"] as? [String: Any],
               let text = content["text"] as? String {
                title = text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                title = "Untitled section"
            }
            let offset = nativeStarts[item.headingID] ?? session.projection.nativeOffset(
                for: SemanticTextPoint(nodeID: item.headingID, utf16Offset: 0)
            ) ?? 0
            let isNarrowed = session.visibility.narrowedHeadingID == item.headingID
            if isNarrowed { activeNarrowTitle = title }
            let isVisible = idx < mask.count ? mask[idx] : true

            result.append(
                Entry(
                    id: item.headingID,
                    level: item.level,
                    title: title.isEmpty ? "Untitled section" : title,
                    utf16Offset: offset,
                    hasChildren: !item.directChildHeadingIDs.isEmpty,
                    visibility: session.visibility.state(for: item.headingID),
                    isNarrowedRoot: isNarrowed,
                    isHiddenByAncestor: !isVisible
                )
            )
        }
        entries = result
        narrowedTitle = activeNarrowTitle
    }

    /// Outline operations reorder existing blocks or change heading levels.
    /// Refuse lossy projections when a source block cannot be accounted for.
    private static func reorder(_ source: SemanticBlocks, using draft: EditorSession) throws -> SemanticBlocks {
        var remaining = [String: SemanticBlocks.Block]()
        for block in source.blocks {
            guard remaining.updateValue(block, forKey: block.id) == nil else { throw CocoaError(.coderReadCorrupt) }
        }
        let levels = Dictionary(uniqueKeysWithValues: draft.outline.map { ($0.headingID, $0.level) })
        var ordered = [SemanticBlocks.Block]()
        for node in draft.projection.nodes {
            guard var block = remaining.removeValue(forKey: node.nodeID) else { continue }
            if let level = levels[node.nodeID] {
                for i in block.marks.indices where block.marks[i].kind == "heading" {
                    block.marks[i].value = String(level)
                }
            }
            ordered.append(block)
        }
        guard remaining.isEmpty, !ordered.isEmpty else { throw CocoaError(.coderInvalidValue) }
        let trailingBreak = source.blocks.last?.text.hasSuffix("\n") == true
        for i in ordered.indices {
            let needsBreak = i != ordered.count - 1 || trailingBreak
            if needsBreak && !ordered[i].text.hasSuffix("\n") { ordered[i].text.append("\n") }
            if !needsBreak && ordered[i].text.hasSuffix("\n") {
                ordered[i].text.removeLast()
                let count = ordered[i].text.utf16.count
                ordered[i].marks = ordered[i].marks.compactMap { mark in
                    var adjusted = mark
                    adjusted.length = min(mark.length, count - mark.start)
                    return adjusted.length > 0 ? adjusted : nil
                }
            }
        }
        return try JSONDecoder().decode(SemanticBlocks.self, from: JSONEncoder().encode(ordered))
    }

    private static func renderMarkdownBody(from documentJSON: [String: Any]?) -> String? {
        guard let nodes = documentJSON?["nodes"] as? [[String: Any]] else { return nil }
        var lines: [String] = []
        lines.reserveCapacity(nodes.count)
        for node in nodes {
            let kind = node["kind"] as? String ?? "paragraph"
            if kind == "heading",
               let level = node["level"] as? Int,
               let content = node["content"] as? [String: Any],
               let text = content["text"] as? String {
                let prefix = String(repeating: "#", count: max(1, min(6, level)))
                lines.append("\(prefix) \(text)")
            } else if let content = node["content"] as? [String: Any],
                      let text = content["text"] as? String {
                lines.append(text)
            } else if let source = node["source"] as? String {
                lines.append(source)
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Dedicated Haru Editor V3 Outline Navigator sidebar view (V3 Part VI, Sections 22–26).
///
/// Provides Org-mode heading visibility cycling (`Folded -> Children -> Subtree`),
/// section-focused narrowing, click-to-jump navigation, and section-level structural
/// commands (Move Up/Down, Promote, Demote) without exposing ordinary paragraph dragging.
struct OutlineNavigatorView: View {
    let noteID: String
    let revision: Int64
    let bodyText: String
    let richBlocks: SemanticBlocks?
    let document: EditorSession.DocumentState
    let typed: SemanticDocumentV3?
    var onJumpToOffset: ((Int) -> Void)? = nil
    var onApplyBody: ((String, SemanticBlocks?, SemanticDocumentV3?) -> Void)? = nil

    @StateObject private var model = OutlineNavigatorModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let narrowed = model.narrowedTitle {
                HStack(spacing: 6) {
                    Image(systemName: "scope")
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                    Text("Focused: \(narrowed)")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("Widen") { model.widen() }
                        .font(.caption.weight(.medium))
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.08), in: .rect(cornerRadius: 8))
            }

            if model.entries.isEmpty {
                Text("Add Markdown headings (#, ##, ###) to build a document outline.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                HStack {
                    Text("\(model.entries.count) sections")
                        .font(HaruTypography.sectionCaption)
                        .foregroundStyle(HaruColors.textSecondary)
                    Spacer()
                    Button {
                        model.cycleGlobalVisibility()
                    } label: {
                        Label("Cycle visibility", systemImage: "chevron.up.chevron.down")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Cycle global outline visibility (Folded / Children / Subtree)")
                }

                VStack(alignment: .leading, spacing: 4) {
                    ForEach(model.entries.filter { !$0.isHiddenByAncestor }) { entry in
                        outlineRow(entry)
                    }
                }
            }

            if let err = model.lastError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(HaruColors.validationError)
            }

            if typed != nil {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.caption2)
                    Text("V3 semantic storage active")
                        .font(.caption2)
                }
                .foregroundStyle(.secondary)
                .padding(.top, 4)
            }
        }
        .onAppear {
            model.sync(noteID: noteID, revision: revision, body: bodyText, richBlocks: richBlocks, document: document, typed: typed)
        }
        .onChange(of: revision) {
            model.sync(noteID: noteID, revision: revision, body: bodyText, richBlocks: richBlocks, document: document, typed: typed)
        }
        .onChange(of: bodyText) {
            model.sync(noteID: noteID, revision: revision, body: bodyText, richBlocks: richBlocks, document: document, typed: typed)
        }
    }

    private func outlineRow(_ entry: OutlineNavigatorModel.Entry) -> some View {
        HStack(spacing: 6) {
            Button {
                model.cycleVisibility(headingID: entry.id)
            } label: {
                Image(systemName: disclosureSymbol(for: entry.visibility))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(entry.visibility == .subtree ? Color.secondary : Color.accentColor)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(.plain)

            Button {
                onJumpToOffset?(entry.utf16Offset)
            } label: {
                Text(entry.title)
                    .font(
                        entry.level == 1
                            ? .callout.weight(.semibold)
                            : entry.level == 2 ? .callout : .caption
                    )
                    .foregroundStyle(entry.level <= 2 ? Color.primary : Color.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            if entry.isNarrowedRoot {
                Image(systemName: "scope")
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.leading, CGFloat(max(0, entry.level - 1)) * 12)
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(
            entry.isNarrowedRoot
                ? Color.accentColor.opacity(0.10)
                : HaruColors.primaryTone(opacity: 0.03),
            in: .rect(cornerRadius: 6)
        )
        .contextMenu {
            Button(entry.isNarrowedRoot ? "Show full document" : "Focus section (Narrow)") {
                model.toggleNarrow(headingID: entry.id)
            }
            Divider()
            Button("Move section up") {
                if let updated = model.applyOutlineCommand("MoveUp", headingID: entry.id) {
                    onApplyBody?(updated, model.nativeBlocks, model.committedPayload)
                }
            }
            Button("Move section down") {
                if let updated = model.applyOutlineCommand("MoveDown", headingID: entry.id) {
                    onApplyBody?(updated, model.nativeBlocks, model.committedPayload)
                }
            }
            Button("Promote section") {
                if let updated = model.applyOutlineCommand("Promote", headingID: entry.id) {
                    onApplyBody?(updated, model.nativeBlocks, model.committedPayload)
                }
            }
            Button("Demote section") {
                if let updated = model.applyOutlineCommand("Demote", headingID: entry.id) {
                    onApplyBody?(updated, model.nativeBlocks, model.committedPayload)
                }
            }
        }
    }

    private func disclosureSymbol(for visibility: SectionVisibility) -> String {
        switch visibility {
        case .folded: return "chevron.right"
        case .children: return "chevron.down.circle"
        case .subtree: return "chevron.down"
        }
    }
}
