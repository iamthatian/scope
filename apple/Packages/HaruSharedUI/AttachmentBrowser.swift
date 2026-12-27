import SwiftUI

private final class FileSearch: ObservableObject {
  @Published var editing = false
  @Published var draft = ""
  var key = ""
  @Published var query = ""
  @Published var busy: String?
  @Published var message: String?
  @Published var recognized = [String: String]()
  var job: Task<Void, Never>?
}
struct AttachmentBrowser<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let open: (Record) -> Void
  @StateObject private var state = FileSearch()
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      VStack(alignment: .leading) {
        Text(
          "Recognize text on this device in images and PDFs up to 100 pages. Indexed text stays in this library."
        ).font(.caption).foregroundStyle(.secondary)
        if let message = state.message { Text(message).font(.caption) }
        List {
          ForEach(library.items.filter { !$0.trashed && $0.body.contains("](haru-file:") }) { row in
            ForEach(Writing.spans(row.body).filter { $0.fileKey != nil }, id: \.start) { span in
              if let key = span.fileKey {
                file(row, span: span, key: key)
              }
            }
          }
        }
      }.buttonStyle(.borderless).padding().navigationTitle("Attachments").searchable(
        text: $state.query, prompt: "Filename or indexed text"
      )
      .toolbar { Button("Done") { dismiss() } }
    }
    #if os(macOS)
      .frame(width: 540, height: 500)
    #endif
    .sheet(isPresented: $state.editing) {
      NavigationStack {
        VStack(alignment: .leading) {
          Text("This text is searchable on this device wherever the attachment appears.").font(
            .caption)
          TextEditor(text: $state.draft).frame(minHeight: 200)
          if let message = state.message { Text(message).foregroundStyle(.red) }
        }.padding().navigationTitle("Attachment text").toolbar {
          ToolbarItem(placement: .cancellationAction) { Button("Cancel") { state.editing = false } }
          ToolbarItem(placement: .confirmationAction) {
            Button("Save") {
              store(state.draft, state.key)
              if state.message == nil { state.editing = false }
            }
          }
        }
      }
      #if os(macOS)
        .frame(width: 440, height: 360)
      #endif
    }
    .onAppear {
      for row in library.items where !row.trashed && row.body.contains("](haru-file:") {
        for key in Writing.spans(row.body).compactMap(\.fileKey) {
          do {
            var req = try Storage.Request(library.kind, "recognized")
            req.name = key
            state.recognized[key] = try Storage.perform(req, as: String.self).name
          } catch { state.message = error.localizedDescription }
        }
      }
    }.onDisappear { state.job?.cancel() }
  }
  @ViewBuilder private func file(_ row: Record, span: Writing.Span, key: String) -> some View {
    let filename = span.fileName(in: row.body) ?? "Attachment"
    let text = state.recognized[key] ?? ""
    if state.query.isEmpty || Writing.occurrence(state.query, in: filename + "\n" + text) != nil {
      VStack(alignment: .leading) {
        HStack {
          Button(filename) {
            dismiss()
            open(row)
          }.buttonStyle(.plain).lineLimit(1)
          Spacer()
          if state.busy == key {
            ProgressView().controlSize(.small)
          } else if text.isEmpty {
            Button("Recognize text") { recognize(key, row) }.disabled(state.busy != nil)
          } else {
            Button("Remove index") { store("", key) }
          }
          Button("Edit indexed text", systemImage: "pencil") {
            state.key = key
            state.draft = text
            state.message = nil
            state.editing = true
          }.labelStyle(.iconOnly).disabled(state.busy != nil)
          AttachmentTools(library: library, row: row, insert: { _, _ in }, single: span)
        }
        Text(row.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        if !text.isEmpty {
          Text(verbatim: text.passage(matching: state.query)).lineLimit(3).textSelection(.enabled)
        }
      }
    }
  }
  private func store(_ text: String, _ key: String) {
    do {
      var req = try Storage.Request(library.kind, "recognize")
      req.name = key
      req.data = text
      _ = try Storage.perform(req, as: String.self)
      state.message = nil
      state.recognized[key] = text
      library.refreshSearch()
      library.objectWillChange.send()
    } catch { state.message = error.localizedDescription }
  }
  private func recognize(_ key: String, _ row: Record) {
    do {
      let data = try library.file(key, for: row.id)
      state.busy = key
      state.message = nil
      state.job = Task {
        defer { state.busy = nil }
        do {
          let work = Task.detached(priority: .utility) { try TextRecognition.extract(data) }
          let text = try await withTaskCancellationHandler(
            operation: { try await work.value }, onCancel: { work.cancel() })
          try Task.checkCancellation()
          if text.isEmpty { state.message = "No text recognized." } else { store(text, key) }
        } catch { state.message = error.localizedDescription }
      }
    } catch { state.message = error.localizedDescription }
  }
}
