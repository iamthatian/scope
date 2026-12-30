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
  init(data: Data) { self.data = data }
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
    .onAppear { if !library.needsRecovery { state.refresh() } }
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
  @SwiftUI.State private var showingRecovery = false
  func body(content: Content) -> some View {
    content
      .safeAreaInset(edge: .bottom) {
        if library.needsRecovery {
          HaruButton(verbatim: library.recoveryOnly ? "Read-only library · Recovery options" :
            library.restoredCopy ? "Local backup copy · Recovery options" :
            "Review documents (\(library.recoveryCount))", systemImage: "exclamationmark.triangle") {
            showingRecovery = true
          }
          .padding(8)
          .background(.regularMaterial, in: Capsule())
          .padding(.bottom, 6)
        }
      }
      .sheet(isPresented: $showingRecovery) {
        SettingsSheet(title: "Library Recovery") { RecoveryControls(library: library) }
      }
      .onChange(of: phase, initial: true) { run() }
      .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in run() }
  }
  func run() {
    if phase == .active && library.ready && !library.needsRecovery && !library.hasDrafts { library.backups.automatic() }
  }
}
extension View {
  func dailyBackups<Record: Entity>(_ library: Library<Record>) -> some View {
    modifier(DailyBackupChecks(library: library))
  }
}

private struct RecoveryItem: Decodable, Identifiable {
  let ticket: Int64
  let reason: String
  let original, current: String?
  let readable: Bool
  var id: Int64 { ticket }

  func preview(_ data: String) -> String {
    guard let row = try? JSONSerialization.jsonObject(with: Data(data.utf8)) as? [String: Any]
    else { return "Unable to preview this copy." }
    return [row["title"], row["body"]].compactMap { $0 as? String }.joined(separator: "\n")
  }
}

private struct RecoveryControls<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  @SwiftUI.State private var entries = [RecoveryItem]()
  @SwiftUI.State private var files = [URL]()
  @SwiftUI.State private var message: String?
  @SwiftUI.State private var exportFile: BackupFile?
  @SwiftUI.State private var exporting = false
  @SwiftUI.State private var selecting = false
  @SwiftUI.State private var encrypted: Data?
  @SwiftUI.State private var code = ""
  @Environment(\.scenePhase) private var phase

  var body: some View {
    if library.restoredCopy {
      Text("This restored copy stays on this device. The original library is unchanged.")
      HaruButton("Open original on next launch") {
        UserDefaults.standard.removeObject(forKey: Storage.restoredKey(library.kind))
        message = "Quit and reopen Haru to use the original library. This copy will stay on disk."
      }
    } else if library.recoveryOnly {
      Text("Haru couldn’t finish the upgrade. You can read and export available documents. Editing and sync are paused.")
    } else if !entries.isEmpty {
      Text("Other documents remain available. Editing and sync are paused for the documents below. Automatic backups will resume after review.")
    } else {
      Text("No documents are waiting for review.")
    }
    if let message { Text(message).textSelection(.enabled) }
    HaruButton("Retry recovery") { perform("retry") }
      .disabled(library.hasDrafts)
    HaruButton("Export available documents as readable JSON…") {
      do { export(try library.archiveData()) }
      catch { message = error.localizedDescription }
    }
    .fileExporter(isPresented: $exporting, document: exportFile, contentType: .json,
      defaultFilename: "Haru-" + library.kind.rawValue + "-recovery.json") { result in
      exportFile = nil
      if case .failure(let error) = result { message = error.localizedDescription }
    }
    .onAppear {
      if !library.recoveryOnly { perform("list") }
      do { files = try DailyBackup.list(DailyBackup.folder(library.kind)) }
      catch { message = error.localizedDescription }
    }
    ForEach(entries) { entry in
      SettingsSection(title: "Document \(entry.ticket)") {
        Text(entry.reason).font(.headline)
        if let original = entry.original {
          preview("Original", original, entry)
          HaruButton("Export original JSON…") { export(Data(original.utf8)) }
        }
        if entry.readable, let current = entry.current {
          preview("Recovered from history", current, entry)
          Text("Choose a version to resume sync. Choosing the original saves its document content as a new revision.")
          HaruButton("Use recovered version") { perform("history", entry.ticket) }
          HaruButton("Use original content") { perform("local", entry.ticket) }
        } else {
          Text("Haru couldn’t verify this document’s history. The original stays isolated.")
          if entry.original != nil {
            Text("A new copy keeps readable content and attachment references. It syncs independently without the original history or collection.")
            HaruButton("Save content as a new document") { perform("copy", entry.ticket) }
          }
        }
      }.disabled(library.hasDrafts)
    }
    if !library.restoredCopy {
      restoreOptions
    }
  }

  private func preview(_ title: String, _ data: String, _ item: RecoveryItem) -> some View {
    DisclosureGroup(title) {
      Text(item.preview(data)).textSelection(.enabled)
      DisclosureGroup("Document details") {
        Text(data).font(.caption.monospaced()).textSelection(.enabled)
      }
    }
  }

  private var restoreOptions: some View {
    SettingsSection(title: "Restore a separate local copy") {
      Text("The backup opens on your next launch with sync off. Your original library stays in place.")
      ForEach(files, id: \.self) { file in
        if let stamp = TimeInterval(file.deletingPathExtension().lastPathComponent.dropFirst(6)) {
          HaruButton(verbatim: "Restore " + Date(timeIntervalSince1970: stamp).formatted()) {
            do { try restore(DailyBackup.readable(file, kind: library.kind)) }
            catch { message = error.localizedDescription }
          }
        }
      }
      HaruButton("Choose encrypted backup…") { selecting = true }
        .fileImporter(isPresented: $selecting, allowedContentTypes: [.data]) { result in
          do {
            let url = try result.get()
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            encrypted = try Data(contentsOf: url)
          } catch { message = error.localizedDescription }
        }
      if let encrypted {
        HaruSecureField(title: "Original device recovery key", text: $code, variant: .form)
        HaruButton("Restore local copy") {
          do {
            let key = try LibraryProtection(library.kind, recovery: code)
            try restore(key.envelope(false, encrypted, purpose: "backup", name: "archive-v1"))
            self.encrypted = nil
            code = ""
          } catch { message = error.localizedDescription }
        }.disabled(code.isEmpty)
      }
    }.onChange(of: phase) { if phase != .active { code = "" } }
  }

  private func restore(_ data: Data) throws {
    try library.importArchive(data, asRecoveryCopy: true)
    message = "Backup restored. Quit and reopen Haru to open the local copy."
  }

  private func perform(_ command: String, _ ticket: Int64? = nil) {
    do {
      let request = try Storage.Request(library.kind, .documentRecovery(command: command, ticket: ticket))
      entries = try Storage.perform(request, as: RecoveryItem.self).rows ?? []
      if command != "list" { library.refreshRecovery() }
      message = nil
    } catch { message = error.localizedDescription }
  }

  private func export(_ data: Data) {
    exportFile = BackupFile(data: data)
    exporting = true
  }
}
