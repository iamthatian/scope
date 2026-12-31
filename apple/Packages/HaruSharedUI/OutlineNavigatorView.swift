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

    let session: EditorSession
    private var lastLoadedKey: String = ""

    init(executor: @escaping EditorSession.RustExecutor = { haruCommand(input: $0) }) {
        self.session = EditorSession(executor: executor)
    }

    /// Synchronizes the Rust V3 `EditorSession` from a live note's body/blocks.
    func sync(noteID: String, revision: Int64, body: String, richBlocks: SemanticBlocks?) {
        let key = "\(noteID):\(revision):\(body.utf16.count)"
        guard key != lastLoadedKey else { return }
        lastLoadedKey = key
        lastError = nil

        let blocksJSON = Self.v2BlockDictionaries(body: body, richBlocks: richBlocks)
        do {
            _ = try session.loadFromV2Blocks(blocksJSON)
            session.rebuildProjection()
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
            _ = try session.applyOutlineCommand([opName: headingID])
            session.rebuildProjection()
            rebuildEntries()
            return Self.renderMarkdownBody(from: session.documentJSON)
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
            let offset = session.projection.nativeOffset(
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

    /// Converts live `SemanticBlocks` (or plain Markdown text) into V2 block JSON for Rust `migrateV2`.
    private static func v2BlockDictionaries(body: String, richBlocks: SemanticBlocks?) -> [[String: Any]] {
        if let richBlocks, !richBlocks.blocks.isEmpty {
            return richBlocks.blocks.map { block in
                let marks: [[String: Any]] = block.marks.map { m in
                    ["kind": m.kind, "start": m.start, "length": m.length, "value": m.value]
                }
                return [
                    "id": block.id,
                    "kind": block.kind.rawValue,
                    "text": block.text,
                    "marks": marks,
                    "objects": [] as [[String: Any]],
                ]
            }
        }
        let lines = body.components(separatedBy: .newlines)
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
    var onJumpToOffset: ((Int) -> Void)? = nil
    var onApplyBody: ((String) -> Void)? = nil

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

            if HaruEditorV3Flags.storageV3Enabled {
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
            model.sync(noteID: noteID, revision: revision, body: bodyText, richBlocks: richBlocks)
        }
        .onChange(of: revision) {
            model.sync(noteID: noteID, revision: revision, body: bodyText, richBlocks: richBlocks)
        }
        .onChange(of: bodyText) {
            model.sync(noteID: noteID, revision: revision, body: bodyText, richBlocks: richBlocks)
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
                    onApplyBody?(updated)
                }
            }
            Button("Move section down") {
                if let updated = model.applyOutlineCommand("MoveDown", headingID: entry.id) {
                    onApplyBody?(updated)
                }
            }
            Button("Promote section") {
                if let updated = model.applyOutlineCommand("Promote", headingID: entry.id) {
                    onApplyBody?(updated)
                }
            }
            Button("Demote section") {
                if let updated = model.applyOutlineCommand("Demote", headingID: entry.id) {
                    onApplyBody?(updated)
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
