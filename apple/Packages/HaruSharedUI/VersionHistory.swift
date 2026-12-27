import SwiftUI

struct DocumentVersion: Decodable, Identifiable {
  let id: Int
  let date: Date
}
struct PastText: Decodable {
  let title: String?
  let body: String
}
extension Library {
  func versions(_ row: Record) throws -> [DocumentVersion] {
    var req = try Storage.Request(kind, "versions")
    req.id = row.id
    return try Storage.perform(req, as: DocumentVersion.self).rows ?? []
  }
  func preview(_ version: DocumentVersion, of row: Record) throws -> PastText {
    var req = try Storage.Request(kind, "previewVersion")
    req.id = row.id
    req.version = version.id
    req.revision = row.revision
    guard let value = try Storage.perform(req, as: PastText.self).rows?.first else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return value
  }
  func restore(_ version: DocumentVersion, of row: Record) throws {
    guard !hasDrafts else { throw CocoaError(.fileWriteUnknown) }
    var req = try Storage.Request(kind, "restoreVersion")
    req.id = row.id
    req.version = version.id
    req.revision = row.revision
    req.now = Date()
    _ = try Storage.perform(req, as: String.self)
    notify_post(kind.scheme + ".changed")
    reload()
  }
}
private final class VersionSelection: ObservableObject {
  @Published var versions = [DocumentVersion]()
  @Published var preview: PastText?
  @Published var selected: Int?
  @Published var error: String?
  @Published var confirming = false
}
struct VersionHistory<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let row: Record
  @StateObject private var state = VersionSelection()
  @Environment(\.dismiss) private var dismiss
  var selected: DocumentVersion? { state.versions.first { $0.id == state.selected } }
  var body: some View {
    NavigationStack {
      VStack(alignment: .leading) {
        if let error = state.error { Text(error).foregroundStyle(.red) }
        if state.versions.isEmpty {
          ContentUnavailableView(
            "No earlier versions", systemImage: "clock.arrow.circlepath",
            description: Text("Edits on this device create local checkpoints."))
        } else {
          Picker("Version", selection: $state.selected) {
            ForEach(state.versions) { version in
              Text(
                "#\(version.id) · " + version.date.formatted(date: .abbreviated, time: .standard)
              ).tag(Optional(version.id))
            }
          }
          if let content = state.preview {
            ScrollView {
              VStack(alignment: .leading) {
                if let title = content.title, !title.isEmpty { Text(verbatim: title).font(.title2) }
                Text(verbatim: content.body)
              }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
          }
          Spacer()
          Text(
            "Restore writes a new revision of the title and text. All other fields stay as they are."
          ).font(.caption)
          Button("Restore this version") { state.confirming = true }
            .disabled(
              state.preview == nil || library.item(row.id)?.revision != row.revision
                || library.hasDrafts
            )
            .confirmationDialog("Restore this version?", isPresented: $state.confirming) {
              Button("Restore") {
                do {
                  if let selected {
                    try library.restore(selected, of: row)
                    dismiss()
                  }
                } catch { state.error = error.localizedDescription }
              }
            }
        }
      }.padding().navigationTitle("Version history").toolbar { Button("Done") { dismiss() } }
    }
    #if os(macOS)
      .frame(width: 500, height: 460)
    #endif
    .onAppear {
      do {
        state.versions = try library.versions(row)
        state.selected = state.versions.first?.id
      } catch { state.error = error.localizedDescription }
    }
    .onChange(of: state.selected) {
      state.preview = nil
      state.error = nil
      do { if let selected { state.preview = try library.preview(selected, of: row) } } catch {
        state.error = error.localizedDescription
      }
    }
  }
}
