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

    private let executor: EditorSession.RustExecutor

    init(document: EditorSession.DocumentState,
         executor: @escaping EditorSession.RustExecutor = { haruCommand(input: $0) }) {
        self.executor = executor
        self.session = EditorSession(document: document, executor: executor)
    }

    /// Synchronizes the Rust V3 `EditorSession` from a live note's body/blocks.
    func sync(noteID: String, revision: Int64, body: String, richBlocks: SemanticBlocks?,
              document: EditorSession.DocumentState, typed: SemanticDocumentV3? = nil) {
        if document !== session.document {
            session = EditorSession(document: document, executor: executor)
        }
        lastError = nil
        committedPayload = nil
        nativeBlocks = nil
        narrowedTitle = nil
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
    /// and publishes the native projection only after Rust validates the result.
    func applyOutlineCommand(_ opName: String, headingID: String) -> String? {
        lastError = nil
        do {
            guard let original = session.documentJSON, session.projectedRevision == session.revision
            else { throw CocoaError(.coderInvalidValue) }
            let draft = session.draftForNativeInput()
            try draft.install(original, revision: session.revision)
            _ = try draft.applyOutlineCommand([opName: headingID])
            guard let json = draft.documentJSON else { throw CocoaError(.coderReadCorrupt) }
            let typed = try SemanticDocumentV3(validating: json)
            guard nativeBlocks != nil else { throw CocoaError(.coderReadCorrupt) }
            let projection = try typed.nativeProjection(using: executor)
            let result = projection.body
            let nextBlocks = projection.blocks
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

    @StateObject private var model: OutlineNavigatorModel

    init(noteID: String, revision: Int64, bodyText: String, richBlocks: SemanticBlocks?,
         document: EditorSession.DocumentState, typed: SemanticDocumentV3?,
         onJumpToOffset: ((Int) -> Void)? = nil,
         onApplyBody: ((String, SemanticBlocks?, SemanticDocumentV3?) -> Void)? = nil) {
        self.noteID = noteID
        self.revision = revision
        self.bodyText = bodyText
        self.richBlocks = richBlocks
        self.document = document
        self.typed = typed
        self.onJumpToOffset = onJumpToOffset
        self.onApplyBody = onApplyBody
        _model = StateObject(wrappedValue: OutlineNavigatorModel(document: document))
    }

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
        .onChange(of: ObjectIdentifier(document), initial: true) { synchronize() }
        .onChange(of: noteID) { synchronize() }
        .onChange(of: revision) { synchronize() }
        .onChange(of: bodyText) { synchronize() }
    }

    private func synchronize() {
        model.sync(noteID: noteID, revision: revision, body: bodyText,
                   richBlocks: richBlocks, document: document, typed: typed)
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

private extension SemanticDocumentV3 {
    struct ProjectionRequest: Encodable {
        let action = "editorV3"
        let op = "nativeProjection"
        let doc: SemanticDocumentV3
    }

    struct NativeProjection: Decodable {
        let body: String
        let blocks: SemanticBlocks
    }

    @MainActor
    func nativeProjection(using execute: EditorSession.RustExecutor) throws -> NativeProjection {
        let request = try JSONEncoder().encode(ProjectionRequest(doc: self))
        let response = execute(String(decoding: request, as: UTF8.self))
        let projection = try JSONDecoder().decode(NativeProjection.self, from: Data(response.utf8))
        guard projection.blocks.blocks.map(\.text).joined().utf8.elementsEqual(projection.body.utf8)
        else { throw CocoaError(.coderReadCorrupt) }
        return projection
    }
}
