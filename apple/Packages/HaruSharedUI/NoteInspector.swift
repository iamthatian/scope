#if NOTES
  import SwiftUI

  private final class MetadataDraft: ObservableObject {
    @Published var aliases: String
    @Published var properties: [NoteProperty]
    @Published var related = NoteRelations()
    init(_ row: Note) {
      aliases = (row.aliases ?? []).joined(separator: "\n")
      properties = row.properties ?? []
    }
    struct Payload: Encodable {
      let aliases: [String]
      let properties: [NoteProperty]
    }
    func encoded() throws -> String {
      let fields = Payload(
        aliases: aliases.split(whereSeparator: \.isNewline).map {
          $0.trimmingCharacters(in: .whitespaces)
        }, properties: properties)
      return String(decoding: try JSONEncoder().encode(fields), as: UTF8.self)
    }
  }

  private enum NoteSidebarTab: String, CaseIterable, Hashable {
    case details = "Details"
    case outline = "Outline"
    case graph = "Graph"
  }

  private struct OutlineHeading: Identifiable {
    let id: Int
    let level: Int
    let title: String
  }

  struct NoteInspector: View {
    @ObservedObject var w: Notebook
    let row: Note
    var onClose: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @GraphState private var graph = false
    @GraphState private var tab: NoteSidebarTab = .details
    @StateObject private var draft: MetadataDraft
    init(w: Notebook, row: Note, onClose: (() -> Void)? = nil) {
      self.w = w
      self.row = row
      self.onClose = onClose
      _draft = StateObject(wrappedValue: MetadataDraft(row))
    }

    private var hasChanges: Bool {
      draft.properties != (row.properties ?? [])
        || draft.aliases != (row.aliases ?? []).joined(separator: "\n")
    }

    private var headings: [OutlineHeading] {
      var result: [OutlineHeading] = []
      let lines = row.body.components(separatedBy: .newlines)
      for (index, raw) in lines.enumerated() {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#") else { continue }
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { continue }
        let rest = trimmed.dropFirst(hashes).trimmingCharacters(in: .whitespaces)
        guard !rest.isEmpty else { continue }
        result.append(OutlineHeading(id: index, level: hashes, title: rest))
      }
      return result
    }

    var body: some View {
      Group {
        if let onClose {
          dockedInspector(onClose: onClose)
        } else {
          NavigationStack {
            VStack(spacing: 0) {
              HaruSegmentedTabs(
                items: NoteSidebarTab.allCases.map { .init($0, title: $0.rawValue) },
                selection: $tab,
                tint: Kind.notes.tint,
                expand: true
              )
              .padding(.horizontal, 14)
              .padding(.vertical, 10)
              Divider()
              inspectorContent
            }
            .navigationTitle("Note details")
            .toolbar {
              ToolbarItem(placement: .cancellationAction) { HaruButton("Close") { dismiss() } }
              if hasChanges {
                ToolbarItem(placement: .confirmationAction) { HaruButton("Save") { save(nil) } }
              }
            }
          }
          #if os(macOS)
            .frame(minWidth: 380, idealWidth: 420, minHeight: 460, idealHeight: 560)
          #endif
        }
      }
      .haruDomainTheme(.notes)
      .haruPresentationScope()
      .sheet(isPresented: $graph) {
        GraphSheet(w: w, focus: row.id, projection: .backlinks).haruTooltipHost()
      }
      .onAppear { loadRelated() }
      .onChange(of: row.revision) { loadRelated() }
    }

    private func dockedInspector(onClose: @escaping () -> Void) -> some View {
      VStack(spacing: 0) {
        ContextHeader(
          items: NoteSidebarTab.allCases.map { .init($0, title: $0.rawValue) },
          selection: $tab,
          tint: Kind.notes.tint,
          onClose: onClose
        )

        inspectorContent
      }
    }

    private var inspectorContent: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          switch tab {
          case .details:
            detailsTab
          case .outline:
            outlineTab
          case .graph:
            graphTab
          }

          if let error = w.error {
            Text(error).font(.caption).foregroundStyle(HaruColors.validationError)
          }
        }
        .padding(14)
      }
    }

    private var detailsTab: some View {
      VStack(alignment: .leading, spacing: 14) {
        // Summary card
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(row.name).font(.headline).lineLimit(2)
            Spacer(minLength: 4)
            if hasChanges {
              HaruButton("Save") { save(nil) }
                .buttonStyle(.haru(.primary, scale: .compact))
            }
          }
          HStack(spacing: 10) {
            Label(
              row.modified.formatted(date: .abbreviated, time: .shortened),
              systemImage: "clock"
            )
            if let stats = Writing.statistics(row.body) {
              Text("·")
              Text("\(stats.words) words")
            }
          }
          .font(.caption)
          .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Paper(), in: .rect(cornerRadius: 10))
        .overlay(
          RoundedRectangle(cornerRadius: 10).stroke(HaruColors.primaryTone(opacity: 0.07), lineWidth: 1)
        )

        VStack(alignment: .leading, spacing: 6) {
          Text("Aliases")
            .font(HaruTypography.sectionCaption)
            .foregroundStyle(HaruColors.textSecondary)
          HaruExpandingTextField(
            title: "Aliases",
            text: $draft.aliases,
            placeholder: "One name per line",
            variant: .subtle,
            lineLimit: 2...5
          )
        }

        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text("Properties")
              .font(HaruTypography.sectionCaption)
              .foregroundStyle(HaruColors.textSecondary)
            Spacer()
            Button {
              draft.properties.append(NoteProperty())
            } label: {
              Label("Add", systemImage: "plus")
            }
            .buttonStyle(.haru(.ghost, scale: .compact))
            .haruTooltip(String(localized: "Add"))
          }

          if draft.properties.isEmpty {
            Text("No custom properties yet.")
              .font(HaruTypography.supporting)
              .foregroundStyle(HaruColors.textTertiary)
          }

          let typeOptions: [HaruSelectionOption<String>] = [
            .init(id: "text", title: "Text", systemImage: "text.alignleft"),
            .init(id: "number", title: "Number", systemImage: "number"),
            .init(id: "date", title: "Date", systemImage: "calendar"),
            .init(id: "reference", title: "Note", systemImage: "doc.text"),
          ]
          let noteRefOptions: [HaruSelectionOption<String>] = w.items
            .filter { $0.id != row.id && !$0.trashed }
            .map { note in
              HaruSelectionOption(
                id: note.id.uuidString,
                title: note.name,
                systemImage: "doc.text"
              )
            }

          ForEach($draft.properties) { $prop in
            VStack(alignment: .leading, spacing: 6) {
              HStack(spacing: 6) {
                HaruTextField(
                  title: "Property name",
                  text: $prop.name,
                  placeholder: "Name",
                  variant: .subtle,
                  scale: .compact
                )
                HaruSelect(
                  label: "Type",
                  selection: prop.kind,
                  options: typeOptions,
                  variant: .subtle,
                  scale: .compact,
                  popoverID: "note-prop-type-\(prop.id)",
                  popoverWidth: 160
                ) { nextKind in
                  if prop.kind != nextKind {
                    prop.kind = nextKind
                    prop.value = ""
                  }
                }
                HaruIconButton(
                  systemImage: "minus.circle",
                  label: "Remove property",
                  scale: .compact
                ) {
                  draft.properties.removeAll { $0.id == prop.id }
                }
              }
              if prop.kind == "reference" {
                HaruReferencePicker(
                  label: "Referenced note",
                  selection: prop.value.isEmpty ? nil : prop.value,
                  options: noteRefOptions,
                  placeholder: "Choose a note…",
                  searchPlaceholder: "Search notes…",
                  variant: .subtle,
                  scale: .compact,
                  popoverID: "note-prop-ref-\(prop.id)",
                  expand: true,
                  onClear: { prop.value = "" }
                ) { chosenID in
                  prop.value = chosenID
                }
              } else if prop.kind == "date" {
                HaruDatePicker(
                  label: prop.name.isEmpty ? "Date" : prop.name,
                  date: HaruDateInputParser.parse(prop.value),
                  placeholder: "YYYY-MM-DD",
                  variant: .subtle,
                  scale: .compact,
                  popoverID: "note-prop-date-\(prop.id)",
                  onClear: { prop.value = "" }
                ) { date in
                  let comps = Calendar.current.dateComponents([.year, .month, .day], from: date)
                  if let y = comps.year, let m = comps.month, let d = comps.day {
                    prop.value = String(format: "%04d-%02d-%02d", y, m, d)
                  }
                }
              } else {
                HaruTextField(
                  title: prop.name.isEmpty ? "Value" : prop.name,
                  text: $prop.value,
                  placeholder: prop.kind == "number" ? "0" : "Value",
                  variant: .subtle,
                  scale: .compact
                )
              }
            }
            .padding(8)
            .background(HaruColors.surfaceBase, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(HaruColors.borderSubtle, lineWidth: 0.75)
            )
          }
        }
      }
    }

    private var outlineTab: some View {
      VStack(alignment: .leading, spacing: 6) {
        if headings.isEmpty {
          Text("Add Markdown headings (#, ##, ###) to build a document outline.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
        } else {
          ForEach(headings) { item in
            HStack(spacing: 6) {
              Text(item.title)
                .font(
                  item.level == 1
                    ? .callout.weight(.semibold)
                    : item.level == 2 ? .callout : .caption
                )
                .foregroundStyle(item.level <= 2 ? .primary : .secondary)
                .lineLimit(2)
              Spacer()
            }
            .padding(.leading, CGFloat(max(0, item.level - 1)) * 12)
            .padding(.vertical, 4)
            .padding(.horizontal, 8)
            .background(HaruColors.primaryTone(opacity: 0.03), in: .rect(cornerRadius: 6))
          }
        }
      }
    }

    private var graphTab: some View {
      VStack(alignment: .leading, spacing: 12) {
        Button {
          graph = true
        } label: {
          Label("Open connection graph", systemImage: "point.3.connected.trianglepath.dotted")
            .font(.callout.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(Kind.notes.tint.opacity(0.12), in: .rect(cornerRadius: 8))
            .foregroundStyle(Kind.notes.tint)
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Open connection graph"))

        if draft.related.incoming.isEmpty && draft.related.outgoing.isEmpty
          && draft.related.mentions.isEmpty && draft.related.duplicates.isEmpty
        {
          Text("Link notes with [[ to see backlinks and references here.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
        }

        related("Backlinks", icon: "arrow.down.left", draft.related.incoming)
        related("Referenced notes", icon: "arrow.up.right", draft.related.outgoing)
        related("Unlinked mentions", icon: "text.magnifyingglass", draft.related.mentions)
        related("Duplicate notes", icon: "doc.on.doc", draft.related.duplicates)
      }
    }

    private func loadRelated() {
      do {
        let req = try Storage.Request(.notes, .related(id: row.id.uuidString))
        draft.related =
          try Storage.perform(req, as: NoteRelations.self).rows?.first ?? NoteRelations()
      } catch { w.error = error.localizedDescription }
    }

    private func save(_ next: Note?) {
      do {
        if hasChanges {
          guard w.organize([row], "metadata", data: try draft.encoded()) else { return }
        }
        if onClose == nil { dismiss() }
        if let next { w.reveal(next) }
      } catch { w.error = error.localizedDescription }
    }

    @ViewBuilder func related(_ title: String, icon: String, _ ids: [UUID]) -> some View {
      if !ids.isEmpty {
        VStack(alignment: .leading, spacing: 5) {
          Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          VStack(spacing: 4) {
            ForEach(ids, id: \.self) { id in
              if let note = w.item(id) {
                Button {
                  save(note)
                } label: {
                  HStack(spacing: 8) {
                    Image(systemName: icon).font(.caption).foregroundStyle(Kind.notes.tint)
                    Text(note.name).font(.callout).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                  }
                  .padding(.horizontal, 10).padding(.vertical, 7)
                  .background(Paper(), in: .rect(cornerRadius: 8))
                  .overlay(
                    RoundedRectangle(cornerRadius: 8).stroke(HaruColors.primaryTone(opacity: 0.07), lineWidth: 1)
                  )
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .haruTooltip(note.name)
              }
            }
          }
        }
      }
    }
  }

#endif
