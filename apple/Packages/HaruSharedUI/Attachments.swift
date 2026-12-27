import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

private final class FilePresentation<Record: Entity>: ObservableObject {
  #if JOURNAL
    @Published var secret: PrivateDraft?
  #endif
  @Published var history: Record?
  @Published var saving = false
  var saved: SavedAttachment?
  var filename = ""
  @Published var picking = false
  @Published var preview: URL?
  var directory: URL?
  func clean() {
    if let directory { try? FileManager.default.removeItem(at: directory) }
    directory = nil
  }
  deinit { clean() }
}
struct AttachmentTools<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let row: Record
  let insert: (Data, String) -> Void
  var single: Writing.Span?
  @StateObject private var state = FilePresentation<Record>()
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if single == nil {
        Button("Version history", systemImage: "clock.arrow.circlepath") { state.history = row }
          .help("Version history")
          .sheet(item: $state.history) { snapshot in
            VersionHistory(library: library, row: snapshot)
          }
        #if JOURNAL
          Button("Add private text", systemImage: "lock") { state.secret = PrivateDraft() }
            .help("Add encrypted text")
        #endif
        VoiceAttachment { data, text in
          try library.appendRecording(data, to: row.id, transcript: text)
        }
        Button {
          state.picking = true
        } label: {
          Label("Attach file", systemImage: "paperclip")
        }
        .accessibilityLabel("Attach file").help("Attach file")
        .fileImporter(isPresented: $state.picking, allowedContentTypes: [.item]) { result in
          do { try attach(result.get()) } catch { library.error = error.localizedDescription }
        }
      }
      if row.body.contains("haru-file:") {
        Menu {
          ForEach(
            single.map { [$0] }
              ?? Writing.spans(row.body).filter { $0.target?.hasPrefix("haru-file:") == true },
            id: \.start
          ) { span in
            let key = span.fileKey ?? ""
            let name = span.fileName(in: row.body) ?? "Attachment"
            Menu(name) {
              #if JOURNAL
                if name.hasSuffix(".harusealed") {
                  Button("Unlock private text…") {
                    do {
                      state.secret = PrivateDraft(encrypted: try library.file(key, for: row.id))
                    } catch { library.error = error.localizedDescription }
                  }
                } else {
                  Button("Preview") { preview(key, name: name) }
                }
              #else
                Button("Preview") { preview(key, name: name) }
              #endif
              Button("Save a copy…") {
                do {
                  state.saved = SavedAttachment(try library.file(key, for: row.id))
                  state.filename = name.replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: ":", with: "_")
                  state.saving = true
                } catch { library.error = error.localizedDescription }
              }
            }
          }
        } label: {
          if single == nil { Label("Preview attachments", systemImage: "eye") } else { Image(systemName: "eye") }
        }
        .accessibilityLabel("Preview attachments").help("Preview attachments")
        .fixedSize()
      }
    }
    .fileExporter(
      isPresented: $state.saving, document: state.saved, contentType: .data,
      defaultFilename: state.filename
    ) { result in
      state.saved = nil
      if case .failure(let error) = result { library.error = error.localizedDescription }
    }
    #if JOURNAL
      .sheet(item: $state.secret) { draft in
        PrivateEditor(draft: draft) {
          try library.appendCapturedFile($0, named: "Private.harusealed", to: row.id)
        }
      }
    #endif
    .quickLookPreview($state.preview)
    .onChange(of: state.preview) { if state.preview == nil { state.clean() } }
  }
  func attach(_ url: URL) throws {
    let granted = url.startAccessingSecurityScopedResource()
    defer { if granted { url.stopAccessingSecurityScopedResource() } }
    let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard info.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
    guard (info.fileSize ?? 0) <= 32 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
    insert(try Data(contentsOf: url, options: .mappedIfSafe), url.lastPathComponent)
  }
  func preview(_ key: String, name: String) {
    do {
      let data = try library.file(key, for: row.id)
      let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
      state.clean()
      state.directory = folder
      let safe = String(name.prefix(70)).replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: ":", with: "_")
      let url = folder.appendingPathComponent("Haru-" + safe)
      try data.write(to: url, options: .atomic)
      state.preview = url
    } catch { library.error = error.localizedDescription }
  }
}

private struct SavedAttachment: FileDocument {
  static var readableContentTypes: [UTType] { [.data] }
  let data: Data
  init(_ data: Data) { self.data = data }
  init(configuration: ReadConfiguration) throws {
    guard let bytes = configuration.file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }
    data = bytes
  }
  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}

final class ImagePreview: ObservableObject {
  @Published var image: CGImage?
  @Published var width: CGFloat = 100
  @Published var captured: String?
  static func originalTime(_ data: Data) -> String? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let exif = info[kCGImagePropertyExifDictionary] as? [CFString: Any],
      let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String
    else { return nil }
    let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String
    return date + (offset.map { " " + $0 } ?? "")
  }
  static func thumbnail(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 600,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }
}

// Keep original bytes out of the view model. ImageIO applies capture orientation
// and downsamples before rendering. Zoom affects the preview only.
private struct FileImage<Record: Entity>: View {
  let library: Library<Record>
  let id: UUID
  let key: String
  let title: String
  @StateObject private var preview = ImagePreview()
  var body: some View {
    Group {
      if let image = preview.image {
        Button {
          preview.width = preview.width == 100 ? 300 : 100
        } label: {
          Image(decorative: image, scale: 1).resizable().scaledToFit()
            .frame(maxWidth: preview.width, maxHeight: preview.width * 0.7)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).accessibilityLabel(title)
          .accessibilityValue("\(Int(preview.width)) points")
          .accessibilityAdjustableAction { direction in
            preview.width = min(600, max(80, preview.width + (direction == .increment ? 40 : -40)))
          }
          .help(preview.captured ?? "Resize preview")
          .contextMenu {
            if let date = preview.captured { Text("Captured " + date) }
            ForEach([100, 200, 300, 450, 600], id: \.self) { width in
              Button("Preview at \(width) pt") { preview.width = CGFloat(width) }
            }
          }
      } else {
        Color.clear.frame(width: 1, height: 1)
      }
    }.task(id: key) {
      guard let bytes = try? library.file(key, for: id) else { return }
      let result = await Task.detached(priority: .utility) {
        (ImagePreview.thumbnail(bytes), ImagePreview.originalTime(bytes))
      }.value
      if !Task.isCancelled {
        preview.image = result.0
        preview.captured = result.1
      }
    }
  }
}
struct ImageStrip<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let row: Record
  var body: some View {
    if row.body.contains("haru-file:") {
      let images = Writing.spans(row.body).filter { span in
        guard let name = span.fileName(in: row.body) else { return false }
        return UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image)
          == true
      }
      if !images.isEmpty {
        ScrollView(.horizontal) {
          LazyHStack(spacing: 8) {
            ForEach(images, id: \.start) { span in
              if let key = span.fileKey, let name = span.fileName(in: row.body) {
                FileImage(library: library, id: row.id, key: key, title: name)
              }
            }
          }
        }.fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}
