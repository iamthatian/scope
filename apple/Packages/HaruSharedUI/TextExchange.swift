import SwiftUI
import UniformTypeIdentifiers

private final class ExchangeState: ObservableObject {
  @Published var destination: UUID?
  @Published var migrating = false
  @Published var importing = false
  @Published var exporting = false
  @Published var message: String?
  @Published var busy = false
  var document: MarkdownBundle?
}
struct TextExchange<Record: Entity>: View {
  @ObservedObject var w: Library<Record>
  let rows: [Record]
  let open: (Record) -> Void
  @StateObject private var state = ExchangeState()
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      Form {
        Section("Import files") {
          Picker("Destination", selection: $state.destination) {
            Text("Separate items").tag(nil as UUID?)
            ForEach(w.items.filter { !$0.trashed }) { item in
              Text(item.name).tag(Optional(item.id))
            }
          }
          Text(
            "Import Markdown, text or HTML. Files become separate items unless you choose an existing destination. Up to 32 MiB per batch."
          ).font(.caption)
          Button("Choose files…") { state.importing = true }
        }
        if w.kind != .tasks {
          Section("Import from another app") {
            Text(
              w.kind == .notes
                ? "Choose an Evernote ENEX file or a folder of Apple Notes exports or Obsidian Markdown. Folder paths become titles."
                : "Choose the extracted Day One or Apple Journal folder, including its media. For Diarium, export JSON with separate attachments and choose the folder containing both the JSON and media. Dates without time zones in JSON use UTC."
            ).font(.caption)
            Text(
              "Imports create new items. Choose the whole export folder for linked media. Keep the original for tags, layout and cross-links. Up to 32 MiB of text and 64 MiB of linked media, with 32 MiB per file."
            ).font(.caption)
            Button("Choose export…") { state.migrating = true }
          }
        }
        Section("Markdown") {
          Text("Includes linked files. Anyone with the exported folder can read them.").font(
            .caption)
          Button("Export \(rows.count) with attachments…") {
            do {
              state.document = try w.markdown(rows)
              state.exporting = true
            } catch { state.message = error.localizedDescription }
          }.disabled(rows.isEmpty)
        }
        Section("Print and PDF") { PrintExport(rows: rows) }
        if let message = state.message { Text(message).foregroundStyle(.red) }
      }.formStyle(.grouped).disabled(state.busy).navigationTitle(
        "Import and export"
      )
      .toolbar { Button("Done") { dismiss() } }
    }
    #if os(macOS)
      .frame(width: 500, height: 560)
    #endif
    .fileImporter(
      isPresented: $state.importing,
      allowedContentTypes: [.plainText, .html, UTType(filenameExtension: "md") ?? .text],
      allowsMultipleSelection: state.destination == nil
    ) { result in
      state.busy = true
      Task {
        defer { state.busy = false }
        do {
          let urls = try result.get()
          let captures = try await Task.detached { try TextCapture.read(urls) }.value
          try save(captures)
        } catch { state.message = error.localizedDescription }
      }
    }
    .fileImporter(
      isPresented: $state.migrating,
      allowedContentTypes: [
        .folder, w.kind == .journal ? .json : UTType(filenameExtension: "enex") ?? .data,
      ]
    ) { result in
      state.busy = true
      let kind = w.kind
      Task {
        defer { state.busy = false }
        do {
          let url = try result.get()
          let batch = try await Task.detached { try TextCapture.migration(url, kind: kind) }.value
          let first = try w.captureText(batch)
          dismiss()
          open(first)
        } catch { state.message = error.localizedDescription }
      }
    }
    .fileExporter(
      isPresented: $state.exporting, document: state.document, contentType: .folder,
      defaultFilename: "Haru " + w.kind.rawValue
    ) { result in
      state.document = nil
      if case .failure(let error) = result { state.message = error.localizedDescription }
    }
    .interactiveDismissDisabled(state.busy)
  }
  func save(_ batch: [TextCapture]) throws {
    let dest = w.item(state.destination)
    guard state.destination == nil || dest != nil else { throw CocoaError(.fileNoSuchFile) }
    let first = try w.captureText(batch, append: dest)
    dismiss()
    open(first)
  }
}
