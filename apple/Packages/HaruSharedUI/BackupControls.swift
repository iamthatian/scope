import SwiftUI
import UniformTypeIdentifiers

private final class BackupCopy: ObservableObject {
  @Published var selecting = false
  @Published var restoreFile: Data?
  @Published var code = ""
  @Published var encrypted = true
  @Published var exporting = false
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
    Section("Encrypted on-device snapshots") {
      Toggle(
        "Daily backup on this device", isOn: Binding(get: { state.enabled }, set: state.enable)
      ).disabled(state.busy)
      Text(
        "Keeps up to seven encrypted daily snapshots on this device, including attachments and Trash. They are excluded from device backups, so save a copy elsewhere before removing Haru or this device. Encrypted copies require this device’s recovery key. JSON copies are readable. Import a snapshot only into an empty local library. Haru cannot replace or restore a synced library from this screen yet."
      ).font(.caption)
      if state.busy { ProgressView() }
      if let message = state.message {
        Text(message).foregroundStyle(.red)
        Button("Retry") { state.refresh() }
      }
      Button("Restore encrypted backup…") { copy.selecting = true }
      if let archive = copy.restoreFile {
        SecureField("Original device recovery key", text: $copy.code)
        Button("Import into empty library") {
          do {
            let key = try LibraryProtection(Record.domain, recovery: copy.code)
            let clear = try key.envelope(false, archive, purpose: "backup", name: "archive-v1")
            try library.importArchive(clear)
            copy.restoreFile = nil
            copy.code = ""
            state.message = nil
          } catch { state.message = error.localizedDescription }
        }.disabled(copy.code.isEmpty || state.busy)
        Button("Cancel") {
          copy.restoreFile = nil
          copy.code = ""
        }
      }
      ForEach(state.files, id: \.self) { file in
        if let stamp = TimeInterval(file.deletingPathExtension().lastPathComponent.dropFirst(6)) {
          Button(
            "Save encrypted copy · "
              + Date(timeIntervalSince1970: stamp).formatted(date: .abbreviated, time: .omitted)
          ) {
            do {
              copy.encrypted = true
              copy.name =
                Record.domain.rawValue + "-" + file.deletingPathExtension().lastPathComponent
                + ".harubackup"
              copy.document = try BackupFile(encrypting: file, kind: Record.domain)
              copy.exporting = true
            } catch { state.message = error.localizedDescription }
          }
          Button(
            "Export readable JSON · "
              + Date(timeIntervalSince1970: stamp).formatted(date: .abbreviated, time: .omitted)
              + "…"
          ) {
            do {
              copy.encrypted = false
              copy.name = Record.domain.rawValue + "-" + file.lastPathComponent
              copy.document = try BackupFile(url: file, kind: Record.domain)
              copy.exporting = true
            } catch { state.message = error.localizedDescription }
          }
        }
      }
    }.onAppear { state.refresh() }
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
