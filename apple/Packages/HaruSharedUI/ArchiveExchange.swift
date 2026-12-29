import SwiftUI
import UniformTypeIdentifiers

struct ArchiveExchange<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let exporting: Bool
  @SwiftUI.State private var confirm = false
  @SwiftUI.State private var selecting = false
  @SwiftUI.State private var saving = false
  @SwiftUI.State private var document: SavedAttachment?
  @SwiftUI.State private var message: String?

  var body: some View {
    SettingsSection(title: "Haru JSON") {
      if exporting {
        HaruButton("Export library as JSON…") { confirm = true }
          .disabled(!library.ready || library.hasDrafts)
          .haruConfirmation(
            "Export unencrypted JSON?", isPresented: $confirm,
            message:
              "Anyone with the file can read your library, including Trash and attachments. For an encrypted copy, use Manage backups.",
            confirm: "Export JSON"
          ) {
            do {
              document = try SavedAttachment(library.archiveData())
              saving = true
            } catch { message = error.localizedDescription }
          }
      } else {
        Text(
          "Duplicate IDs cancel the entire import. Use an empty iCloud zone if you later enable sync."
        )
        .font(HaruTypography.supporting)
        HaruButton("Choose Haru JSON…") { selecting = true }
          .disabled(!library.ready || library.hasDrafts)
      }
      if let message { Text(message).foregroundStyle(HaruColors.textSecondary) }
    }
    .fileImporter(isPresented: $selecting, allowedContentTypes: [.json]) { result in
      do {
        let url = try result.get()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        try library.importArchive(Data(contentsOf: url))
        message = "Import complete."
      } catch { message = error.localizedDescription }
    }
    .fileExporter(
      isPresented: $saving, document: document, contentType: .json,
      defaultFilename: "Haru " + library.kind.rawValue
    ) { result in
      document = nil
      if case .failure(let error) = result { message = error.localizedDescription }
    }
  }
}
