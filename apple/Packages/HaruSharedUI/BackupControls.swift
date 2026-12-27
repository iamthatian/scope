import SwiftUI
import UniformTypeIdentifiers

private final class BackupCopy: ObservableObject {
  @Published var exporting = false
  var document: BackupFile?
  var name = ""
}
private struct BackupFile: FileDocument {
  static let readableContentTypes: [UTType] = [.json]
  let data: Data
  init(url: URL, kind: Kind) throws { data = try DailyBackup.readable(url, kind: kind) }
  init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}
struct BackupControls<Record: Entity>: View {
  @ObservedObject var state: BackupState<Record>
  @StateObject private var copy = BackupCopy()
  var body: some View {
    Section("Local backups") {
      Toggle(
        "Daily backup on this device", isOn: Binding(get: { state.enabled }, set: state.enable)
      ).disabled(state.busy)
      Text(
        "Keeps seven backup days with attachments and Trash. Export creates readable JSON. Turning off stops future copies. Export a copy elsewhere before removing this app."
      ).font(.caption)
      if state.busy { ProgressView() }
      if let message = state.message {
        Text(message).foregroundStyle(.red)
        Button("Retry") { state.refresh() }
      }
      ForEach(state.files, id: \.self) { file in
        if let stamp = TimeInterval(file.deletingPathExtension().lastPathComponent.dropFirst(6)) {
          Button(
            "Export "
              + Date(timeIntervalSince1970: stamp).formatted(date: .abbreviated, time: .omitted)
              + "…"
          ) {
            do {
              copy.name = Record.domain.rawValue + "-" + file.lastPathComponent
              copy.document = try BackupFile(url: file, kind: Record.domain)
              copy.exporting = true
            } catch { state.message = error.localizedDescription }
          }
        }
      }
    }.onAppear { state.refresh() }.fileExporter(
      isPresented: $copy.exporting, document: copy.document, contentType: .json,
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
