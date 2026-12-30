import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

@MainActor
final class AttachmentPresenter<Record: Entity>: ObservableObject {
  #if JOURNAL
    @Published var secret: PrivateDraft?
  #endif
  @Published var lightbox: ImageViewerRequest?
  var applyDraftCrop: ((String, Data, Int, Int) throws -> Void)?
  @Published var cropping: ImageViewerRequest?
  @Published var saving = false
  var saved: SavedAttachment?
  var filename = ""
  @Published var preview: URL?
  var directory: URL?

  func clean() {
    if let directory { try? FileManager.default.removeItem(at: directory) }
    directory = nil
  }

  func presentPreview(
    key: String, name: String, library: Library<Record>, rowID: UUID, recordID: String? = nil, supplied: Data? = nil
  ) {
    #if JOURNAL
      if name.hasSuffix(".harusealed") {
        do {
          secret = PrivateDraft(encrypted: try library.file(key, for: rowID))
        } catch { library.error = error.localizedDescription }
        return
      }
    #endif
    do {
      let data = try supplied ?? library.file(key, for: rowID)
      let ext = (name as NSString).pathExtension.lowercased()
      if UTType(filenameExtension: ext)?.conforms(to: .image) == true {
        lightbox = ImageViewerRequest(
          recordID: recordID, rowID: rowID, key: key, name: name, data: data)
        return
      }
      let folder = try MediaStaging.make()
      clean()
      directory = folder
      let safe = String(name.prefix(70))
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: ":", with: "_")
      let url = folder.appendingPathComponent("Haru-" + safe)
      try data.write(to: url, options: .atomic)
      preview = url
    } catch { library.error = error.localizedDescription }
  }

  func presentCrop(recordID: String, key: String, name: String, library: Library<Record>, rowID: UUID) {
    do {
      let data = try library.file(key, for: rowID)
      lightbox = nil
      cropping = ImageViewerRequest(
        recordID: recordID, rowID: rowID, key: key, name: name, data: data)
    } catch { library.error = error.localizedDescription }
  }

  func copyImage(data: Data) {
    #if os(macOS)
      if let img = NSImage(data: data) {
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects([img])
      }
    #else
      if let img = UIImage(data: data) {
        UIPasteboard.general.image = img
      }
    #endif
  }

  func saveCopy(key: String, name: String, library: Library<Record>, rowID: UUID, supplied: Data? = nil) {
    do {
      let data = try supplied ?? library.file(key, for: rowID)
      let safeName = name.replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: ":", with: "_")
      #if os(macOS)
        let panel = NSSavePanel()
        panel.nameFieldStringValue = safeName
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
          try data.write(to: url, options: .atomic)
        }
      #else
        saved = SavedAttachment(data)
        filename = safeName
        saving = true
      #endif
    } catch { library.error = error.localizedDescription }
  }

  deinit {
    if let directory { try? FileManager.default.removeItem(at: directory) }
  }
}

enum AttachmentFactory {
  static func byteSubtitle(_ bytes: Int?) -> String {
    guard let bytes, bytes > 0 else { return "" }
    return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
  }

  @MainActor
  static func makeEmbed<Record: Entity>(
    id: String,
    library: Library<Record>,
    rowID: UUID,
    presenter: AttachmentPresenter<Record>,
    supplied: AttachmentRecord? = nil,
    onSelect: (() -> Void)? = nil
  ) -> HaruEmbedAttachment {
    if let ref = EntityRef.fromEmbedID(id) {
      let embed = HaruEmbedAttachment(
        embedID: id,
        title: ref.domain.singular.capitalized,
        subtitle: "",
        kindRaw: "entity")
      embed.onSelect = onSelect
      embed.onPreview = { [weak library] in
        #if os(macOS)
          library?.follow(ref)
        #else
          if let url = URL(string: ref.address) {
            UIApplication.shared.open(url)
          }
        #endif
      }
      embed.onRemoveEmbed = { [weak library] in
        library?.removeEmbeds(for: id, in: rowID)
      }
      return embed
    }
    guard let record = supplied ?? library.item(rowID)?.attachments?[id] ?? library.stagedAttachment(id, for: rowID) else {
      let missing = HaruEmbedAttachment(
        embedID: id, title: "Attachment", subtitle: "Unavailable", kindRaw: "file")
      missing.isUnavailable = true
      return missing
    }
    let ratio: CGFloat? = {
      guard let w = record.width, let h = record.height, h > 0 else { return nil }
      return CGFloat(w) / CGFloat(h)
    }()
    let embed = HaruEmbedAttachment(
      embedID: record.id,
      mediaKey: record.key,
      title: record.name,
      subtitle: byteSubtitle(record.bytes),
      kindRaw: record.kind.rawValue,
      aspectRatio: ratio,
      transcript: record.transcript)
    embed.cacheScope = rowID.uuidString
    embed.displayFraction = min(1, max(0.1, record.displayFraction ?? 1))
    if supplied == nil, library.item(rowID)?.trashed == false {
      embed.onResize = { [weak library] fraction in
        guard let library, var row = library.item(rowID), !row.trashed,
          row.attachments?[id]?.key == record.key else { return }
        row.attachments?[id]?.displayFraction = fraction
        library.save(row)
      }
    }
    embed.onSelect = onSelect
    embed.loadData = { [weak library] in
      try? library?.file(record.key, for: rowID)
    }
    embed.loadDataAsync = { [weak library] in
      try? await library?.previewBytes(record.key, for: rowID)
    }
    embed.onPreview = { [weak library, weak presenter] in
      guard let library, let presenter else { return }
      presenter.presentPreview(
        key: record.key, name: record.name, library: library, rowID: rowID, recordID: record.id)
    }
    embed.onCrop = { [weak library, weak presenter] in
      guard let library, let presenter else { return }
      presenter.presentCrop(
        recordID: record.id, key: record.key, name: record.name, library: library, rowID: rowID)
    }
    embed.onSaveCopy = { [weak library, weak presenter] in
      guard let library, let presenter else { return }
      presenter.saveCopy(key: record.key, name: record.name, library: library, rowID: rowID)
    }
    embed.onRemoveEmbed = { [weak library] in
      library?.removeEmbeds(for: record.id, in: rowID)
    }
    embed.onDeleteAttachment = { [weak library] in
      library?.deleteAttachment(record.id, from: rowID)
    }
    return embed
  }
}

private struct AttachmentPresenterModifier<Record: Entity>: ViewModifier {
  @ObservedObject var presenter: AttachmentPresenter<Record>
  let library: Library<Record>
  let rowID: UUID

  func body(content: Content) -> some View {
    content
      .imagePresentation($presenter.lightbox) { request in
        ImageLightboxView(
          request: request,
          onCopy: { presenter.copyImage(data: request.data) },
          onCrop: request.recordID.map { recordID in
            {
              presenter.lightbox = nil
              presenter.cropping = request
            }
          },
          onDownload: {
            presenter.saveCopy(
              key: request.key, name: request.name, library: library, rowID: request.rowID, supplied: request.data)
          },
          onClose: { presenter.lightbox = nil }
        ).haruTooltipHost()
      }
      .imagePresentation($presenter.cropping) { request in
        ImageCropSheet(
          request: request,
          onApply: { data, width, height in
            if let recordID = request.recordID {
              do {
                if let apply = presenter.applyDraftCrop {
                  try apply(recordID, data, width, height)
                } else if library.item(request.rowID)?.attachments?[recordID]?.key == request.key {
                  try library.replaceAttachment(
                    recordID, bytes: data, width: width, height: height, in: request.rowID)
                } else { throw CocoaError(.fileWriteFileExists) }
              } catch { library.error = error.localizedDescription }
            }
            presenter.cropping = nil
          },
          onCancel: { presenter.cropping = nil }
        ).haruTooltipHost()
      }
      .fileExporter(
        isPresented: $presenter.saving,
        document: presenter.saved,
        contentType: .data,
        defaultFilename: presenter.filename
      ) { result in
        presenter.saved = nil
        if case .failure(let error) = result { library.error = error.localizedDescription }
      }
      #if JOURNAL
        .sheet(item: $presenter.secret) { draft in
          PrivateEditor(draft: draft) {
            try library.appendCapturedFile($0, named: "Private.harusealed", to: rowID)
          }.haruTooltipHost()
        }
      #endif
      .quickLookPreview($presenter.preview)
      .onChange(of: presenter.preview) {
        if presenter.preview == nil { presenter.clean() }
      }
  }
}

extension View {
  func attachmentPresenter<Record: Entity>(
    _ presenter: AttachmentPresenter<Record>,
    library: Library<Record>,
    rowID: UUID
  ) -> some View {
    modifier(AttachmentPresenterModifier(presenter: presenter, library: library, rowID: rowID))
  }
}

private final class FilePresentation<Record: Entity>: ObservableObject {
  @Published var history: Record?
  @Published var picking = false
}

struct AttachmentTools<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let row: Record
  let insert: (Data, String) -> Void
  var single: Writing.Span?
  var singleRecord: AttachmentRecord?
  @StateObject private var state = FilePresentation<Record>()
  @StateObject private var presenter = AttachmentPresenter<Record>()

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if single == nil && singleRecord == nil {
        Button("Version history", systemImage: "clock.arrow.circlepath") { state.history = row }
          .haruTooltip(String(localized: "Version history"))
          .sheet(item: $state.history) { snapshot in
            VersionHistory(library: library, row: snapshot).haruTooltipHost()
          }
        #if JOURNAL
          Button("Add private text", systemImage: "lock") { presenter.secret = PrivateDraft() }
            .haruTooltip(String(localized: "Add encrypted text"))
        #endif
        VoiceAttachment { data, text in
          try library.appendRecording(data, to: row.id, transcript: text)
        }
        Button {
          state.picking = true
        } label: {
          Label("Attach file", systemImage: "paperclip")
        }
        .accessibilityLabel("Attach file").haruTooltip(String(localized: "Attach file"))
        .fileImporter(isPresented: $state.picking, allowedContentTypes: [.item]) { result in
          do { try attach(result.get()) } catch { library.error = error.localizedDescription }
        }
      }
      if let record = singleRecord {
        HaruActionPopover {
          attachmentMenuItems(key: record.key, name: record.name)
        } label: {
          Image(systemName: "eye")
        }
        .accessibilityLabel("Preview attachment").haruTooltip(String(localized: "Preview attachment"))
        .fixedSize()
      } else if single != nil || row.hasAnyAttachments {
        HaruActionPopover {
          if let span = single, let key = span.fileKey {
            let name = span.fileName(in: row.body) ?? "Attachment"
            attachmentMenuItems(key: key, name: name)
          } else {
            ForEach(row.orderedAttachments) { att in
              HaruActionGroup(att.name) {
                attachmentMenuItems(key: att.key, name: att.name)
              }
            }
            ForEach(
              Writing.spans(row.body).filter { $0.target?.hasPrefix("haru-file:") == true },
              id: \.start
            ) { span in
              let key = span.fileKey ?? ""
              let name = span.fileName(in: row.body) ?? "Attachment"
              HaruActionGroup(name) {
                attachmentMenuItems(key: key, name: name)
              }
            }
          }
        } label: {
          if single == nil {
            Label("Preview attachments", systemImage: "eye")
          } else {
            Image(systemName: "eye")
          }
        }
        .accessibilityLabel("Preview attachments").haruTooltip(String(localized: "Preview attachments"))
        .fixedSize()
      }
    }
    .attachmentPresenter(presenter, library: library, rowID: row.id)
  }

  @ViewBuilder
  private func attachmentMenuItems(key: String, name: String) -> some View {
    #if JOURNAL
      if name.hasSuffix(".harusealed") {
        HaruButton("Unlock private text…") {
          presenter.presentPreview(key: key, name: name, library: library, rowID: row.id)
        }
      } else {
        HaruButton("Preview") {
          presenter.presentPreview(key: key, name: name, library: library, rowID: row.id)
        }
      }
    #else
      HaruButton("Preview") {
        presenter.presentPreview(key: key, name: name, library: library, rowID: row.id)
      }
    #endif
    HaruButton("Save a copy…") {
      presenter.saveCopy(key: key, name: name, library: library, rowID: row.id)
    }
  }

  func attach(_ url: URL) throws {
    let granted = url.startAccessingSecurityScopedResource()
    defer { if granted { url.stopAccessingSecurityScopedResource() } }
    let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    guard info.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
    guard (info.fileSize ?? 0) <= TextCapture.fileLimit else { throw CocoaError(.fileReadTooLarge) }
    insert(try Data(contentsOf: url, options: .mappedIfSafe), url.lastPathComponent)
  }
}

struct AttachmentShelf<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let row: Record
  var defaultExpanded: Bool = Record.domain == .tasks
  var onEmbed: ((AttachmentRecord) -> Void)?
  @State private var expanded: Bool?
  @StateObject private var presenter = AttachmentPresenter<Record>()

  private var unembedded: [AttachmentRecord] {
    let embedded = row.embeddedAttachmentIDs
    return row.orderedAttachments.filter { !embedded.contains($0.id) }
  }
  private var isExpanded: Bool {
    if let expanded { return expanded }
    if defaultExpanded { return !unembedded.isEmpty }
    return false
  }

  var body: some View {
    if !unembedded.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        Button {
          withAnimation(.easeInOut(duration: 0.16)) {
            expanded = !isExpanded
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
              .font(.caption2.weight(.semibold))
            Image(systemName: "paperclip")
              .font(.caption)
            Text(
              unembedded.count == 1
                ? "1 attachment" : "\(unembedded.count) attachments"
            )
            .font(.caption.weight(.medium))
          }
          .foregroundStyle(.secondary)
          .padding(.horizontal, 8).padding(.vertical, 4)
          .background(.quaternary.opacity(0.6), in: Capsule())
        }
        .buttonStyle(.plain)
        .haruTooltip(isExpanded ? "Collapse attachments" : "Expand attachments")

        if isExpanded {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(unembedded) { att in
              shelfRow(att)
            }
          }
        }
      }
      .attachmentPresenter(presenter, library: library, rowID: row.id)
    }
  }

  private func icon(for kind: AttachmentKind) -> String {
    switch kind {
    case .image: "photo"
    case .pdf: "doc.richtext"
    case .audio: "waveform"
    case .video: "film"
    case .sealed: "lock.doc"
    case .file: "doc"
    }
  }

  private func shelfRow(_ att: AttachmentRecord) -> some View {
    HStack(spacing: 10) {
      Image(systemName: icon(for: att.kind))
        .foregroundStyle(att.kind == .sealed ? HaruColors.statusWaiting : Color.secondary)
        .frame(width: 20)
      VStack(alignment: .leading, spacing: 1) {
        Text(att.name).font(.subheadline).lineLimit(1)
        let meta = AttachmentFactory.byteSubtitle(att.bytes)
        if !meta.isEmpty {
          Text(meta).font(.caption2).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 0)
      Button {
        if let onEmbed {
          onEmbed(att)
        } else {
          library.embedAttachment(att.id, in: row.id)
        }
      } label: {
        Image(systemName: "text.insert")
      }
      .haruTooltip(String(localized: "Insert inline in document"))
      .accessibilityLabel("Insert inline")
      Button {
        presenter.presentPreview(key: att.key, name: att.name, library: library, rowID: row.id)
      } label: {
        Image(systemName: att.kind == .sealed ? "lock.open" : "eye")
      }
      .haruTooltip(att.kind == .sealed ? "Unlock private text" : "Preview")
      HaruActionPopover {
        HaruButton(att.kind == .sealed ? "Unlock private text…" : "Preview") {
          presenter.presentPreview(key: att.key, name: att.name, library: library, rowID: row.id)
        }
        HaruButton("Save a copy…") {
          presenter.saveCopy(key: att.key, name: att.name, library: library, rowID: row.id)
        }
        HaruButton("Insert inline") {
          if let onEmbed {
            onEmbed(att)
          } else {
            library.embedAttachment(att.id, in: row.id)
          }
        }
        Divider()
        HaruButton("Delete attachment", role: .destructive) {
          library.deleteAttachment(att.id, from: row.id)
        }
      } label: {
        Label("Attachment actions", systemImage: "ellipsis").labelStyle(.iconOnly)
      }
      .haruTooltip(String(localized: "Attachment actions"))
      #if os(macOS)
        .fixedSize()
      #endif
    }
    .buttonStyle(.borderless)
    .padding(.horizontal, 10).padding(.vertical, 6)
    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
  }
}

struct SavedAttachment: FileDocument {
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
          .haruTooltip(preview.captured ?? "Resize preview")
          .haruContextMenu {
            if let date = preview.captured { Text("Captured " + date) }
            ForEach([100, 200, 300, 450, 600], id: \.self) { width in
              HaruButton("Preview at \(width) pt") { preview.width = CGFloat(width) }
            }
          }
      } else {
        Color.clear.frame(width: 1, height: 1)
      }
    }.task(id: key) {
      guard let bytes = try? await library.previewBytes(key, for: id), !Task.isCancelled else { return }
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

/// Gallery strip used in Journal review; reads both structured attachments and legacy links.
struct ImageStrip<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let row: Record
  var body: some View {
    let structuredImages = row.orderedAttachments.filter { $0.kind == .image }
    let legacyImages: [(String, String)] = row.body.contains("haru-file:")
      ? Writing.spans(row.body).compactMap { span in
          guard let key = span.fileKey, let name = span.fileName(in: row.body),
            UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true
          else { return nil }
          return (key, name)
        }
      : []
    if !structuredImages.isEmpty || !legacyImages.isEmpty {
      ScrollView(.horizontal) {
        LazyHStack(spacing: 8) {
          ForEach(structuredImages) { att in
            FileImage(library: library, id: row.id, key: att.key, title: att.name)
          }
          ForEach(Array(legacyImages.enumerated()), id: \.offset) { _, pair in
            FileImage(library: library, id: row.id, key: pair.0, title: pair.1)
          }
        }
      }.fixedSize(horizontal: false, vertical: true)
    }
  }
}
