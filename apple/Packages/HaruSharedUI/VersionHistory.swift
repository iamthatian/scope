import SwiftUI

struct DocumentVersion: Decodable, Identifiable {
  let id: Int
  let date: Date
}
struct PastText: Decodable {
  let title: String?
  let body: String
  let titleChanges, bodyChanges: String?
}
extension Library {
  func versions(_ row: Record) throws -> [DocumentVersion] {
    let req = try Storage.Request(kind, .versions(id: row.id.uuidString))
    return try Storage.perform(req, as: DocumentVersion.self).rows ?? []
  }
  func preview(_ version: DocumentVersion, of row: Record) throws -> PastText {
    let req = try Storage.Request(kind, .previewVersion(id: row.id.uuidString, revision: Int64(row.revision), version: Int64(version.id)))
    guard let value = try Storage.perform(req, as: PastText.self).rows?.first else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return value
  }
  func restore(_ version: DocumentVersion, of row: Record) throws {
    guard !hasDrafts else { throw CocoaError(.fileWriteUnknown) }
    let req = try Storage.Request(kind, .restoreVersion(id: row.id.uuidString, revision: Int64(row.revision), version: Int64(version.id)), now: Date())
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
  @State private var comparing = false
  @StateObject private var state = VersionSelection()
  @Environment(\.dismiss) private var dismiss
  var selected: DocumentVersion? { state.versions.first { $0.id == state.selected } }
  @ViewBuilder private func comparison(_ label: LocalizedStringKey, _ value: String?) -> some View {
    if value != "" {
      Text(label).font(.headline)
      if let value {
        Text(verbatim: value).font(.system(.callout, design: .monospaced))
      } else {
        Text("Too large to compare. View the selected version to read the full text.")
      }
    }
  }
  var body: some View {
    NavigationStack {
      VStack(alignment: .leading) {
        if let error = state.error { Text(error).foregroundStyle(HaruColors.validationError) }
        if state.versions.isEmpty {
          ContentUnavailableView(
            "No earlier versions", systemImage: "clock.arrow.circlepath",
            description: Text("Edits on this device create local checkpoints."))
        } else {
          HaruPropertyRow(label: "Version", labelWidth: 64) {
            HaruSelect(
              label: "Version",
              selection: state.selected,
              options: state.versions.map { version in
                HaruSelectionOption(
                  id: Optional(version.id),
                  title: "#\(version.id) · " + version.date.formatted(date: .abbreviated, time: .standard),
                  systemImage: "clock.arrow.circlepath"
                )
              },
              variant: .subtle,
              scale: .compact,
              searchable: state.versions.count > 8,
              popoverID: "version-history-picker",
              popoverWidth: 280,
              expand: true
            ) { state.selected = $0 }
          }
          if let content = state.preview {
            HaruSegmentedControl(
              segments: [.init(false, title: "Selected version"), .init(true, title: "Changes since then")],
              selection: $comparing,
              expand: true
            )
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Display")
            ScrollView {
              VStack(alignment: .leading) {
                if comparing {
                  Text("− Selected version    + Current version").font(.caption)
                  if content.titleChanges == "" && content.bodyChanges == "" {
                    Text("Title and text are unchanged.")
                  } else {
                    comparison("Title", content.titleChanges)
                    comparison("Text", content.bodyChanges)
                  }
                } else {
                  if let title = content.title, !title.isEmpty { Text(verbatim: title).font(.title2) }
                  Text(verbatim: content.body)
                }
              }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
          }
          Spacer()
          Text(
            "Restore writes a new revision of the title and text. All other fields stay as they are."
          ).font(.caption)
          HaruButton("Restore this version") { state.confirming = true }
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
      }.padding().navigationTitle("Version history").toolbar { HaruButton("Done") { dismiss() } }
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
