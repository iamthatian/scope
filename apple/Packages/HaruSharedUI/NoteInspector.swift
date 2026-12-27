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
  struct NoteInspector: View {
    @ObservedObject var w: Notebook
    let row: Note
    @Environment(\.dismiss) private var dismiss
    @StateObject private var draft: MetadataDraft
    init(w: Notebook, row: Note) {
      self.w = w
      self.row = row
      _draft = StateObject(wrappedValue: MetadataDraft(row))
    }
    var body: some View {
      NavigationStack {
        Form {
          Section("Aliases") {
            TextField("One name per line", text: $draft.aliases, axis: .vertical).lineLimit(2...6)
          }
          Section("Properties") {
            ForEach($draft.properties) { $prop in
              VStack {
                HStack {
                  TextField("Name", text: $prop.name)
                  Picker("Type", selection: $prop.kind) {
                    Text("Text").tag("text")
                    Text("Number").tag("number")
                    Text("Date").tag("date")
                    Text("Note").tag("reference")
                  }.labelsHidden().onChange(of: prop.kind) { prop.value = "" }
                  Button(role: .destructive) {
                    draft.properties.removeAll { $0.id == prop.id }
                  } label: {
                    Image(systemName: "minus.circle")
                  }
                }
                if prop.kind == "reference" {
                  Picker("Reference", selection: $prop.value) {
                    Text("Choose a note").tag("")
                    ForEach(w.items.filter { $0.id != row.id && !$0.trashed }) { note in
                      Text(note.name).tag(note.id.uuidString)
                    }
                  }
                } else {
                  TextField(prop.kind == "date" ? "YYYY-MM-DD" : "Value", text: $prop.value)
                }
              }
            }
            Button("Add property") { draft.properties.append(NoteProperty()) }
          }
          if !draft.related.incoming.isEmpty || !draft.related.outgoing.isEmpty {
            Section("Local graph") {
              NoteGraph(w: w, center: row, links: draft.related, open: save)
            }
          }
          related("Unlinked mentions", draft.related.mentions)
          related("Backlinks", draft.related.incoming)
          related("Referenced notes", draft.related.outgoing)
          related("Duplicate notes", draft.related.duplicates)
          if let error = w.error { Text(error).foregroundStyle(.red) }
        }.formStyle(.grouped).navigationTitle("Note details").toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
          ToolbarItem(placement: .confirmationAction) { Button("Save") { save(nil) } }
        }
      }
      #if os(macOS)
        .frame(width: 460, height: 540)
      #endif
      .onAppear {
        do {
          var req = try Storage.Request(.notes, "related")
          req.id = row.id
          draft.related =
            try Storage.perform(req, as: NoteRelations.self).rows?.first ?? NoteRelations()
        } catch { w.error = error.localizedDescription }
      }
    }
    private func save(_ next: Note?) {
      do {
        if draft.properties != (row.properties ?? [])
          || draft.aliases != (row.aliases ?? []).joined(separator: "\n")
        {
          guard w.organize([row], "metadata", data: try draft.encoded()) else { return }
        }
        dismiss()
        if let next { w.reveal(next) }
      } catch { w.error = error.localizedDescription }
    }
    @ViewBuilder func related(_ title: String, _ ids: [UUID]) -> some View {
      if !ids.isEmpty {
        Section(title) {
          ForEach(ids, id: \.self) { id in
            if let note = w.item(id) { Button(note.name) { save(note) } }
          }
        }
      }
    }
  }

  private struct NoteGraph: View {
    let w: Notebook
    let center: Note
    let links: NoteRelations
    let open: (Note?) -> Void
    var body: some View {
      let nodes = Set(links.incoming + links.outgoing).compactMap { w.item($0) }.sorted {
        $0.name < $1.name
      }
      let height = CGFloat(max(120, 44 * nodes.count))
      return HStack(spacing: 0) {
        Text(center.name).lineLimit(3).frame(maxWidth: .infinity)
        Canvas { context, size in
          for (i, note) in nodes.enumerated() {
            let start = CGPoint(x: 1, y: size.height / 2)
            let end = CGPoint(
              x: size.width - 1, y: (CGFloat(i) + 0.5) * size.height / CGFloat(nodes.count))
            var path = Path()
            path.move(to: start)
            path.addLine(to: end)
            func arrow(_ at: CGPoint, _ direction: CGFloat) {
              let slope = atan2(end.y - start.y, end.x - start.x)
              for angle in [slope - 0.5, slope + 0.5] {
                path.move(to: at)
                path.addLine(
                  to: CGPoint(
                    x: at.x + direction * 8 * cos(angle), y: at.y + direction * 8 * sin(angle)))
              }
            }
            if links.incoming.contains(note.id) { arrow(start, 1) }
            if links.outgoing.contains(note.id) { arrow(end, -1) }
            context.stroke(path, with: .color(.secondary), lineWidth: 1.3)
          }
        }.frame(width: 70)
        VStack(spacing: 0) {
          ForEach(nodes) { note in
            Button(note.name) { open(note) }.lineLimit(1).frame(
              maxWidth: .infinity, maxHeight: .infinity)
          }
        }
      }.frame(height: height)
    }
  }
#endif
