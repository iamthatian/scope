import SwiftUI
import UniformTypeIdentifiers

private final class BackupCopy: ObservableObject {
  @Published var selecting = false
  @Published var restoreFile: Data?
  @Published var code = ""
  @Published var encrypted = true
  @Published var exporting = false
  @Published var readableFile: URL?
  var document: BackupFile?
  var name = ""
}
private struct BackupFile: FileDocument {
  static let readableContentTypes: [UTType] = [.data, .json]
  let data: Data
  init(encrypting url: URL, kind: Kind) throws {
    guard let key = try LibraryProtection.current(kind) else {
      throw CocoaError(.fileWriteNoPermission)
    }
    data = try key.envelope(
      true, DailyBackup.readable(url, kind: kind), purpose: "backup", name: "archive-v1")
  }
  init(url: URL, kind: Kind) throws { data = try DailyBackup.readable(url, kind: kind) }
  init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}
struct BackupControls<Record: Entity>: View {
  @ObservedObject var state: BackupState<Record>
  @ObservedObject var library: Library<Record>
  @Environment(\.scenePhase) private var phase
  @StateObject private var copy = BackupCopy()
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(
        "Keeps up to seven encrypted daily snapshots on this device, including attachments and Trash. They are excluded from device backups, so save a copy elsewhere before removing Haru or this device. Encrypted copies require this device’s recovery key. Import a snapshot only into an empty local library. Haru cannot replace or restore a synced library from this screen yet."
      ).font(HaruTypography.supporting)
      if state.busy { ProgressView().controlSize(.small) }
      if let message = state.message {
        Text(message).foregroundStyle(HaruColors.destructive)
        HaruButton("Retry") { state.refresh() }
      }
      HaruButton("Restore encrypted backup…") { copy.selecting = true }
      if let archive = copy.restoreFile {
        HaruSecureField(
          title: "Original device recovery key",
          text: $copy.code,
          variant: .form
        )
        HaruButton("Import into empty library") {
          do {
            let key = try LibraryProtection(Record.domain, recovery: copy.code)
            let clear = try key.envelope(false, archive, purpose: "backup", name: "archive-v1")
            try library.importArchive(clear)
            copy.restoreFile = nil
            copy.code = ""
            state.message = nil
          } catch { state.message = error.localizedDescription }
        }.disabled(copy.code.isEmpty || state.busy)
        HaruButton("Cancel") {
          copy.restoreFile = nil
          copy.code = ""
        }
      }
      ForEach(state.files, id: \.self) { file in
        if let stamp = TimeInterval(file.deletingPathExtension().lastPathComponent.dropFirst(6)) {
          SettingsSection(
            title:
              "\(Date(timeIntervalSince1970: stamp).formatted(date: .abbreviated, time: .omitted))"
          ) {
            HaruButton("Save encrypted copy…") { export(file, encrypted: true) }
            HaruButton("Export readable JSON…") { copy.readableFile = file }
          }
        }
      }
    }
    .haruConfirmation(
      "Export unencrypted JSON?",
      isPresented: Binding(
        get: { copy.readableFile != nil }, set: { if !$0 { copy.readableFile = nil } }),
      message:
        "Anyone with this file can read the snapshot, including attachments and Trash. Save an encrypted copy to keep it private.",
      confirm: "Export JSON"
    ) { [file = copy.readableFile] in
      if let file { export(file, encrypted: false) }
    }
    .onAppear { state.refresh() }
    .onDisappear {
      copy.code = ""
      copy.restoreFile = nil
    }
    .onChange(of: phase) { if phase != .active { copy.code = "" } }
    .fileImporter(isPresented: $copy.selecting, allowedContentTypes: [.data]) { result in
      do {
        let url = try result.get()
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.starts(with: LibraryProtection.v3) else {
          throw CocoaError(.fileReadCorruptFile)
        }
        copy.restoreFile = data
      } catch { state.message = error.localizedDescription }
    }.fileExporter(
      isPresented: $copy.exporting, document: copy.document,
      contentType: copy.encrypted ? .data : .json,
      defaultFilename: copy.name
    ) { result in
      copy.document = nil
      if case .failure(let error) = result { state.message = error.localizedDescription }
    }
  }

  private func export(_ file: URL, encrypted: Bool) {
    do {
      copy.encrypted = encrypted
      let filename =
        encrypted
        ? file.deletingPathExtension().lastPathComponent + ".harubackup" : file.lastPathComponent
      copy.name = Record.domain.rawValue + "-" + filename
      copy.document =
        try encrypted
        ? BackupFile(encrypting: file, kind: Record.domain)
        : BackupFile(url: file, kind: Record.domain)
      copy.exporting = true
    } catch { state.message = error.localizedDescription }
  }
}

private struct DailyBackupChecks<Record: Entity>: ViewModifier {
  @ObservedObject var library: Library<Record>
  @Environment(\.scenePhase) private var phase
  func body(content: Content) -> some View {
    content.onChange(of: phase, initial: true) { run() }
      .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in run() }
  }
  func run() {
    if phase == .active && library.ready && !library.hasDrafts { library.backups.automatic() }
  }
}
extension View {
  func dailyBackups<Record: Entity>(_ library: Library<Record>) -> some View {
    modifier(DailyBackupChecks(library: library))
  }
}
