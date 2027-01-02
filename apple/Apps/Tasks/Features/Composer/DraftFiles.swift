#if TASKS
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import UniformTypeIdentifiers

struct DraftMedia: Codable, Equatable {
  var records: [String: AttachmentRecord] = [:]
  var placements: [DocumentEmbed] = []
  var runs: [RichRun]?
}

#if os(macOS)
@MainActor final class DraftEditor {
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
      embed.loadDataAsync = { bytes }
      embed.onPreview = { [weak self, weak w, weak embed] in
        guard let self, let w else { return }
        owner.presenter.presentPreview(key: file.key, name: file.name, library: w,
          rowID: stagingID, recordID: id, supplied: bytes, origin: embed?.previewOrigin?())
      }
      embed.onSaveCopy = { [weak self, weak w] in
        guard let self, let w else { return }
        owner.presenter.saveCopy(key: file.key, name: file.name, library: w, rowID: stagingID, supplied: bytes)
      }
    }
    embed.updateDraftFraction = { [weak self] fraction in
      self?.cache[id]?.displayFraction = fraction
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

  func chooseFiles(_ w: TaskList) {
    guard let window = owner.view.window, !owner.view.hasMarkedText() else { return }
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = false
    panel.beginSheetModal(for: window) { [weak self] result in
      guard let self, result == .OK, self.owner.view.window === window else { return }
      do {
        for url in panel.urls { try readDraftFile(url) { self.attach($0, name: $1, w: w) } }
      } catch { w.error = error.localizedDescription }
    }
  }
}

final class DraftWritingView: WritingView {
  private let editor: DraftEditor
  init(w: TaskList, editor: DraftEditor, text: String, media: DraftMedia?, files: [String: Data]?,
    placeholder: String, changed: @escaping (String, DraftMedia?, [String: Data]?) -> Void
  ) {
    self.editor = editor
    let owner = editor.owner
    super.init(view: owner.view, bodyText: text, embeds: media?.placements ?? [],
      fitsContent: true, placeholder: placeholder, makeEmbed: { [weak editor, weak w] id in
        guard let w else { return nil }
        return editor?.embed(id, w: w, media: media, files: files)
      }, documentChanged: { [weak editor] value, placements in
        guard let editor else { return }
        let projected = editor.projection(placements)
        changed(value, projected.0, projected.1)
      }, onAttachFile: { [weak editor] in editor?.chooseFiles(w) },
      onDraw: { [weak owner] in owner?.insertBoard() }, draftRuns: media?.runs, library: w,
      record: nil, presenter: owner.presenter)
    owner.presenter.applyDraftCrop = { [weak editor, weak w] id, data, _, _ in
      guard let w else { return }
      try editor?.crop(id, bytes: data, w: w)
    }
    owner.view.attach = { [weak editor, weak w] data, name in
      if let w { editor?.attach(data, name: name, w: w) }
    }
    owner.presenter.install(in: self, library: w, rowID: editor.stagingID)
  }
  required init?(coder: NSCoder) { nil }
}

final class DraftPaperclip: NSStackView {
  init(w: TaskList, editor: DraftEditor) {
    super.init(frame: .zero)
    orientation = .horizontal
    spacing = 2
    addArrangedSubview(DesktopButton("pencil.tip", label: "Draw") { editor.owner.insertBoard() })
    addArrangedSubview(DesktopButton("paperclip", label: "Attach files") { editor.chooseFiles(w) })
  }
  required init?(coder: NSCoder) { nil }
}
#else

@MainActor final class DraftEditor: NSObject, UIDocumentPickerDelegate {
  fileprivate let view = BodyTextView()
  fileprivate let session = WritingSession()
  fileprivate let presenter = AttachmentPresenter<Todo>()
  fileprivate let stagingID = UUID()
  fileprivate var records: [String: AttachmentRecord] = [:]
  fileprivate var files: [String: Data] = [:]
  private weak var library: TaskList?

  fileprivate var controller: UIViewController? {
    var target: UIResponder? = view
    while let node = target {
      if let controller = node as? UIViewController { return controller }
      target = node.next
    }
    return nil
  }
  func chooseFiles(_ w: TaskList) {
    guard view.markedTextRange == nil, let controller else { return }
    library = w
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
    picker.allowsMultipleSelection = true
    picker.delegate = self
    controller.present(picker, animated: true)
  }
  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let library else { return }
    do {
      for url in urls { try readDraftFile(url) { self.attach($0, name: $1, w: library) } }
    } catch { library.error = error.localizedDescription }
  }
  func attach(_ bytes: Data, name: String, w: TaskList) {
    guard view.isEditable, view.markedTextRange == nil else { return }
    do {
      let ids = Set(view.currentEmbeds().map(\.id))
      let total = ids.reduce(0) { $0 + (files[$1]?.count ?? 0) }
      guard bytes.count <= TextCapture.fileLimit - total else { throw CocoaError(.fileReadTooLarge) }
      defer { w.discardStagedMedia(for: stagingID) }
      let record = try w.stageAttachment(bytes, named: name, for: stagingID)
      records[record.id] = record
      files[record.id] = bytes
      if let embed = embed(record.id, w: w) { view.insertEmbed(embed) }
    } catch { w.error = error.localizedDescription }
  }
  fileprivate func embed(_ id: String, w: TaskList) -> HaruEmbedAttachment? {
    guard let file = records[id] else { return nil }
    let embed = AttachmentFactory.makeEmbed(id: id, library: w, rowID: stagingID, presenter: presenter, supplied: file)
    if let data = files[id] {
      embed.loadData = { data }
      embed.loadDataAsync = { data }
      embed.onPreview = { [weak self, weak w, weak embed] in
        guard let self, let w else { return }
        self.presenter.presentPreview(key: file.key, name: file.name, library: w, rowID: self.stagingID,
          recordID: id, supplied: data, origin: embed?.previewOrigin?())
      }
    }
    embed.onRemoveEmbed = { [weak view] in
      guard let view, let match = view.currentEmbeds().first(where: { $0.id == id }) else { return }
      view.selectedRange = NSRange(location: match.offset, length: 1)
      view.deleteBackward()
    }
    embed.onDeleteAttachment = embed.onRemoveEmbed
    return embed
  }
}

final class DraftWritingView: UIView, UIDropInteractionDelegate {
  private let editor: DraftEditor
  private let w: TaskList
  private let hint = UILabel()
  var textView: UITextView { editor.view }
  init(w: TaskList, editor: DraftEditor, text: String, media: DraftMedia?, files: [String: Data]?,
    placeholder: String, changed: @escaping (String, DraftMedia?, [String: Data]?) -> Void
  ) {
    self.editor = editor
    self.w = w
    super.init(frame: .zero)
    let view = editor.view
    let session = editor.session
    editor.records = media?.records ?? [:]
    editor.files = files ?? [:]
    view.backgroundColor = .clear
    view.font = .preferredFont(forTextStyle: .body)
    view.adjustsFontForContentSizeCategory = true
    view.isScrollEnabled = false
    view.accessibilityLabel = placeholder
    view.makeAttachment = { [weak editor, weak w] id in
      guard let w else { return nil }
      return editor?.embed(id, w: w)
    }
    let doc = session.document(text, runs: media?.runs, embeds: media?.placements ?? [])
    view.attributedText = doc.attributed()
    view.projection.onCharacters = { [weak session] _, _ in session?.replayChanged() }
    view.projection.observe(view.textStorage)
    view.syncEmbeds(doc.embeds)
    view.style(source: false)
    view.delegate = session
    view.inputAccessoryView = view.tools
    session.view = view
    session.resetHistory(view)
    session.onSave = { [weak self] snapshot in
      guard let self else { return }
      let ids = Set(snapshot.embeds.map(\.id))
      let files = self.editor.files.filter { ids.contains($0.key) }
      let media = DraftMedia(records: self.editor.records.filter { ids.contains($0.key) },
        placements: snapshot.embeds, runs: snapshot.runs)
      self.hint.isHidden = !snapshot.body.isEmpty
      self.invalidateIntrinsicContentSize()
      changed(snapshot.body, media, files.isEmpty ? nil : files)
    }
    hint.text = placeholder
    hint.textColor = .placeholderText
    hint.font = .preferredFont(forTextStyle: .body)
    hint.isHidden = !text.isEmpty
    addSubview(view)
    addSubview(hint)
    addInteraction(UIDropInteraction(delegate: self))
    editor.presenter.install(in: self, library: w, rowID: editor.stagingID)
  }
  required init?(coder: NSCoder) { nil }
  override var intrinsicContentSize: CGSize {
    let size = textView.sizeThatFits(CGSize(width: max(1, bounds.width), height: .greatestFiniteMagnitude))
    return CGSize(width: UIView.noIntrinsicMetric, height: max(44, size.height))
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    textView.frame = bounds
    hint.frame = CGRect(x: 34, y: 8, width: max(0, bounds.width - 44), height: 24)
  }
  func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
    session.hasItemsConforming(toTypeIdentifiers: [UTType.fileURL.identifier])
  }
  func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
    UIDropProposal(operation: .copy)
  }
  func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
    session.loadObjects(ofClass: NSURL.self) { [weak self] values in
      guard let self else { return }
      do {
        for url in values.compactMap({ $0 as? URL }) where url.isFileURL {
          try readDraftFile(url) { self.editor.attach($0, name: $1, w: self.w) }
        }
      } catch { self.w.error = error.localizedDescription }
    }
  }
}

final class DraftPaperclip: UIStackView {
  private let w: TaskList
  private let editor: DraftEditor
  private var capture: MobileCapture?
  init(w: TaskList, editor: DraftEditor) {
    self.w = w
    self.editor = editor
    super.init(frame: .zero)
    axis = .horizontal
    let button = UIButton(type: .system, primaryAction: UIAction(image: UIImage(systemName: "paperclip")) { _ in
      editor.chooseFiles(w)
    })
    button.accessibilityLabel = "Attach files"
    addArrangedSubview(button)
  }
  required init(coder: NSCoder) { fatalError("Programmatic draft controls") }
  override func didMoveToWindow() {
    super.didMoveToWindow()
    guard window != nil, capture == nil else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, let owner = self.editor.controller, self.capture == nil else { return }
      let capture = MobileCapture(owner: owner, insert: { [weak self] data, name in
        if let self { self.editor.attach(data, name: name, w: self.w) }
      }, failed: { [weak self] in self?.w.error = $0 })
      capture.configuration?.title = nil
      capture.accessibilityLabel = "Scan or draw"
      self.capture = capture
      self.insertArrangedSubview(capture, at: 0)
    }
  }
}
#endif

private func readDraftFile(_ url: URL, insert: (Data, String) -> Void) throws {
  let access = url.startAccessingSecurityScopedResource()
  defer { if access { url.stopAccessingSecurityScopedResource() } }
  let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
  guard info.isRegularFile == true, let size = info.fileSize,
    size <= TextCapture.fileLimit else { throw CocoaError(.fileReadTooLarge) }
  insert(try Data(contentsOf: url), url.lastPathComponent)
}
#endif
