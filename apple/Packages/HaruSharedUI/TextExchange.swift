import SwiftUI
import UniformTypeIdentifiers

extension MarkdownBundle: FileDocument {
  static var readableContentTypes: [UTType] { [.folder] }
  init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { folder() }
}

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
  enum Mode { case both, importing, exporting }
  var mode: Mode = .both
  let open: (Record) -> Void
  @StateObject private var state = ExchangeState()
  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 24) {
          if mode != .exporting {
            SettingsSection(title: "Import files") {
              SettingsRow(title: "Destination") {
                let destOptions: [HaruSelectionOption<UUID?>] =
                  [HaruSelectionOption(id: nil, title: "Separate items", systemImage: "doc.on.doc")]
                  + w.items.filter { !$0.trashed }.map { item in
                    HaruSelectionOption(
                      id: Optional(item.id), title: item.name.isEmpty ? "Untitled" : item.name)
                  }
                HaruSelect(
                  label: "Destination",
                  selection: state.destination,
                  options: destOptions,
                  variant: .subtle,
                  scale: .compact,
                  searchable: destOptions.count > 6,
                  popoverID: "text-exchange-destination"
                ) { state.destination = $0 }
              }
              Text(
                "Import Markdown, text or HTML. Files become separate items unless you choose an existing destination. Up to 32 MiB per batch."
              ).font(HaruTypography.supporting)
              HaruButton("Choose files…") { state.importing = true }
            }
            if w.kind != .tasks {
              SettingsSection(title: "Import from another app") {
                Text(
                  w.kind == .notes
                    ? "Choose Evernote ENEX or a folder or ZIP of Apple Notes, Obsidian or Notion Markdown and HTML exports."
                    : "Choose a Day One or Apple Journal ZIP or folder, including its media. For Diarium, export JSON with separate attachments and choose the folder containing both the JSON and media. Dates without time zones in JSON use UTC."
                ).font(HaruTypography.supporting)
                Text(
                  "Imports create new items. Choose the whole ZIP or export folder for linked media. Keep the original for tags, layout and cross-links. Up to 32 MiB of text and 64 MiB of linked media, with 32 MiB per file."
                ).font(HaruTypography.supporting)
                HaruButton("Choose export…") { state.migrating = true }
              }
            }
          }
          if mode != .importing {
            SettingsSection(title: "Markdown") {
              Text("Includes linked files. Anyone with the exported folder can read them.").font(
                HaruTypography.supporting)
              HaruButton("Export \(rows.count) with attachments…") {
                do {
                  state.document = try w.markdown(rows)
                  state.exporting = true
                } catch { state.message = error.localizedDescription }
              }.disabled(rows.isEmpty)
            }
            SettingsSection(title: "Print and PDF") { PrintExport(rows: rows) }
          }
          if mode != .both {
            ArchiveExchange(library: w, exporting: mode == .exporting)
          }
          if let message = state.message { Text(message).foregroundStyle(HaruColors.destructive) }
        }.padding(24).buttonStyle(.haru(.secondary, scale: .compact))
      }.background(Paper()).font(HaruTypography.input).disabled(state.busy).navigationTitle(
        mode == .importing
          ? "Import data" : mode == .exporting ? "Export data" : "Import and export"
      )
      .toolbar { HaruButton("Done") { dismiss() }.buttonStyle(.haru(.primary, scale: .compact)) }
    }
    #if os(macOS)
      .frame(width: 500, height: 440)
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
        .folder, .zip, w.kind == .journal ? .json : UTType(filenameExtension: "enex") ?? .data,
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
      switch result {
      case .success(let url):
        #if os(macOS)
          w.feedback.post(
            .documentExported(title: "\(w.kind.rawValue) exported") {
              NSWorkspace.shared.activateFileViewerSelecting([url])
            })
        #else
          w.feedback.post(.documentExported(title: "\(w.kind.rawValue) exported"))
        #endif
      case .failure(let error):
        state.message = error.localizedDescription
      }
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
