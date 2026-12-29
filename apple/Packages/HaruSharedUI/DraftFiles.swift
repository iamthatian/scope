#if TASKS
import SwiftUI
import UniformTypeIdentifiers

struct DraftMedia: Codable, Equatable {
  var records: [String: AttachmentRecord] = [:]
  var placements: [DocumentEmbed] = []
  var runs: [RichRun]?
}

#if os(macOS)
@MainActor final class DraftEditor: ObservableObject {
  let owner = EditorOwner()
  let stagingID = UUID()
  private var cache: [String: AttachmentRecord] = [:]
  private var data: [String: Data] = [:]

  func attach(_ bytes: Data, name: String, w: TaskList) {
    guard owner.view.isEditable, !owner.view.hasMarkedText() else { return }
    do {
      let active = Set(owner.view.currentEmbeds().map { $0.1 })
      let total = active.reduce(0) { $0 + (data[$1]?.count ?? 0) }
      guard bytes.count <= TextCapture.fileLimit - total else { throw CocoaError(.fileReadTooLarge) }
      defer { w.discardStagedMedia(for: stagingID) }
      let file = try w.stageAttachment(bytes, named: name, for: stagingID)
      cache[file.id] = file
      data[file.id] = bytes
      if let embed = embed(file.id, w: w, media: nil, files: nil) { owner.view.insertEmbed(embed) }
    } catch { w.error = error.localizedDescription }
  }

  func embed(_ id: String, w: TaskList, media: DraftMedia?, files: [String: Data]?) -> HaruEmbedAttachment? {
    if let record = media?.records[id] { cache[id] = record }
    if let bytes = files?[id] { data[id] = bytes }
    guard let file = cache[id] else { return nil }
    let view = owner.view
    let embed = AttachmentFactory.makeEmbed(id: id, library: w, rowID: stagingID,
      presenter: owner.presenter, supplied: file, onSelect: { [weak view] in view?.selectEmbed(id: id) })
    if let bytes = data[id] {
      embed.loadData = { bytes }
      embed.onPreview = { [weak self, weak w] in
        guard let self, let w else { return }
        owner.presenter.presentPreview(key: file.key, name: file.name, library: w,
          rowID: stagingID, recordID: id, supplied: bytes)
      }
      embed.onSaveCopy = { [weak self, weak w] in
        guard let self, let w else { return }
        owner.presenter.saveCopy(key: file.key, name: file.name, library: w, rowID: stagingID, supplied: bytes)
      }
    }
    embed.onResize = { [weak self, weak view] fraction in
      self?.cache[id]?.displayFraction = fraction
      view?.didChangeText()
    }
    embed.onCrop = { [weak self, weak w] in
      guard let self, let w else { return }
      do {
        let bytes = try data[id] ?? w.file(file.key, for: stagingID)
        owner.presenter.cropping = ImageViewerRequest(recordID: id, rowID: stagingID,
          key: file.key, name: file.name, data: bytes)
      } catch { w.error = error.localizedDescription }
    }
    embed.onDeleteAttachment = { [weak view] in
      guard let view, view.isEditable else { return }
      view.selectEmbed(id: id)
      view.deleteBackward(nil)
    }
    embed.onRemoveEmbed = embed.onDeleteAttachment
    return embed
  }

  func crop(_ id: String, bytes: Data, w: TaskList) throws {
    guard let previous = cache[id], owner.view.currentEmbeds().contains(where: { $0.1 == id }) else { return }
    let used = Set(owner.view.currentEmbeds().map { $0.1 }).subtracting([id])
      .reduce(0) { $0 + (data[$1]?.count ?? 0) }
    guard bytes.count <= TextCapture.fileLimit - used else { throw CocoaError(.fileReadTooLarge) }
    defer { w.discardStagedMedia(for: stagingID) }
    var file = try w.stageAttachment(bytes,
      named: (previous.name as NSString).deletingPathExtension + ".png", for: stagingID)
    file.id = id
    file.displayFraction = previous.displayFraction
    cache[id] = file
    data[id] = bytes
    owner.view.didChangeText()
  }

  func projection(_ placements: [DocumentEmbed]) -> (DraftMedia?, [String: Data]?) {
    let ids = Set(placements.map(\.id))
    let files = data.filter { ids.contains($0.key) }
    let media = DraftMedia(records: cache.filter { ids.contains($0.key) }, placements: placements)
    var projected = media
    projected.runs = owner.view.textStorage.map(RichDocument.runs)
    return (projected, files.isEmpty ? nil : files)
  }
}

struct DraftWritingView: View {
  let w: TaskList
  let editor: DraftEditor
  @ObservedObject private var owner: EditorOwner
  @Binding var text: String
  @Binding var media: DraftMedia?
  @Binding var files: [String: Data]?
  let placeholder: String

  init(w: TaskList, editor: DraftEditor, text: Binding<String>, media: Binding<DraftMedia?>,
       files: Binding<[String: Data]?>, placeholder: String) {
    self.w = w
    self.editor = editor
    owner = editor.owner
    _text = text
    _media = media
    _files = files
    self.placeholder = placeholder
  }

  var body: some View {
    ZStack(alignment: .topLeading) {
      if text.isEmpty { Text(placeholder).foregroundStyle(.tertiary).allowsHitTesting(false) }
      WritingView(view: owner.view, bodyText: $text, embeds: media?.placements ?? [],
        focus: false, fitsContent: true,
        makeEmbed: { [weak editor, weak w, media, files] id in
          guard let w else { return nil }
          return editor?.embed(id, w: w, media: media, files: files)
        }, documentChanged: { value, placements in
          let projected = editor.projection(placements)
          text = value
          media = projected.0
          files = projected.1
        }, onAttachFile: { [weak owner] in owner?.pickingFile = true },
        draftRuns: media?.runs, library: w, record: nil, presenter: owner.presenter)
        .focusedValue(\.writingEditor, owner.view)
    }
    .onAppear { [owner, editor, w] in
      owner.presenter.applyDraftCrop = { [weak editor, weak w] id, data, _, _ in
        guard let w else { return }
        try editor?.crop(id, bytes: data, w: w)
      }
      owner.view.attach = { [weak editor, weak w] data, name in
        if let w { editor?.attach(data, name: name, w: w) }
      }
    }
    .fileImporter(isPresented: $owner.pickingFile, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
      do {
        for url in try result.get() {
          let access = url.startAccessingSecurityScopedResource()
          defer { if access { url.stopAccessingSecurityScopedResource() } }
          guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
            size <= TextCapture.fileLimit else { throw CocoaError(.fileReadTooLarge) }
          editor.attach(try Data(contentsOf: url), name: url.lastPathComponent, w: w)
        }
      } catch { w.error = error.localizedDescription }
    }
    .sheet(isPresented: $owner.drawing) { PencilSheet { owner.view.attach?($0, "Sketch.png") }.haruTooltipHost() }
    .attachmentPresenter(owner.presenter, library: w, rowID: editor.stagingID)
  }
}

struct DraftPaperclip: View {
  let editor: DraftEditor
  var body: some View {
    Button { editor.owner.drawing = true } label: {
      Label("Draw", systemImage: "pencil.tip").labelStyle(.iconOnly)
        .frame(width: 24, height: 24).contentShape(Rectangle())
    }.buttonStyle(.plain).haruTooltip("Draw")
    Button { editor.owner.pickingFile = true } label: {
      Label("Attach files", systemImage: "paperclip").labelStyle(.iconOnly)
        .frame(width: 24, height: 24).contentShape(Rectangle())
    }.buttonStyle(.plain).haruTooltip("Attach files")
  }
}
#else
private extension CaptureDraft {
  mutating func importFiles(_ urls: [URL]) throws {
    for url in urls where url.isFileURL {
      let access = url.startAccessingSecurityScopedResource()
      defer { if access { url.stopAccessingSecurityScopedResource() } }
      let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
      guard info.isRegularFile == true, let size = info.fileSize,
        size <= TextCapture.fileLimit else { throw CocoaError(.fileReadTooLarge) }
      try attach(Data(contentsOf: url), url.lastPathComponent)
    }
  }
}

struct DraftFileInput: ViewModifier {
  @Binding var files: [String: Data]?
  @SwiftUI.State private var failure: String?

  func body(content: Content) -> some View {
    content
      .dropDestination(for: URL.self) { urls, _ in
        guard !urls.isEmpty, urls.allSatisfy(\.isFileURL) else { return false }
        return append { try $0.importFiles(urls) }
      }
      .alert("Could not attach files", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
        Button("OK") { failure = nil }
      } message: { Text(failure ?? "") }
  }

  private func append(_ action: (inout CaptureDraft) throws -> Void) -> Bool {
    var draft = CaptureDraft(files: files ?? [:])
    do {
      try action(&draft)
      files = draft.files
      return true
    } catch {
      failure = error.localizedDescription
      return false
    }
  }
}

struct DraftFileButton: View {
  @Binding var files: [String: Data]?
  @SwiftUI.State private var picking = false
  @SwiftUI.State private var failure: String?

  var body: some View {
    MobileCapture(insert: { data, name in
      do {
        var draft = CaptureDraft(files: files ?? [:])
        try draft.attach(data, name)
        files = draft.files
      } catch { failure = error.localizedDescription }
    }, failed: { failure = $0 }).labelStyle(.iconOnly)
    Button { picking = true } label: {
      Label("Attach files", systemImage: "paperclip").labelStyle(.iconOnly)
        .frame(width: 24, height: 24).contentShape(Rectangle())
    }
    .buttonStyle(.plain).haruTooltip("Attach files")
    .fileImporter(isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
      do {
        var draft = CaptureDraft(files: files ?? [:])
        try draft.importFiles(result.get())
        files = draft.files
      } catch { failure = error.localizedDescription }
    }
    .alert("Could not attach files", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("OK") { failure = nil }
    } message: { Text(failure ?? "") }
  }
}

struct DraftFileList: View {
  @Binding var files: [String: Data]?

  var body: some View {
    ForEach((files ?? [:]).keys.sorted(), id: \.self) { name in
      HStack {
        Label(name, systemImage: "paperclip").lineLimit(1)
        Button { files?[name] = nil } label: { Image(systemName: "xmark") }
          .buttonStyle(.plain).accessibilityLabel("Remove \(name)")
      }.font(.caption).foregroundStyle(.secondary)
    }
  }
}
#endif
#endif
