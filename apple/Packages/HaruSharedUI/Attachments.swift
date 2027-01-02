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
  fileprivate let viewer = ImagePresentation()
  fileprivate let cropEditor = ImagePresentation()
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
    key: String, name: String, library: Library<Record>, rowID: UUID, recordID: String? = nil, supplied: Data? = nil, origin: CGRect? = nil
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
        #if TASKS && os(macOS)
        if recordID != nil, name.hasSuffix(".haru.png"), let board = SketchBoard.read(data) {
          var request = ImageViewerRequest(recordID: recordID, rowID: rowID, key: key, name: name, data: data)
          request.board = board
          cropping = request
          return
        }
        #endif
        lightbox = ImageViewerRequest(
          recordID: recordID, rowID: rowID, key: key, name: name, data: data, origin: origin)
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
      beginCrop(ImageViewerRequest(
        recordID: recordID, rowID: rowID, key: key, name: name, data: data))
    } catch { library.error = error.localizedDescription }
  }

  func beginCrop(_ request: ImageViewerRequest) {
    // On macOS the editor is a child panel above the live viewer.
    #if !os(macOS)
      lightbox = nil
    #endif
    cropping = request
  }

  @discardableResult func copyImage(data: Data, library: Library<Record>) -> Bool {
    guard let image = ImageTransform.fullImage(data) else {
      library.error = "This image could not be read."
      return false
    }
    #if os(macOS)
      let board = NSPasteboard.general
      board.clearContents()
      guard board.writeObjects([NSImage(cgImage: image, size: .zero)]) else {
        library.error = "This image could not be copied."
        return false
      }
    #else
      UIPasteboard.general.image = UIImage(cgImage: image)
    #endif
    library.feedback.success("Image copied")
    return true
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
  static func descriptor<Record: Entity>(
    id: String,
    library: Library<Record>,
    rowID: UUID
  ) -> HaruEmbedDescriptor {
    if let ref = EntityRef.fromEmbedID(id) {
      return HaruEmbedDescriptor(
        embedID: id,
        mediaKey: id,
        title: ref.domain.singular.capitalized,
        subtitle: "",
        transcript: nil,
        displayFraction: 1,
        aspectRatio: nil,
        isUnavailable: false
      )
    }
    guard let item = library.item(rowID)?.attachments?[id]
      ?? library.stagedAttachment(id, for: rowID)
    else {
      return HaruEmbedDescriptor(
        embedID: id,
        mediaKey: id,
        title: "Attachment",
        subtitle: "Unavailable",
        transcript: nil,
        displayFraction: 1,
        aspectRatio: nil,
        isUnavailable: true
      )
    }
    let ratio: CGFloat? = {
      guard let w = item.width, let h = item.height, h > 0 else { return nil }
      return CGFloat(w) / CGFloat(h)
    }()
    return HaruEmbedDescriptor(
      embedID: item.id,
      mediaKey: item.key,
      title: item.name,
      subtitle: byteSubtitle(item.bytes),
      transcript: item.transcript,
      displayFraction: min(1, max(0.1, item.displayFraction ?? 1)),
      aspectRatio: ratio,
      isUnavailable: false
    )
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
      kindRaw: record.kind == .file && record.name.lowercased().hasSuffix(".webloc") ? "bookmark" : record.kind.rawValue,
      aspectRatio: ratio,
      transcript: record.transcript)
    embed.cacheScope = rowID.uuidString
    embed.displayFraction = min(1, max(0.1, record.displayFraction ?? 1))
    embed.onSelect = onSelect
    embed.loadData = { [weak library] in
      try? library?.file(record.key, for: rowID)
    }
    embed.loadDataAsync = { [weak library] in
      try? await library?.previewBytes(record.key, for: rowID)
    }
    embed.onPreview = { [weak library, weak presenter, weak embed] in
      guard let library, let presenter else { return }
      presenter.presentPreview(
        key: record.key, name: record.name, library: library, rowID: rowID, recordID: record.id, origin: embed?.previewOrigin?())
    }
    embed.onCopy = { [weak embed, weak presenter, weak library] in
      guard let presenter, let library, let bytes = embed?.loadData?() else { return }
      presenter.copyImage(data: bytes, library: library)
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
  #if os(iOS)
    @Environment(\.phoneWindowSource) private var windowSource
  #endif
  @ObservedObject var presenter: AttachmentPresenter<Record>
  let library: Library<Record>
  let rowID: UUID

  private func images(_ request: ImageViewerRequest) -> [AttachmentRecord] {
    guard let row = library.item(request.rowID), let files = row.attachments else { return [] }
    var seen = Set<String>()
    let embedded = (row.embeds ?? []).sorted { $0.offset < $1.offset }.compactMap { files[$0.id] }
    let all = files.values.sorted { ($0.created ?? .distantPast, $0.id) < ($1.created ?? .distantPast, $1.id) }
    return (embedded + all).filter { $0.kind == .image && seen.insert($0.id).inserted }
  }

  private func showImage(_ request: ImageViewerRequest) {
    let files = images(request)
    let index = files.firstIndex { $0.id == request.recordID } ?? files.firstIndex { $0.key == request.key }
    let previous = index.flatMap { $0 > 0 ? files[$0 - 1] : nil }
    let next = index.flatMap { $0 + 1 < files.count ? files[$0 + 1] : nil }
    let actions = ViewerActions(
      copy: { [weak presenter, weak library] in
        if let library, let presenter, presenter.copyImage(data: request.data, library: library) {
          presenter.viewer.confirm(String(localized: "Image copied"))
        }
      },
      crop: request.recordID == nil ? nil : { [weak presenter] in presenter?.beginCrop(request) },
      link: { [weak presenter, weak library] in
        let link = "haru-file:" + request.key
        #if os(macOS)
          let board = NSPasteboard.general
          board.clearContents()
          guard board.setString(link, forType: .string) else { return }
        #else
          UIPasteboard.general.string = link
        #endif
        library?.feedback.post(.linkCopied())
        presenter?.viewer.confirm(String(localized: "Link copied"))
      },
      download: { [weak presenter, weak library] in
        guard let library, let presenter else { return }
        #if os(iOS)
          presenter.lightbox = nil
        #endif
        presenter.saveCopy(key: request.key, name: request.name, library: library,
          rowID: request.rowID, supplied: request.data)
      },
      previous: previous.map { file in { [weak presenter, weak library] in
        guard let library else { return }
        presenter?.presentPreview(key: file.key, name: file.name, library: library, rowID: request.rowID, recordID: file.id)
      } },
      next: next.map { file in { [weak presenter, weak library] in
        guard let library else { return }
        presenter?.presentPreview(key: file.key, name: file.name, library: library, rowID: request.rowID, recordID: file.id)
      } },
      close: { [weak presenter] in presenter?.lightbox = nil }
    )
    present(request, actions, using: presenter.viewer)
  }

  private func showCrop(_ request: ImageViewerRequest) {
    let actions = ViewerActions(apply: { [weak presenter, weak library] data, width, height in
      guard let presenter, let library else { return }
      if let recordID = request.recordID {
        do {
          if let apply = presenter.applyDraftCrop {
            try apply(recordID, data, width, height)
          } else if library.item(request.rowID)?.attachments?[recordID]?.key == request.key {
            try library.replaceAttachment(recordID, bytes: data, width: width, height: height, in: request.rowID)
          } else { throw CocoaError(.fileWriteFileExists) }
        } catch { library.error = error.localizedDescription; return }
      }
      presenter.cropping = nil
      if presenter.lightbox?.key == request.key { presenter.lightbox = nil }
    }, close: { [weak presenter] in presenter?.cropping = nil })
    present(request, actions, using: presenter.cropEditor)
  }

  private func present(_ request: ImageViewerRequest, _ actions: ViewerActions, using session: ImagePresentation) {
    #if os(macOS)
      guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
    #else
      guard let window = windowSource?.window else {
        if session === presenter.viewer { presenter.lightbox = nil }
        else { presenter.cropping = nil }
        library.error = String(localized: "Unable to open image.")
        return
      }
    #endif
    session.show(request, actions: actions, in: window)
  }

  func body(content: Content) -> some View {
    content
      .onChange(of: presenter.lightbox?.id, initial: true) {
        if let request = presenter.lightbox { showImage(request) } else { presenter.viewer.close() }
      }
      .onChange(of: presenter.cropping?.id, initial: true) {
        if let request = presenter.cropping { showCrop(request) } else { presenter.cropEditor.close() }
      }
      .onDisappear {
        presenter.cropEditor.close()
        presenter.viewer.close()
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
        NativeChoice(label: "Version history", title: "Version history", symbol: "clock.arrow.circlepath", action: { state.history = row })
          .haruTooltip(String(localized: "Version history"))
          .sheet(item: $state.history) { snapshot in
            VersionHistory(library: library, row: snapshot).haruTooltipHost()
          }
        #if JOURNAL
          NativeChoice(label: "Add private text", title: "Add private text", symbol: "lock", action: { presenter.secret = PrivateDraft() })
            .haruTooltip(String(localized: "Add encrypted text"))
        #endif
        VoiceAttachment { data, text in
          try library.appendRecording(data, to: row.id, transcript: text)
        }
        NativeChoice(label: "Attach file", title: "Attach file", symbol: "paperclip", action: { state.picking = true })
        .accessibilityLabel("Attach file").haruTooltip(String(localized: "Attach file"))
        .fileImporter(isPresented: $state.picking, allowedContentTypes: [.item]) { result in
          do { try attach(result.get()) } catch { library.error = error.localizedDescription }
        }
      }
      if singleRecord != nil || single != nil || row.hasAnyAttachments {
        let compact = singleRecord != nil || single != nil
        let label = compact ? "Preview attachment" : "Preview attachments"
        let items = previewItems
        NativeChoice(label: label, title: compact ? "" : label, symbol: "eye", items: items)
          .disabled(items.isEmpty)
          .haruTooltip(label)
      }
    }
    .attachmentPresenter(presenter, library: library, rowID: row.id)
  }

  private var previewItems: [NativeChoice.Item] {
    if let record = singleRecord { return actions(record.key, record.name) }
    if let span = single, let key = span.fileKey {
      return actions(key, span.fileName(in: row.body) ?? "Attachment")
    }
    var result = row.orderedAttachments.flatMap { actions($0.key, $0.name, group: $0.name) }
    for span in Writing.spans(row.body) where span.target?.hasPrefix("haru-file:") == true {
      guard let key = span.fileKey else { continue }
      let name = span.fileName(in: row.body) ?? "Attachment"
      result += actions(key, name, group: name)
    }
    return result
  }

  private func actions(_ key: String, _ name: String, group: String? = nil) -> [NativeChoice.Item] {
    let sealed = library.kind == .journal && name.hasSuffix(".harusealed")
    return [
      .init(title: sealed ? "Unlock private text…" : "Preview", symbol: sealed ? "lock.open" : "eye", group: group) {
        presenter.presentPreview(key: key, name: name, library: library, rowID: row.id)
      },
      .init(title: "Save a copy…", symbol: "square.and.arrow.down", group: group) {
        presenter.saveCopy(key: key, name: name, library: library, rowID: row.id)
      }
    ]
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
        let summary = unembedded.count == 1 ? "1 attachment" : "\(unembedded.count) attachments"
        NativeChoice(label: summary, title: summary, symbol: isExpanded ? "chevron.down" : "chevron.right",
          placeholder: true, action: { withAnimation(.easeInOut(duration: 0.16)) { expanded = !isExpanded } })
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
    let insert = {
      if let onEmbed { onEmbed(att) }
      else { library.embedAttachment(att.id, in: row.id) }
    }
    let preview = {
      presenter.presentPreview(key: att.key, name: att.name, library: library, rowID: row.id)
    }
    let label = att.kind == .sealed ? "Unlock private text…" : "Preview"
    let symbol = att.kind == .sealed ? "lock.open" : "eye"
    return HStack(spacing: 6) {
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
      NativeChoice(label: "Insert inline", title: "", symbol: "text.insert", action: insert)
        .haruTooltip(String(localized: "Insert inline in document"))
      NativeChoice(label: label, title: "", symbol: symbol, action: preview).haruTooltip(label)
      NativeChoice(label: "Attachment actions", title: "", symbol: "ellipsis", items: [
        .init(title: label, symbol: symbol, perform: preview),
        .init(title: "Save a copy…", symbol: "square.and.arrow.down") {
          presenter.saveCopy(key: att.key, name: att.name, library: library, rowID: row.id)
        },
        .init(title: "Insert inline", symbol: "text.insert", perform: insert),
        .init(title: "Delete attachment", symbol: "trash", destructive: true) {
          library.deleteAttachment(att.id, from: row.id)
        }
      ])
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
    if ImageTransform.isSVG(data) { return ImageTransform.svg(data, pixels: 960) }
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
        PreviewSizeButton(image: image, title: title, captured: preview.captured, width: $preview.width)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(title)
          .accessibilityAddTraits(.isButton)
          .accessibilityValue("\(Int(preview.width)) points")
          .accessibilityAction { preview.width = PreviewSizeButton.toggled(preview.width) }
          .accessibilityAdjustableAction { direction in
            preview.width = PreviewSizeButton.adjusted(preview.width, increment: direction == .increment)
          }
          .haruTooltip(preview.captured ?? "Resize preview")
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
