import Combine
import Foundation
import ImageIO
import QuickLook
import UniformTypeIdentifiers
#if os(macOS)
  import AppKit
  import QuickLookUI
#else
  import UIKit
#endif

#if os(macOS)
  @MainActor
  private final class NativeQuickLookHost: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var itemURL: URL?
    var onClose: (() -> Void)?

    func show(_ url: URL) {
      itemURL = url
      guard let panel = QLPreviewPanel.shared() else { return }
      panel.dataSource = self
      panel.delegate = self
      panel.reloadData()
      panel.makeKeyAndOrderFront(nil)
    }

    func close() {
      itemURL = nil
      if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
        panel.orderOut(nil)
      }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
      itemURL == nil ? 0 : 1
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
      itemURL as NSURL?
    }
  }
#else
  @MainActor
  private final class NativeQuickLookHost: NSObject, QLPreviewControllerDataSource, QLPreviewControllerDelegate {
    var itemURL: URL?
    var onClose: (() -> Void)?
    private weak var controller: QLPreviewController?

    func show(_ url: URL, from presenter: UIViewController) {
      itemURL = url
      let ql = QLPreviewController()
      ql.dataSource = self
      ql.delegate = self
      controller = ql
      presenter.present(ql, animated: true)
    }

    func close() {
      itemURL = nil
      if let controller, controller.presentingViewController != nil {
        controller.dismiss(animated: true)
      }
      controller = nil
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
      itemURL == nil ? 0 : 1
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
      (itemURL ?? URL(fileURLWithPath: "/")) as NSURL
    }

    func previewControllerDidDismiss(_ controller: QLPreviewController) {
      itemURL = nil
      self.controller = nil
      onClose?()
    }
  }

  @MainActor
  private final class NativeExportCoordinator: NSObject, UIDocumentPickerDelegate {
    var directory: URL?
    var onFinish: (() -> Void)?

    func export(data: Data, filename: String, from presenter: UIViewController) throws {
      let dir = try MediaStaging.make()
      let url = dir.appendingPathComponent(filename)
      try data.write(to: url, options: .atomic)
      directory = dir
      let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
      picker.delegate = self
      presenter.present(picker, animated: true)
    }

    private func cleanup() {
      if let directory { try? FileManager.default.removeItem(at: directory) }
      directory = nil
      onFinish?()
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
      cleanup()
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
      cleanup()
    }
  }
#endif

@MainActor
final class AttachmentPresenter<Record: Entity>: ObservableObject {
  #if JOURNAL
    @Published var secret: PrivateDraft?
  #endif
  #if os(iOS)
    fileprivate weak var presentingWindow: UIWindow?
    private var exportCoordinator: NativeExportCoordinator?
  #endif
  fileprivate let viewer = ImagePresentation()
  fileprivate let cropEditor = ImagePresentation()
  @Published var lightbox: ImageViewerRequest?
  var applyDraftCrop: ((String, Data, Int, Int) throws -> Void)?
  @Published var cropping: ImageViewerRequest?
  @Published var preview: URL?
  var directory: URL?

  private weak var hostView: PlatformView?
  private weak var boundLibrary: Library<Record>?
  private var boundRowID: UUID?
  private var observers = Set<AnyCancellable>()
  private let quickLook = NativeQuickLookHost()

  func install(in host: PlatformView, library: Library<Record>, rowID: UUID) {
    observers.removeAll()
    hostView = host
    boundLibrary = library
    boundRowID = rowID
    quickLook.onClose = { [weak self] in
      self?.preview = nil
      self?.clean()
    }

    $lightbox
      .receive(on: DispatchQueue.main)
      .sink { [weak self] request in
        guard let self else { return }
        if let request { self.showImage(request) } else { self.viewer.close() }
      }
      .store(in: &observers)

    $cropping
      .receive(on: DispatchQueue.main)
      .sink { [weak self] request in
        guard let self else { return }
        if let request { self.showCrop(request) } else { self.cropEditor.close() }
      }
      .store(in: &observers)

    $preview
      .receive(on: DispatchQueue.main)
      .sink { [weak self] url in
        guard let self else { return }
        if let url {
          #if os(macOS)
            self.quickLook.show(url)
          #else
            if let presenter = self.topViewController() {
              self.quickLook.show(url, from: presenter)
            }
          #endif
        } else {
          self.quickLook.close()
          self.clean()
        }
      }
      .store(in: &observers)

    #if JOURNAL
      $secret
        .receive(on: DispatchQueue.main)
        .sink { [weak self] draft in
          guard let self, let draft, let library = self.boundLibrary, let rowID = self.boundRowID else { return }
          self.presentSecret(draft, library: library, rowID: rowID)
        }
        .store(in: &observers)
    #endif
  }

  func clean() {
    if let directory { try? FileManager.default.removeItem(at: directory) }
    directory = nil
  }

  /// Close any presentation owned by a detached host without dropping the
  /// library binding, so a recycled host can present again.
  func detach() {
    lightbox = nil
    cropping = nil
    preview = nil
    #if JOURNAL
      secret = nil
    #endif
    viewer.close()
    cropEditor.close()
    quickLook.close()
    clean()
  }

  func presentPreview(
    key: String, name: String, library: Library<Record>, rowID: UUID, recordID: String? = nil,
    supplied: Data? = nil, origin: CGRect? = nil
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
        guard let presenter = topViewController() else {
          library.error = String(localized: "Unable to export attachment.")
          return
        }
        let coordinator = NativeExportCoordinator()
        coordinator.onFinish = { [weak self] in self?.exportCoordinator = nil }
        exportCoordinator = coordinator
        try coordinator.export(data: data, filename: safeName, from: presenter)
      #endif
    } catch { library.error = error.localizedDescription }
  }

  private func images(_ request: ImageViewerRequest, in library: Library<Record>) -> [AttachmentRecord] {
    guard let row = library.item(request.rowID), let files = row.attachments else { return [] }
    var seen = Set<String>()
    let embedded = (row.embeds ?? []).sorted { $0.offset < $1.offset }.compactMap { files[$0.id] }
    let all = files.values.sorted { ($0.created ?? .distantPast, $0.id) < ($1.created ?? .distantPast, $1.id) }
    return (embedded + all).filter { $0.kind == .image && seen.insert($0.id).inserted }
  }

  private func showImage(_ request: ImageViewerRequest) {
    guard let library = boundLibrary else { return }
    let files = images(request, in: library)
    let index = files.firstIndex { $0.id == request.recordID } ?? files.firstIndex { $0.key == request.key }
    let previous = index.flatMap { $0 > 0 ? files[$0 - 1] : nil }
    let next = index.flatMap { $0 + 1 < files.count ? files[$0 + 1] : nil }
    let actions = ViewerActions(
      copy: { [weak self, weak library] in
        if let library, let self, self.copyImage(data: request.data, library: library) {
          self.viewer.confirm(String(localized: "Image copied"))
        }
      },
      crop: request.recordID == nil ? nil : { [weak self] in self?.beginCrop(request) },
      link: { [weak self, weak library] in
        let link = "haru-file:" + request.key
        #if os(macOS)
          let board = NSPasteboard.general
          board.clearContents()
          guard board.setString(link, forType: .string) else { return }
        #else
          UIPasteboard.general.string = link
        #endif
        library?.feedback.post(.linkCopied())
        self?.viewer.confirm(String(localized: "Link copied"))
      },
      download: { [weak self, weak library] in
        guard let library, let self else { return }
        #if os(iOS)
          self.lightbox = nil
        #endif
        self.saveCopy(
          key: request.key, name: request.name, library: library,
          rowID: request.rowID, supplied: request.data)
      },
      previous: previous.map { file in
        { [weak self, weak library] in
          guard let library else { return }
          self?.presentPreview(key: file.key, name: file.name, library: library, rowID: request.rowID, recordID: file.id)
        }
      },
      next: next.map { file in
        { [weak self, weak library] in
          guard let library else { return }
          self?.presentPreview(key: file.key, name: file.name, library: library, rowID: request.rowID, recordID: file.id)
        }
      },
      close: { [weak self] in self?.lightbox = nil }
    )
    present(request, actions, using: viewer)
  }

  private func showCrop(_ request: ImageViewerRequest) {
    guard let library = boundLibrary else { return }
    let actions = ViewerActions(apply: { [weak self, weak library] data, width, height in
      guard let self, let library else { return }
      if let recordID = request.recordID {
        do {
          if let apply = self.applyDraftCrop {
            try apply(recordID, data, width, height)
          } else if library.item(request.rowID)?.attachments?[recordID]?.key == request.key {
            try library.replaceAttachment(recordID, bytes: data, width: width, height: height, in: request.rowID)
          } else { throw CocoaError(.fileWriteFileExists) }
        } catch { library.error = error.localizedDescription; return }
      }
      self.cropping = nil
      if self.lightbox?.key == request.key { self.lightbox = nil }
    }, close: { [weak self] in self?.cropping = nil })
    present(request, actions, using: cropEditor)
  }

  private func present(_ request: ImageViewerRequest, _ actions: ViewerActions, using session: ImagePresentation) {
    #if os(macOS)
      guard let window = hostView?.window ?? NSApp.keyWindow ?? NSApp.mainWindow else { return }
    #else
      guard let window = hostView?.window ?? presentingWindow ?? boundLibrary?.presentationController?.viewIfLoaded?.window else {
        if session === viewer { lightbox = nil } else { cropping = nil }
        boundLibrary?.error = String(localized: "Unable to open image.")
        return
      }
      presentingWindow = window
    #endif
    session.show(request, actions: actions, in: window)
  }

  #if JOURNAL
    private func presentSecret(_ draft: PrivateDraft, library: Library<Record>, rowID: UUID) {
      let editor = PrivateEditor(draft: draft) {
        try library.appendCapturedFile($0, named: "Private.harusealed", to: rowID)
      }
      #if os(macOS)
        guard let window = hostView?.window ?? NSApp.keyWindow ?? NSApp.mainWindow else {
          secret = nil
          return
        }
        let sheet = NSWindow(contentViewController: editor)
        sheet.isReleasedWhenClosed = false
        installHaruTooltips(in: sheet)
        window.beginSheet(sheet) { [weak self] _ in
          self?.secret = nil
        }
      #else
        guard let presenter = topViewController() else {
          secret = nil
          return
        }
        let nav = UINavigationController(rootViewController: editor)
        presenter.present(nav, animated: true) { [weak self] in
          self?.secret = nil
        }
      #endif
    }
  #endif

  #if os(iOS)
    private func topViewController() -> UIViewController? {
      let root = hostView?.window?.rootViewController
        ?? presentingWindow?.rootViewController
        ?? boundLibrary?.presentationController?.viewIfLoaded?.window?.rootViewController
      guard var top = root else { return nil }
      while let next = top.presentedViewController { top = next }
      return top
    }
  #endif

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

private func attachmentIcon(for kind: AttachmentKind) -> String {
  switch kind {
  case .image: "photo"
  case .pdf: "doc.richtext"
  case .audio: "waveform"
  case .video: "film"
  case .sealed: "lock.doc"
  case .file: "doc"
  }
}

// MARK: - AttachmentTools

#if os(macOS)
@MainActor
final class AttachmentTools<Record: Entity>: NSView {
  private let library: Library<Record>
  private var row: Record
  private let insert: (Data, String) -> Void
  private let single: Writing.Span?
  private let singleRecord: AttachmentRecord?
  private let presenter = AttachmentPresenter<Record>()
  private let stack = NSStackView()
  private var previewButton: NSButton?
  private var observation: AnyCancellable?

  init(
    library: Library<Record>,
    row: Record,
    insert: @escaping (Data, String) -> Void,
    single: Writing.Span? = nil,
    singleRecord: AttachmentRecord? = nil
  ) {
    self.library = library
    self.row = row
    self.insert = insert
    self.single = single
    self.singleRecord = singleRecord
    super.init(frame: .zero)
    presenter.install(in: self, library: library, rowID: row.id)
    setup()
    observation = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self, let live = self.library.item(self.row.id), live != self.row else { return }
      self.row = live
      self.refreshPreviewMenu()
    }
  }

  required init?(coder: NSCoder) { nil }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil { presenter.detach() }
  }

  private func setup() {
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    if single == nil && singleRecord == nil {
      stack.addArrangedSubview(makeButton(title: String(localized: "Version history"), symbol: "clock.arrow.circlepath", action: #selector(openHistory)))
      #if JOURNAL
        stack.addArrangedSubview(makeButton(title: String(localized: "Add private text"), symbol: "lock", action: #selector(openPrivateText)))
      #endif
      stack.addArrangedSubview(makeButton(title: String(localized: "Record audio"), symbol: "mic", action: #selector(openVoice)))
      stack.addArrangedSubview(makeButton(title: String(localized: "Attach file"), symbol: "paperclip", action: #selector(pickFile)))
    }

    let compact = singleRecord != nil || single != nil
    let label = compact ? String(localized: "Preview attachment") : String(localized: "Preview attachments")
    let button = makeButton(title: compact ? "" : label, symbol: "eye", action: #selector(showPreviewMenu(_:)))
    button.toolTip = label
    button.setAccessibilityLabel(label)
    previewButton = button
    stack.addArrangedSubview(button)
    refreshPreviewMenu()
  }

  private func makeButton(title: String, symbol: String, action: Selector) -> NSButton {
    let button = NSButton(title: title, target: self, action: action)
    button.bezelStyle = .rounded
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
    button.toolTip = title
    return button
  }

  private func previewEntries() -> [(group: String?, key: String, name: String)] {
    if let record = singleRecord { return [(nil, record.key, record.name)] }
    if let span = single, let key = span.fileKey {
      return [(nil, key, span.fileName(in: row.body) ?? "Attachment")]
    }
    var result: [(String?, String, String)] = row.orderedAttachments.map { ($0.name, $0.key, $0.name) }
    for span in Writing.spans(row.body) where span.target?.hasPrefix("haru-file:") == true {
      guard let key = span.fileKey else { continue }
      let name = span.fileName(in: row.body) ?? "Attachment"
      result.append((name, key, name))
    }
    return result
  }

  private func refreshPreviewMenu() {
    guard let button = previewButton else { return }
    let visible = singleRecord != nil || single != nil || row.hasAnyAttachments
    button.isHidden = !visible
    let entries = previewEntries()
    button.isEnabled = !entries.isEmpty
  }

  @objc private func showPreviewMenu(_ sender: NSButton) {
    let menu = NSMenu()
    for (idx, entry) in previewEntries().enumerated() {
      if idx > 0 { menu.addItem(.separator()) }
      if let group = entry.group {
        let header = NSMenuItem(title: group, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
      }
      let sealed = library.kind == .journal && entry.name.hasSuffix(".harusealed")
      let previewItem = NSMenuItem(
        title: sealed ? String(localized: "Unlock private text…") : String(localized: "Preview"),
        action: #selector(invokeClosure(_:)),
        keyEquivalent: ""
      )
      previewItem.target = self
      previewItem.representedObject = { [weak self] in
        guard let self else { return }
        self.presenter.presentPreview(key: entry.key, name: entry.name, library: self.library, rowID: self.row.id)
      }
      menu.addItem(previewItem)

      let saveItem = NSMenuItem(
        title: String(localized: "Save a copy…"),
        action: #selector(invokeClosure(_:)),
        keyEquivalent: ""
      )
      saveItem.target = self
      saveItem.representedObject = { [weak self] in
        guard let self else { return }
        self.presenter.saveCopy(key: entry.key, name: entry.name, library: self.library, rowID: self.row.id)
      }
      menu.addItem(saveItem)
    }
    menu.popUp(positioning: nil, at: CGPoint(x: 0, y: sender.bounds.height), in: sender)
  }

  @objc private func invokeClosure(_ item: NSMenuItem) {
    (item.representedObject as? () -> Void)?()
  }

  @objc private func openHistory() {
    guard let window else { return }
    let controller = VersionHistory(library: library, row: row)
    let sheet = NSWindow(contentViewController: controller)
    sheet.isReleasedWhenClosed = false
    installHaruTooltips(in: sheet)
    window.beginSheet(sheet)
  }

  #if JOURNAL
    @objc private func openPrivateText() {
      presenter.secret = PrivateDraft()
    }
  #endif

  @objc private func openVoice() {
    guard let window else { return }
    let controller = VoiceAttachment(onSave: { [weak self] data, text in
      guard let self else { return }
      try self.library.appendRecording(data, to: self.row.id, transcript: text)
    })
    let sheet = NSWindow(contentViewController: controller)
    sheet.isReleasedWhenClosed = false
    installHaruTooltips(in: sheet)
    window.beginSheet(sheet)
  }

  @objc private func pickFile() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.item]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    if panel.runModal() == .OK, let url = panel.url {
      do { try attach(url) } catch { library.error = error.localizedDescription }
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
#else
@MainActor
final class AttachmentTools<Record: Entity>: UIView, UIDocumentPickerDelegate {
  private let library: Library<Record>
  private var row: Record
  private let insert: (Data, String) -> Void
  private let single: Writing.Span?
  private let singleRecord: AttachmentRecord?
  private let presenter = AttachmentPresenter<Record>()
  private let stack = UIStackView()
  private var previewButton: UIButton?
  private var observation: AnyCancellable?

  init(
    library: Library<Record>,
    row: Record,
    insert: @escaping (Data, String) -> Void,
    single: Writing.Span? = nil,
    singleRecord: AttachmentRecord? = nil
  ) {
    self.library = library
    self.row = row
    self.insert = insert
    self.single = single
    self.singleRecord = singleRecord
    super.init(frame: .zero)
    presenter.install(in: self, library: library, rowID: row.id)
    setup()
    observation = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self, let live = self.library.item(self.row.id), live != self.row else { return }
      self.row = live
      self.refreshPreviewMenu()
    }
  }

  required init?(coder: NSCoder) { nil }

  override func willMove(toSuperview newSuperview: UIView?) {
    super.willMove(toSuperview: newSuperview)
    if newSuperview == nil { presenter.detach() }
  }

  private var presentingController: UIViewController? {
    var responder: UIResponder? = self
    while let node = responder {
      if let vc = node as? UIViewController { return vc }
      responder = node.next
    }
    return nil
  }

  private func setup() {
    stack.axis = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    if single == nil && singleRecord == nil {
      stack.addArrangedSubview(makeButton(title: String(localized: "Version history"), symbol: "clock.arrow.circlepath") { [weak self] in
        guard let self, let vc = self.presentingController else { return }
        let nav = UINavigationController(rootViewController: VersionHistory(library: self.library, row: self.row))
        vc.present(nav, animated: true)
      })
      #if JOURNAL
        stack.addArrangedSubview(makeButton(title: String(localized: "Add private text"), symbol: "lock") { [weak self] in
          self?.presenter.secret = PrivateDraft()
        })
      #endif
      stack.addArrangedSubview(makeButton(title: String(localized: "Record audio"), symbol: "mic") { [weak self] in
        guard let self, let vc = self.presentingController else { return }
        let voice = VoiceAttachment(onSave: { [weak self] data, text in
          guard let self else { return }
          try self.library.appendRecording(data, to: self.row.id, transcript: text)
        })
        let nav = UINavigationController(rootViewController: voice)
        nav.sheetPresentationController?.detents = [.medium(), .large()]
        vc.present(nav, animated: true)
      })
      stack.addArrangedSubview(makeButton(title: String(localized: "Attach file"), symbol: "paperclip") { [weak self] in
        guard let self, let vc = self.presentingController else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        picker.delegate = self
        vc.present(picker, animated: true)
      })
    }

    let compact = singleRecord != nil || single != nil
    let label = compact ? String(localized: "Preview attachment") : String(localized: "Preview attachments")
    var config = UIButton.Configuration.tinted()
    config.title = compact ? nil : label
    config.image = UIImage(systemName: "eye")
    config.imagePadding = 8
    let button = UIButton(configuration: config)
    button.accessibilityLabel = label
    button.showsMenuAsPrimaryAction = true
    previewButton = button
    stack.addArrangedSubview(button)
    refreshPreviewMenu()
  }

  private func makeButton(title: String, symbol: String, action: @escaping () -> Void) -> UIButton {
    var config = UIButton.Configuration.tinted()
    config.title = title
    config.image = UIImage(systemName: symbol)
    config.imagePadding = 8
    let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
    button.accessibilityLabel = title
    return button
  }

  private func previewEntries() -> [(group: String?, key: String, name: String)] {
    if let record = singleRecord { return [(nil, record.key, record.name)] }
    if let span = single, let key = span.fileKey {
      return [(nil, key, span.fileName(in: row.body) ?? "Attachment")]
    }
    var result: [(String?, String, String)] = row.orderedAttachments.map { ($0.name, $0.key, $0.name) }
    for span in Writing.spans(row.body) where span.target?.hasPrefix("haru-file:") == true {
      guard let key = span.fileKey else { continue }
      let name = span.fileName(in: row.body) ?? "Attachment"
      result.append((name, key, name))
    }
    return result
  }

  private func refreshPreviewMenu() {
    guard let button = previewButton else { return }
    let visible = singleRecord != nil || single != nil || row.hasAnyAttachments
    button.isHidden = !visible
    let entries = previewEntries()
    button.isEnabled = !entries.isEmpty
    let sections: [UIMenuElement] = entries.map { entry in
      let sealed = library.kind == .journal && entry.name.hasSuffix(".harusealed")
      let previewAction = UIAction(
        title: sealed ? String(localized: "Unlock private text…") : String(localized: "Preview"),
        image: UIImage(systemName: sealed ? "lock.open" : "eye")
      ) { [weak self] _ in
        guard let self else { return }
        self.presenter.presentPreview(key: entry.key, name: entry.name, library: self.library, rowID: self.row.id)
      }
      let saveAction = UIAction(
        title: String(localized: "Save a copy…"),
        image: UIImage(systemName: "square.and.arrow.down")
      ) { [weak self] _ in
        guard let self else { return }
        self.presenter.saveCopy(key: entry.key, name: entry.name, library: self.library, rowID: self.row.id)
      }
      return UIMenu(title: entry.group ?? "", options: .displayInline, children: [previewAction, saveAction])
    }
    button.menu = UIMenu(children: sections)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let url = urls.first else { return }
    do { try attach(url) } catch { library.error = error.localizedDescription }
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
#endif

// MARK: - AttachmentShelf

#if os(macOS)
@MainActor
final class AttachmentShelf<Record: Entity>: NSView {
  private let library: Library<Record>
  private var row: Record
  private let defaultExpanded: Bool
  private let onEmbed: ((AttachmentRecord) -> Void)?
  private var expandedOverride: Bool?
  private let presenter = AttachmentPresenter<Record>()
  private var observation: AnyCancellable?

  private let stack = NSStackView()
  private let toggleButton = NSButton(title: "", target: nil, action: nil)
  private let rowsStack = NSStackView()

  init(
    library: Library<Record>,
    row: Record,
    defaultExpanded: Bool = Record.domain == .tasks,
    onEmbed: ((AttachmentRecord) -> Void)? = nil
  ) {
    self.library = library
    self.row = row
    self.defaultExpanded = defaultExpanded
    self.onEmbed = onEmbed
    super.init(frame: .zero)
    presenter.install(in: self, library: library, rowID: row.id)
    setup()
    observation = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self, let live = self.library.item(self.row.id) else { return }
      let changed =
        live.orderedAttachments != self.row.orderedAttachments
        || live.embeddedAttachmentIDs != self.row.embeddedAttachmentIDs
      self.row = live
      if changed { self.rebuild() }
    }
    rebuild()
  }

  required init?(coder: NSCoder) { nil }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)
    if newWindow == nil { presenter.detach() }
  }

  private var unembedded: [AttachmentRecord] {
    let embedded = row.embeddedAttachmentIDs
    return row.orderedAttachments.filter { !embedded.contains($0.id) }
  }

  private var isExpanded: Bool {
    if let expandedOverride { return expandedOverride }
    if defaultExpanded { return !unembedded.isEmpty }
    return false
  }

  private func setup() {
    toggleButton.isBordered = false
    toggleButton.imagePosition = .imageLeading
    toggleButton.contentTintColor = HaruColors.textSecondary
    toggleButton.font = .systemFont(ofSize: 12, weight: .medium)
    toggleButton.target = self
    toggleButton.action = #selector(toggleExpanded)

    rowsStack.orientation = .vertical
    rowsStack.alignment = .leading
    rowsStack.spacing = 6

    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(toggleButton)
    stack.addArrangedSubview(rowsStack)
    rowsStack.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true

    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  @objc private func toggleExpanded() {
    expandedOverride = !isExpanded
    rebuild()
  }

  private func rebuild() {
    let items = unembedded
    isHidden = items.isEmpty
    for child in rowsStack.arrangedSubviews {
      rowsStack.removeArrangedSubview(child)
      child.removeFromSuperview()
    }
    guard !items.isEmpty else {
      invalidateIntrinsicContentSize()
      return
    }
    let summary = items.count == 1 ? "1 attachment" : "\(items.count) attachments"
    toggleButton.title = summary
    toggleButton.image = NSImage(
      systemSymbolName: isExpanded ? "chevron.down" : "chevron.right",
      accessibilityDescription: summary
    )
    toggleButton.toolTip = isExpanded ? String(localized: "Collapse attachments") : String(localized: "Expand attachments")
    rowsStack.isHidden = !isExpanded
    if isExpanded {
      for att in items {
        let rowView = makeShelfRow(att)
        rowsStack.addArrangedSubview(rowView)
        rowView.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
      }
    }
    invalidateIntrinsicContentSize()
  }

  override var intrinsicContentSize: NSSize {
    let items = unembedded
    guard !items.isEmpty else { return NSSize(width: NSView.noIntrinsicMetric, height: 0) }
    let headerHeight: CGFloat = 22
    guard isExpanded else { return NSSize(width: NSView.noIntrinsicMetric, height: headerHeight) }
    let rowsHeight = CGFloat(items.count) * 40 + CGFloat(max(0, items.count - 1)) * 6
    return NSSize(width: NSView.noIntrinsicMetric, height: headerHeight + 8 + rowsHeight)
  }

  private func makeShelfRow(_ att: AttachmentRecord) -> NSView {
    let container = NSView()
    container.wantsLayer = true
    container.layer?.backgroundColor = HaruColors.surfaceInput.cgColor
    container.layer?.cornerRadius = 8
    container.translatesAutoresizingMaskIntoConstraints = false

    let iconView = NSImageView()
    iconView.image = NSImage(systemSymbolName: attachmentIcon(for: att.kind), accessibilityDescription: nil)
    iconView.contentTintColor = att.kind == .sealed ? HaruColors.statusWaiting : HaruColors.textSecondary
    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.widthAnchor.constraint(equalToConstant: 20).isActive = true

    let nameLabel = NSTextField(labelWithString: att.name)
    nameLabel.font = .systemFont(ofSize: 13)
    nameLabel.textColor = HaruColors.textPrimary
    nameLabel.lineBreakMode = .byTruncatingTail
    nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let textStack = NSStackView(views: [nameLabel])
    textStack.orientation = .vertical
    textStack.alignment = .leading
    textStack.spacing = 1
    let meta = AttachmentFactory.byteSubtitle(att.bytes)
    if !meta.isEmpty {
      let metaLabel = NSTextField(labelWithString: meta)
      metaLabel.font = .systemFont(ofSize: 10)
      metaLabel.textColor = HaruColors.textSecondary
      textStack.addArrangedSubview(metaLabel)
    }

    let insertAction: () -> Void = { [weak self] in
      guard let self else { return }
      if let onEmbed = self.onEmbed { onEmbed(att) }
      else { self.library.embedAttachment(att.id, in: self.row.id) }
    }
    let previewAction: () -> Void = { [weak self] in
      guard let self else { return }
      self.presenter.presentPreview(key: att.key, name: att.name, library: self.library, rowID: self.row.id)
    }
    let previewLabel = att.kind == .sealed ? String(localized: "Unlock private text…") : String(localized: "Preview")
    let previewSymbol = att.kind == .sealed ? "lock.open" : "eye"

    let insertButton = MediaButton()
    insertButton.show(String(localized: "Insert inline"), symbol: "text.insert")
    insertButton.toolTip = String(localized: "Insert inline in document")
    insertButton.performAction = insertAction

    let previewButton = MediaButton()
    previewButton.show(previewLabel, symbol: previewSymbol)
    previewButton.performAction = previewAction

    let moreButton = MediaButton()
    moreButton.show(String(localized: "Attachment actions"), symbol: "ellipsis")
    moreButton.performAction = { [weak self, weak moreButton] in
      guard let self, let moreButton else { return }
      let menu = NSMenu()
      self.addMenuItem(to: menu, title: previewLabel, action: previewAction)
      self.addMenuItem(to: menu, title: String(localized: "Save a copy…")) { [weak self] in
        guard let self else { return }
        self.presenter.saveCopy(key: att.key, name: att.name, library: self.library, rowID: self.row.id)
      }
      self.addMenuItem(to: menu, title: String(localized: "Insert inline"), action: insertAction)
      menu.addItem(.separator())
      self.addMenuItem(to: menu, title: String(localized: "Delete attachment")) { [weak self] in
        guard let self else { return }
        self.library.deleteAttachment(att.id, from: self.row.id)
      }
      menu.popUp(positioning: nil, at: CGPoint(x: 0, y: moreButton.bounds.height), in: moreButton)
    }

    let hStack = NSStackView(views: [iconView, textStack, NSView(), insertButton, previewButton, moreButton])
    hStack.orientation = .horizontal
    hStack.alignment = .centerY
    hStack.spacing = 6
    hStack.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(hStack)

    NSLayoutConstraint.activate([
      container.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
      hStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
      hStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
      hStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
      hStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
    ])
    return container
  }

  private func addMenuItem(to menu: NSMenu, title: String, action: @escaping () -> Void) {
    let item = NSMenuItem(title: title, action: #selector(invokeMenu(_:)), keyEquivalent: "")
    item.target = self
    item.representedObject = action
    menu.addItem(item)
  }

  @objc private func invokeMenu(_ item: NSMenuItem) {
    (item.representedObject as? () -> Void)?()
  }
}
#else
@MainActor
final class AttachmentShelf<Record: Entity>: UIView {
  private let library: Library<Record>
  private var row: Record
  private let defaultExpanded: Bool
  private let onEmbed: ((AttachmentRecord) -> Void)?
  private var expandedOverride: Bool?
  private let presenter = AttachmentPresenter<Record>()
  private var observation: AnyCancellable?

  private let stack = UIStackView()
  private let toggleButton = UIButton(type: .system)
  private let rowsStack = UIStackView()

  init(
    library: Library<Record>,
    row: Record,
    defaultExpanded: Bool = Record.domain == .tasks,
    onEmbed: ((AttachmentRecord) -> Void)? = nil
  ) {
    self.library = library
    self.row = row
    self.defaultExpanded = defaultExpanded
    self.onEmbed = onEmbed
    super.init(frame: .zero)
    presenter.install(in: self, library: library, rowID: row.id)
    setup()
    observation = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self, let live = self.library.item(self.row.id) else { return }
      let changed =
        live.orderedAttachments != self.row.orderedAttachments
        || live.embeddedAttachmentIDs != self.row.embeddedAttachmentIDs
      self.row = live
      if changed { self.rebuild() }
    }
    rebuild()
  }

  required init?(coder: NSCoder) { nil }

  override func willMove(toSuperview newSuperview: UIView?) {
    super.willMove(toSuperview: newSuperview)
    if newSuperview == nil { presenter.detach() }
  }

  private var unembedded: [AttachmentRecord] {
    let embedded = row.embeddedAttachmentIDs
    return row.orderedAttachments.filter { !embedded.contains($0.id) }
  }

  private var isExpanded: Bool {
    if let expandedOverride { return expandedOverride }
    if defaultExpanded { return !unembedded.isEmpty }
    return false
  }

  private func setup() {
    var config = UIButton.Configuration.plain()
    config.imagePadding = 6
    config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 4)
    config.baseForegroundColor = HaruColors.textSecondary
    toggleButton.configuration = config
    toggleButton.contentHorizontalAlignment = .leading
    toggleButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.expandedOverride = !self.isExpanded
      self.rebuild()
    }, for: .touchUpInside)

    rowsStack.axis = .vertical
    rowsStack.spacing = 6

    stack.axis = .vertical
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(toggleButton)
    stack.addArrangedSubview(rowsStack)

    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  private func rebuild() {
    let items = unembedded
    isHidden = items.isEmpty
    for child in rowsStack.arrangedSubviews {
      rowsStack.removeArrangedSubview(child)
      child.removeFromSuperview()
    }
    guard !items.isEmpty else { return }
    let summary = items.count == 1 ? "1 attachment" : "\(items.count) attachments"
    var config = toggleButton.configuration ?? .plain()
    config.title = summary
    config.image = UIImage(systemName: isExpanded ? "chevron.down" : "chevron.right")
    toggleButton.configuration = config
    toggleButton.accessibilityLabel = summary
    rowsStack.isHidden = !isExpanded
    if isExpanded {
      for att in items {
        rowsStack.addArrangedSubview(makeShelfRow(att))
      }
    }
  }

  private func makeShelfRow(_ att: AttachmentRecord) -> UIView {
    let container = UIView()
    container.backgroundColor = HaruColors.surfaceInput
    container.layer.cornerRadius = 8

    let iconView = UIImageView(image: UIImage(systemName: attachmentIcon(for: att.kind)))
    iconView.tintColor = att.kind == .sealed ? HaruColors.statusWaiting : HaruColors.textSecondary
    iconView.contentMode = .scaleAspectFit
    iconView.setContentHuggingPriority(.required, for: .horizontal)
    iconView.widthAnchor.constraint(equalToConstant: 20).isActive = true

    let nameLabel = UILabel()
    nameLabel.text = att.name
    nameLabel.font = .preferredFont(forTextStyle: .subheadline)
    nameLabel.textColor = HaruColors.textPrimary
    nameLabel.lineBreakMode = .byTruncatingTail

    let textStack = UIStackView(arrangedSubviews: [nameLabel])
    textStack.axis = .vertical
    textStack.spacing = 1
    let meta = AttachmentFactory.byteSubtitle(att.bytes)
    if !meta.isEmpty {
      let metaLabel = UILabel()
      metaLabel.text = meta
      metaLabel.font = .preferredFont(forTextStyle: .caption2)
      metaLabel.textColor = HaruColors.textSecondary
      textStack.addArrangedSubview(metaLabel)
    }

    let insertAction: () -> Void = { [weak self] in
      guard let self else { return }
      if let onEmbed = self.onEmbed { onEmbed(att) }
      else { self.library.embedAttachment(att.id, in: self.row.id) }
    }
    let previewAction: () -> Void = { [weak self] in
      guard let self else { return }
      self.presenter.presentPreview(key: att.key, name: att.name, library: self.library, rowID: self.row.id)
    }
    let previewLabel = att.kind == .sealed ? String(localized: "Unlock private text…") : String(localized: "Preview")
    let previewSymbol = att.kind == .sealed ? "lock.open" : "eye"

    let insertButton = UIButton(type: .system)
    insertButton.setImage(UIImage(systemName: "text.insert"), for: .normal)
    insertButton.accessibilityLabel = "Insert inline"
    insertButton.addAction(UIAction { _ in insertAction() }, for: .touchUpInside)
    insertButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
    insertButton.heightAnchor.constraint(equalToConstant: 36).isActive = true

    let previewButton = UIButton(type: .system)
    previewButton.setImage(UIImage(systemName: previewSymbol), for: .normal)
    previewButton.accessibilityLabel = previewLabel
    previewButton.addAction(UIAction { _ in previewAction() }, for: .touchUpInside)
    previewButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
    previewButton.heightAnchor.constraint(equalToConstant: 36).isActive = true

    let moreButton = UIButton(type: .system)
    moreButton.setImage(UIImage(systemName: "ellipsis"), for: .normal)
    moreButton.accessibilityLabel = String(localized: "Attachment actions")
    moreButton.showsMenuAsPrimaryAction = true
    moreButton.menu = UIMenu(children: [
      UIAction(title: previewLabel, image: UIImage(systemName: previewSymbol)) { _ in previewAction() },
      UIAction(title: String(localized: "Save a copy…"), image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
        guard let self else { return }
        self.presenter.saveCopy(key: att.key, name: att.name, library: self.library, rowID: self.row.id)
      },
      UIAction(title: String(localized: "Insert inline"), image: UIImage(systemName: "text.insert")) { _ in insertAction() },
      UIAction(title: String(localized: "Delete attachment"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
        guard let self else { return }
        self.library.deleteAttachment(att.id, from: self.row.id)
      },
    ])
    moreButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
    moreButton.heightAnchor.constraint(equalToConstant: 36).isActive = true

    let hStack = UIStackView(arrangedSubviews: [iconView, textStack, insertButton, previewButton, moreButton])
    hStack.axis = .horizontal
    hStack.alignment = .center
    hStack.spacing = 6
    hStack.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(hStack)

    NSLayoutConstraint.activate([
      hStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
      hStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
      hStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
      hStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
    ])
    return container
  }
}
#endif

// MARK: - ImagePreview & ImageStrip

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

/// Gallery strip used in Journal review; reads both structured attachments and legacy links.
@MainActor
final class ImageStrip<Record: Entity>: PlatformView {
  private let library: Library<Record>
  private var row: Record
  private var observation: AnyCancellable?
  private var loadTasks: [Task<Void, Never>] = []
  private var active = false
  private var renderedPairs: [(key: String, title: String)] = []

  #if os(macOS)
    private let scrollView = NSScrollView()
    private let stack = NSStackView()
  #else
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
  #endif

  init(library: Library<Record>, row: Record) {
    self.library = library
    self.row = row
    super.init(frame: .zero)
    setup()
    observation = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self, let live = self.library.item(self.row.id) else { return }
      self.row = live
      let next = self.imagePairs()
      guard self.differs(next, self.renderedPairs) else { return }
      self.renderedPairs = next
      if self.active { self.reload() }
    }
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    for task in loadTasks { task.cancel() }
  }

  #if os(macOS)
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window == nil {
        if active {
          active = false
          cancelLoads()
        }
      } else if !active {
        active = true
        reload()
      }
    }
  #else
    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        if active {
          active = false
          cancelLoads()
        }
      } else if !active {
        active = true
        reload()
      }
    }
  #endif

  private func cancelLoads() {
    for task in loadTasks { task.cancel() }
    loadTasks.removeAll()
  }

  private func setup() {
    #if os(macOS)
      scrollView.hasHorizontalScroller = true
      scrollView.hasVerticalScroller = false
      scrollView.drawsBackground = false
      scrollView.translatesAutoresizingMaskIntoConstraints = false
      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.spacing = 8
      stack.translatesAutoresizingMaskIntoConstraints = false
      let document = NSView()
      document.translatesAutoresizingMaskIntoConstraints = false
      document.addSubview(stack)
      scrollView.documentView = document
      addSubview(scrollView)
      NSLayoutConstraint.activate([
        scrollView.topAnchor.constraint(equalTo: topAnchor),
        scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
        scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
        scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        stack.topAnchor.constraint(equalTo: document.topAnchor),
        stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
      ])
    #else
      scrollView.showsHorizontalScrollIndicator = true
      scrollView.showsVerticalScrollIndicator = false
      scrollView.translatesAutoresizingMaskIntoConstraints = false
      stack.axis = .horizontal
      stack.alignment = .center
      stack.spacing = 8
      stack.translatesAutoresizingMaskIntoConstraints = false
      scrollView.addSubview(stack)
      addSubview(scrollView)
      NSLayoutConstraint.activate([
        scrollView.topAnchor.constraint(equalTo: topAnchor),
        scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
        scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
        scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
        stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
        stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
        stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
      ])
    #endif
  }

  private func imagePairs() -> [(key: String, title: String)] {
    var pairs: [(key: String, title: String)] = row.orderedAttachments
      .filter { $0.kind == .image }
      .map { (key: $0.key, title: $0.name) }
    if row.body.contains("haru-file:") {
      for span in Writing.spans(row.body) {
        guard let key = span.fileKey, let name = span.fileName(in: row.body),
          UTType(filenameExtension: (name as NSString).pathExtension)?.conforms(to: .image) == true
        else { continue }
        pairs.append((key: key, title: name))
      }
    }
    return pairs
  }

  private func differs(
    _ lhs: [(key: String, title: String)], _ rhs: [(key: String, title: String)]
  ) -> Bool {
    lhs.count != rhs.count
      || zip(lhs, rhs).contains { $0.key != $1.key || $0.title != $1.title }
  }

  private func reload() {
    cancelLoads()
    for view in stack.arrangedSubviews {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
    }
    let pairs = imagePairs()
    renderedPairs = pairs
    isHidden = pairs.isEmpty
    let rowID = row.id
    let library = self.library
    for (key, title) in pairs {
      let slot = PlatformView()
      slot.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(slot)
      let task = Task { [weak slot] in
        guard let bytes = try? await library.previewBytes(key, for: rowID), !Task.isCancelled else { return }
        let decode = Task.detached(priority: .utility) {
          (ImagePreview.thumbnail(bytes), ImagePreview.originalTime(bytes))
        }
        let result = await withTaskCancellationHandler(
          operation: { await decode.value }, onCancel: { decode.cancel() })
        guard !Task.isCancelled, let slot, let cg = result.0 else { return }
        let button = PreviewSizeButton(image: cg, title: title, captured: result.1, width: 100)
        button.translatesAutoresizingMaskIntoConstraints = false
        slot.addSubview(button)
        NSLayoutConstraint.activate([
          button.topAnchor.constraint(equalTo: slot.topAnchor),
          button.bottomAnchor.constraint(equalTo: slot.bottomAnchor),
          button.leadingAnchor.constraint(equalTo: slot.leadingAnchor),
          button.trailingAnchor.constraint(equalTo: slot.trailingAnchor),
        ])
      }
      loadTasks.append(task)
    }
  }
}
