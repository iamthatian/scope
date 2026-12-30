import SwiftUI
import UniformTypeIdentifiers

// Keep serialized SQLite lookups off the main actor. A cancelled gallery
// stops between keys, and a local OCR edit always wins over an older read.
private actor GalleryTextReader {
  func read(_ keys: Set<String>, kind: Kind) -> [String: String] {
    var result: [String: String] = [:]
    for key in keys {
      if Task.isCancelled { break }
      if let request = try? Storage.Request(kind, .recognized(name: key)),
        let text = try? Storage.perform(request, as: String.self).name {
        result[key] = text
      }
    }
    return result
  }
}

private final class FileSearch: ObservableObject {
  @Published var editing = false
  @Published var draft = ""
  var key = ""
  @Published var query = ""
  @Published var busy: String?
  @Published var message: String?
  @Published var recognized = [String: String]()
  var job: Task<Void, Never>?
}

private struct GalleryItem<Record: Entity>: Identifiable {
  let id: String
  let row: Record
  let key: String
  let name: String
  let kind: AttachmentKind
  let bytes: Int?
  let recordID: String?
}

struct AttachmentBrowser<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  let open: (Record) -> Void
  @StateObject private var state = FileSearch()
  @StateObject private var thumbnails = GalleryThumbnails()
  @StateObject private var presenter = AttachmentPresenter<Record>()
  @Environment(\.dismiss) private var dismiss

  private var allItems: [GalleryItem<Record>] {
    var items: [GalleryItem<Record>] = []
    for row in library.items where !row.trashed && row.hasAnyAttachments {
      var seenKeys = Set<String>()
      for att in row.orderedAttachments {
        seenKeys.insert(att.key)
        items.append(
          GalleryItem(
            id: "\(row.id.uuidString):\(att.id)", row: row, key: att.key, name: att.name,
            kind: att.kind, bytes: att.bytes, recordID: att.id))
      }
      for span in Writing.spans(row.body) {
        guard let key = span.fileKey, !seenKeys.contains(key) else { continue }
        let name = span.fileName(in: row.body) ?? "Attachment"
        let ext = (name as NSString).pathExtension.lowercased()
        let uti = UTType(filenameExtension: ext)
        let kind: AttachmentKind =
          ext == "harusealed"
          ? .sealed
          : uti?.conforms(to: .image) == true
            ? .image
            : uti?.conforms(to: .pdf) == true
              ? .pdf
              : uti?.conforms(to: .audio) == true ? .audio : .file
        items.append(
          GalleryItem(
            id: "\(row.id.uuidString):legacy:\(span.start)", row: row, key: key, name: name,
            kind: kind, bytes: nil, recordID: nil))
      }
    }
    guard !state.query.isEmpty else { return items }
    return items.filter { item in
      let ocr = state.recognized[item.key] ?? ""
      return Writing.occurrence(
        state.query, in: item.name + "\n" + item.row.name + "\n" + ocr) != nil
    }
  }

  var body: some View {
    let items = allItems
    let photos = items.filter { $0.kind == .image }
    let files = items.filter { $0.kind != .image }
    NavigationStack {
      Group {
        if items.isEmpty {
          ContentUnavailableView(
            state.query.isEmpty ? "No Media" : "No Matching Media",
            systemImage: "photo.on.rectangle.angled",
            description: Text(
              state.query.isEmpty
                ? "Photos, PDFs, recordings, and files you add will appear here."
                : "Try a different filename or indexed text query."
            )
          )
        } else {
          ScrollView {
            VStack(alignment: .leading, spacing: 20) {
              if let message = state.message {
                Text(message).font(.caption).foregroundStyle(.secondary)
              }
              if !photos.isEmpty {
                LazyVGrid(
                  columns: [GridItem(.adaptive(minimum: 132, maximum: 180), spacing: 10)],
                  spacing: 10
                ) {
                  ForEach(photos) { item in
                    photoTile(item)
                  }
                }
              }
              if !files.isEmpty {
                LazyVStack(alignment: .leading, spacing: 8) {
                  if !photos.isEmpty {
                    Text("Files").font(.headline).foregroundStyle(.secondary)
                  }
                  ForEach(files) { item in
                    fileRow(item)
                  }
                }
              }
            }
            .padding()
          }
        }
      }
      .navigationTitle("Media")
      .searchable(text: $state.query, prompt: "Search media or text in images")
      .toolbar { HaruButton("Done") { dismiss() } }
    }
    #if os(macOS)
      .frame(width: 620, height: 520)
    #endif
    .attachmentPresenter(presenter, library: library, rowID: library.items.first?.id ?? UUID())
    .sheet(isPresented: $state.editing) {
      NavigationStack {
        VStack(alignment: .leading) {
          Text("This text is searchable on this device wherever the attachment appears.")
            .font(.caption).foregroundStyle(.secondary)
          TextEditor(text: $state.draft).frame(minHeight: 200)
          if let message = state.message { Text(message).foregroundStyle(HaruColors.validationError) }
        }.padding().navigationTitle("Indexed text").toolbar {
          ToolbarItem(placement: .cancellationAction) { HaruButton("Cancel") { state.editing = false } }
          ToolbarItem(placement: .confirmationAction) {
            HaruButton("Save") {
              store(state.draft, state.key)
              if state.message == nil { state.editing = false }
            }
          }
        }
      }
      #if os(macOS)
        .frame(width: 440, height: 360)
      #endif
      .haruTooltipHost()
    }
    .task(priority: .utility) {
      let keys = Set(items.map(\.key)).subtracting(state.recognized.keys)
      let texts = await GalleryTextReader().read(keys, kind: library.kind)
      guard !Task.isCancelled, !texts.isEmpty else { return }
      state.recognized.merge(texts) { current, _ in current }
    }
    .onDisappear { state.job?.cancel() }
  }

  private func photoTile(_ item: GalleryItem<Record>) -> some View {
    GalleryThumbnail(library: library, cache: thumbnails, rowID: item.row.id, key: item.key, subtitle: item.row.name) {
      presenter.presentPreview(
        key: item.key, name: item.name, library: library, rowID: item.row.id, recordID: item.recordID)
    }
    .haruContextMenu {
      HaruButton("Preview", systemImage: "eye") {
        presenter.presentPreview(
          key: item.key, name: item.name, library: library, rowID: item.row.id, recordID: item.recordID)
      }
      HaruButton("Open \(Record.domain.singular)", systemImage: "arrow.up.right.square") {
        dismiss()
        open(item.row)
      }
      HaruButton("Save a copy…", systemImage: "square.and.arrow.down") {
        presenter.saveCopy(key: item.key, name: item.name, library: library, rowID: item.row.id)
      }
      Divider()
      let ocr = state.recognized[item.key] ?? ""
      if ocr.isEmpty {
        HaruButton("Recognize text (OCR)", systemImage: "text.viewfinder") {
          recognize(item.key, item.row)
        }
      } else {
        HaruButton("Edit indexed text", systemImage: "pencil") {
          state.key = item.key
          state.draft = ocr
          state.message = nil
          state.editing = true
        }
        HaruButton("Remove indexed text") { store("", item.key) }
      }
      if let recordID = item.recordID {
        Divider()
        HaruButton("Delete", systemImage: "trash", role: .destructive) {
          library.deleteAttachment(recordID, from: item.row.id)
        }
      }
    }
  }

  private func fileRow(_ item: GalleryItem<Record>) -> some View {
    let text = state.recognized[item.key] ?? ""
    return HStack(spacing: 12) {
      Image(systemName: icon(for: item.kind))
        .font(.title3)
        .foregroundStyle(item.kind == .sealed ? HaruColors.statusWaiting : Color.secondary)
        .frame(width: 28)
      VStack(alignment: .leading, spacing: 2) {
        Text(item.name).font(.subheadline.weight(.medium)).lineLimit(1)
        let meta = [
          item.row.name,
          AttachmentFactory.byteSubtitle(item.bytes),
        ].filter { !$0.isEmpty }.joined(separator: " · ")
        Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        if !text.isEmpty {
          Text(verbatim: text.passage(matching: state.query))
            .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
        }
      }
      Spacer(minLength: 0)
      if state.busy == item.key {
        ProgressView().controlSize(.small)
      }
      Button {
        presenter.presentPreview(key: item.key, name: item.name, library: library, rowID: item.row.id)
      } label: {
        Image(systemName: item.kind == .sealed ? "lock.open" : "eye")
      }
      .buttonStyle(.borderless)
      .haruTooltip(item.kind == .sealed ? "Unlock private text" : "Preview attachment")
      Button {
        dismiss()
        open(item.row)
      } label: {
        Image(systemName: "arrow.up.right.square")
      }
      .buttonStyle(.borderless)
      .haruTooltip(String(localized: "Open \(Record.domain.singular)"))
    }
    .padding(.horizontal, 12).padding(.vertical, 9)
    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
    .haruContextMenu {
      HaruButton("Preview") {
        presenter.presentPreview(key: item.key, name: item.name, library: library, rowID: item.row.id)
      }
      HaruButton("Open \(Record.domain.singular)") {
        dismiss()
        open(item.row)
      }
      HaruButton("Save a copy…") {
        presenter.saveCopy(key: item.key, name: item.name, library: library, rowID: item.row.id)
      }
      if text.isEmpty {
        HaruButton("Recognize text (OCR)") { recognize(item.key, item.row) }
      } else {
        HaruButton("Edit indexed text") {
          state.key = item.key
          state.draft = text
          state.message = nil
          state.editing = true
        }
      }
      if let recordID = item.recordID {
        Divider()
        HaruButton("Delete", role: .destructive) {
          library.deleteAttachment(recordID, from: item.row.id)
        }
      }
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

  private func store(_ text: String, _ key: String) {
    do {
      let req = try Storage.Request(library.kind, .recognize(name: key, data: text))
      _ = try Storage.perform(req, as: String.self)
      state.message = nil
      state.recognized[key] = text
      library.refreshSearch()
      library.objectWillChange.send()
    } catch { state.message = error.localizedDescription }
  }

  private func recognize(_ key: String, _ row: Record) {
    do {
      let data = try library.file(key, for: row.id)
      state.busy = key
      state.message = nil
      state.job = Task {
        defer { state.busy = nil }
        do {
          let work = Task.detached(priority: .utility) { try TextRecognition.extract(data) }
          let text = try await withTaskCancellationHandler(
            operation: { try await work.value }, onCancel: { work.cancel() })
          try Task.checkCancellation()
          if text.isEmpty { state.message = "No text recognized." } else { store(text, key) }
        } catch { state.message = error.localizedDescription }
      }
    } catch { state.message = error.localizedDescription }
  }
}

// Scope decoded previews to the gallery, never a process-wide cache. File keys
// identify content, so cropping or replacing an attachment selects a new image.
@MainActor final class GalleryThumbnails: ObservableObject {
  private let images = NSCache<NSString, CGImage>()

  init() {
    images.totalCostLimit = 24 * 1024 * 1024
    images.countLimit = 96
  }

  private final class Flight {
    let task: Task<CGImage?, Never>
    var readers = 0
    init(_ task: Task<CGImage?, Never>) { self.task = task }
  }
  private var inFlight: [String: Flight] = [:]

  func thumbnail<Record: Entity>(_ key: String, row: UUID, library: Library<Record>) async -> CGImage? {
    guard !Task.isCancelled else { return nil }
    if let image = images.object(forKey: key as NSString) { return image }
    let flight: Flight
    if let existing = inFlight[key] {
      flight = existing
    } else {
      flight = Flight(Task(priority: .utility) { [images] in
        guard !Task.isCancelled, let data = try? await library.previewBytes(key, for: row),
          !Task.isCancelled else { return nil }
        let decode = Task.detached(priority: .utility) {
          Task.isCancelled ? nil : ImagePreview.thumbnail(data)
        }
        let result = await withTaskCancellationHandler(operation: { await decode.value },
          onCancel: { decode.cancel() })
        guard let image = result, !Task.isCancelled else { return nil }
        images.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height)
        return image
      })
      inFlight[key] = flight
    }
    flight.readers += 1
    return await withTaskCancellationHandler {
      let image = await flight.task.value
      if inFlight[key] === flight { inFlight[key] = nil }
      return Task.isCancelled ? nil : image
    } onCancel: {
      Task { @MainActor [weak self] in
        guard self?.inFlight[key] === flight else { return }
        flight.readers -= 1
        if flight.readers == 0 {
          self?.inFlight[key] = nil
          flight.task.cancel()
        }
      }
    }
  }
}

struct GalleryThumbnail<Record: Entity>: View {
  let library: Library<Record>
  let cache: GalleryThumbnails
  let rowID: UUID
  let key: String
  let subtitle: String
  let action: () -> Void
  @State private var thumb: CGImage?
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      ZStack(alignment: .bottomLeading) {
        Group {
          if let thumb {
            MediaPreviewImage(image: thumb, fill: true)
              .allowsHitTesting(false)
          } else {
            Rectangle().fill(.quaternary.opacity(0.5))
          }
        }
        .frame(height: 120)
        .frame(maxWidth: .infinity)
        .clipped()

        if hovering {
          LinearGradient(
            colors: [.clear, HaruColors.blackOverlay(opacity: 0.65)],
            startPoint: .center, endPoint: .bottom)
          Text(subtitle)
            .font(.caption2.weight(.medium))
            .foregroundStyle(HaruColors.onPrimaryAction)
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 6)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(hovering ? HaruColors.accent.opacity(0.7) : HaruColors.onDarkSurface.opacity(0.08), lineWidth: 1)
      )
    }
    .buttonStyle(.plain)
    .haruTooltip(String(localized: "Preview attachment"))
    .haruHover { hovering = $0 }
    .task(id: key) {
      thumb = nil
      let cg = await cache.thumbnail(key, row: rowID, library: library)
      if !Task.isCancelled { thumb = cg }
    }
  }
}
