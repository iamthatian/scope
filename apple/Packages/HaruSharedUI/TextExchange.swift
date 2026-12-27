import SwiftUI
import UniformTypeIdentifiers

private final class ExchangeState: ObservableObject {
  @Published var pending = [URL]()
  @Published var shared: URL?
  @Published var capture = TextCapture()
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
  var transfer = false
  let rows: [Record]
  let open: (Record) -> Void
  @StateObject private var state = ExchangeState()
  @FocusState private var capturing: Bool
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      Form {
        if !transfer {
          if !state.pending.isEmpty {
            Section("Shared drafts") {
              ForEach(state.pending, id: \.self) { file in
                HStack {
                  Button(
                    state.shared == file
                      ? "Editing draft" : "Review draft " + String(file.lastPathComponent.prefix(6))
                  ) {
                    do {
                      if file.pathExtension == "draft" {
                        guard let inbox = ShareInbox(app: w.kind.rawValue) else { throw CocoaError(.fileReadNoPermission) }
                        state.capture = TextCapture(body: try inbox.read(file))
                      } else {
                        state.capture = TextCapture(body: try TextCapture.read([file])[0].body)
                      }
                      state.shared = file
                    } catch { state.message = error.localizedDescription }
                  }.disabled(
                    !state.capture.body.isEmpty || !state.capture.title.isEmpty
                      || !state.capture.source.isEmpty)
                  Spacer()
                  Button("Discard", role: .destructive) {
                    do {
                      try FileManager.default.removeItem(at: file)
                      state.pending.removeAll { $0 == file }
                      if state.shared == file {
                        state.shared = nil
                        state.capture = TextCapture()
                      }
                    } catch { state.message = error.localizedDescription }
                  }
                }.buttonStyle(.borderless)
              }
            }
          }
          Section("Capture") {
            Picker("Destination", selection: $state.destination) {
              Text("New " + w.kind.singular).tag(nil as UUID?)
              ForEach(w.items.filter { !$0.trashed }) { item in
                Text(item.name + "  " + String(item.body.prefix(22))).tag(Optional(item.id))
              }
            }
            TextEditor(text: $state.capture.body).frame(minHeight: 120)
              .focused($capturing).accessibilityLabel("Text to capture")
            DisclosureGroup("Details") {
              if state.destination == nil && w.kind != .journal {
                TextField("Title", text: $state.capture.title)
              }
              TextField("Source URL (optional)", text: $state.capture.source)
            }
            Button(state.destination == nil ? "Save" : "Append") {
              do { try save([state.capture], shared: state.shared) } catch {
                state.message = error.localizedDescription
              }
            }.keyboardShortcut(.return, modifiers: .command).disabled(
              state.capture.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          }
        } else {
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
                  : "Choose Day One or Diarium JSON, or Apple Journal HTML files in a folder with YYYY-MM-DD filenames. Dates without time zones in JSON use UTC."
              ).font(.caption)
              Text(
                "Choose the extracted folder to include linked media. Imports create new items. Keep the original for tags, layout and cross-links. Up to 32 MiB of text and 64 MiB of linked media, with 32 MiB per file."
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
        }
        if let message = state.message { Text(message).foregroundStyle(.red) }
      }.formStyle(.grouped).disabled(state.busy).navigationTitle(
        transfer ? "Import and export" : "Quick capture"
      )
      .toolbar { Button("Done") { dismiss() } }
    }
    #if os(macOS)
      .frame(width: 500, height: transfer ? 560 : 410)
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
    .onAppear {
      guard !transfer else { return }
      capturing = true
      #if HARU_APP_GROUPS && !HARU_LIVE_TEST
        do { state.pending = try ShareInbox(app: w.kind.rawValue)?.pending() ?? [] } catch {
          state.message = error.localizedDescription
        }
      #endif
    }
    .interactiveDismissDisabled(state.busy || !state.capture.body.isEmpty)
  }
  func save(_ batch: [TextCapture], shared: URL? = nil) throws {
    let dest = w.item(state.destination)
    guard state.destination == nil || dest != nil else { throw CocoaError(.fileNoSuchFile) }
    let first = try w.captureText(batch, append: dest)
    if let shared {
      do { try FileManager.default.removeItem(at: shared) } catch {
        w.error = "Saved, but the shared draft could not be removed."
      }
    }
    dismiss()
    open(first)
  }
}
