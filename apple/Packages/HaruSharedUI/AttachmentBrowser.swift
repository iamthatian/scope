import Combine
import Foundation
import UniformTypeIdentifiers
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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

private struct GalleryItem<Record: Entity>: Identifiable {
  let id: String
  let row: Record
  let key: String
  let name: String
  let kind: AttachmentKind
  let bytes: Int?
  let recordID: String?
}

private func galleryIcon(for kind: AttachmentKind) -> String {
  switch kind {
  case .image: "photo"
  case .pdf: "doc.richtext"
  case .audio: "waveform"
  case .video: "film"
  case .sealed: "lock.doc"
  case .file: "doc"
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
        let result = await withTaskCancellationHandler(
          operation: { await decode.value },
          onCancel: { decode.cancel() }
        )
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

// MARK: - GalleryThumbnail

@MainActor
final class GalleryThumbnail<Record: Entity>: PlatformView {
  private let library: Library<Record>
  private let cache: GalleryThumbnails
  private let rowID: UUID
  private let key: String
  private var subtitle: String
  private var action: () -> Void

  private let canvas = MediaPreviewImage.Canvas(frame: .zero)
  private let gradientLayer = CAGradientLayer()
  private var loadTask: Task<Void, Never>?
  private var hovering = false
  #if os(macOS)
    private let captionLabel = NSTextField(labelWithString: "")
    private var tracking: NSTrackingArea?
    var contextMenuBuilder: (() -> NSMenu)?
    override var isFlipped: Bool { true }
  #else
    private let captionLabel = UILabel()
    private let contextMenuDelegate = GalleryThumbnailContextMenu()
    var contextMenuBuilder: (() -> UIMenu)? {
      get { contextMenuDelegate.contextMenuBuilder }
      set { contextMenuDelegate.contextMenuBuilder = newValue }
    }
  #endif

  init(
    library: Library<Record>,
    cache: GalleryThumbnails,
    rowID: UUID,
    key: String,
    subtitle: String,
    action: @escaping () -> Void
  ) {
    self.library = library
    self.cache = cache
    self.rowID = rowID
    self.key = key
    self.subtitle = subtitle
    self.action = action
    super.init(frame: .zero)
    setup()
    load()
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    loadTask?.cancel()
  }

  var contentKey: String { key }

  func update(subtitle: String, action: @escaping () -> Void) {
    self.subtitle = subtitle
    self.action = action
    #if os(macOS)
      captionLabel.stringValue = subtitle
      toolTip = String(localized: "Preview attachment")
      setAccessibilityLabel(
        subtitle.isEmpty ? String(localized: "Preview attachment") : subtitle)
    #else
      captionLabel.text = subtitle
      accessibilityLabel = subtitle.isEmpty
        ? String(localized: "Preview attachment") : subtitle
    #endif
  }

  private func setup() {
    canvas.install()
    addSubview(canvas)

    gradientLayer.colors = [
      PlatformColor.clear.cgColor,
      HaruColors.blackOverlay(opacity: 0.65).cgColor,
    ]
    gradientLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
    gradientLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
    gradientLayer.isHidden = true

    #if os(macOS)
      wantsLayer = true
      layer?.cornerRadius = 10
      layer?.masksToBounds = true
      layer?.backgroundColor = HaruColors.surfaceInput.cgColor
      layer?.borderWidth = 1
      layer?.borderColor = HaruColors.onDarkSurface.withAlphaComponent(0.08).cgColor
      layer?.addSublayer(gradientLayer)

      captionLabel.stringValue = subtitle
      captionLabel.font = .systemFont(ofSize: 10, weight: .medium)
      captionLabel.textColor = HaruColors.onPrimaryAction
      captionLabel.lineBreakMode = .byTruncatingTail
      captionLabel.isHidden = true
      addSubview(captionLabel)

      toolTip = String(localized: "Preview attachment")
      setAccessibilityRole(.button)
      setAccessibilityLabel(subtitle.isEmpty ? String(localized: "Preview attachment") : subtitle)
    #else
      layer.cornerRadius = 10
      clipsToBounds = true
      backgroundColor = HaruColors.surfaceInput
      layer.borderWidth = 1
      layer.borderColor = HaruColors.borderSubtle.cgColor
      layer.addSublayer(gradientLayer)

      captionLabel.text = subtitle
      captionLabel.font = .preferredFont(forTextStyle: .caption2)
      captionLabel.textColor = HaruColors.onPrimaryAction
      captionLabel.lineBreakMode = .byTruncatingTail
      captionLabel.isHidden = true
      addSubview(captionLabel)

      isAccessibilityElement = true
      accessibilityTraits = .button
      accessibilityLabel = subtitle.isEmpty ? String(localized: "Preview attachment") : subtitle

      let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
      addGestureRecognizer(tap)
      addInteraction(UIContextMenuInteraction(delegate: contextMenuDelegate))
    #endif
  }

  private func load() {
    loadTask?.cancel()
    let cache = self.cache
    let library = self.library
    let rowID = self.rowID
    let key = self.key
    loadTask = Task { [weak self] in
      let cg = await cache.thumbnail(key, row: rowID, library: library)
      guard !Task.isCancelled, let cg, let self else { return }
      self.canvas.display(MediaPreviewImage(image: cg, fill: true))
    }
  }

  private func layoutContent() {
    canvas.frame = bounds
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    gradientLayer.frame = bounds
    CATransaction.commit()
    captionLabel.frame = CGRect(x: 8, y: max(0, bounds.height - 22), width: max(0, bounds.width - 16), height: 16)
  }

  #if os(macOS)
    override func layout() {
      super.layout()
      layoutContent()
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero,
        options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
        owner: self,
        userInfo: nil
      )
      tracking = area
      addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) {
      hovering = true
      updateHoverAppearance()
    }

    override func mouseExited(with event: NSEvent) {
      hovering = false
      updateHoverAppearance()
    }

    override func mouseUp(with event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      if bounds.contains(point) { action() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      contextMenuBuilder?()
    }

    override func accessibilityPerformPress() -> Bool {
      action()
      return true
    }

    private func updateHoverAppearance() {
      gradientLayer.isHidden = !hovering
      captionLabel.isHidden = !hovering
      layer?.borderColor = hovering
        ? HaruColors.accent.withAlphaComponent(0.7).cgColor
        : HaruColors.onDarkSurface.withAlphaComponent(0.08).cgColor
    }
  #else
    override func layoutSubviews() {
      super.layoutSubviews()
      layoutContent()
    }

    @objc private func handleTap() {
      action()
    }

    override func accessibilityActivate() -> Bool {
      action()
      return true
    }
  #endif
}

#if os(iOS)
@MainActor
private final class GalleryThumbnailContextMenu: NSObject, UIContextMenuInteractionDelegate {
  var contextMenuBuilder: (() -> UIMenu)?

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let builder = contextMenuBuilder else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
      builder()
    }
  }
}
#endif

// MARK: - AttachmentBrowser

@MainActor private func collectGalleryItems<Record: Entity>(
  library: Library<Record>,
  query: String,
  recognized: [String: String]
) -> [GalleryItem<Record>] {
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
  guard !query.isEmpty else { return items }
  return items.filter { item in
    let ocr = recognized[item.key] ?? ""
    return Writing.occurrence(
      query, in: item.name + "\n" + item.row.name + "\n" + ocr) != nil
  }
}

#if os(macOS)
@MainActor
final class AttachmentBrowser<Record: Entity>: NSViewController, NSSearchFieldDelegate {
  private let library: Library<Record>
  private let open: (Record) -> Void
  private let thumbnails = GalleryThumbnails()
  private let presenter = AttachmentPresenter<Record>()

  private var query = ""
  private var busyKey: String?
  private var statusMessage: String?
  private var recognized: [String: String] = [:]
  private var ocrJob: Task<Void, Never>?
  private var preloadTask: Task<Void, Never>?
  private var observation: AnyCancellable?
  private var photoTiles: [String: GalleryThumbnail<Record>] = [:]
  private var columns = 4

  private let searchField = NSSearchField()
  private let scrollView = NSScrollView()
  private let contentStack = NSStackView()
  private let emptyContainer = NSStackView()
  private let emptyTitle = NSTextField(labelWithString: "")
  private let emptyDesc = NSTextField(wrappingLabelWithString: "")

  init(library: Library<Record>, open: @escaping (Record) -> Void) {
    self.library = library
    self.open = open
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let root = NSView(frame: CGRect(x: 0, y: 0, width: 620, height: 520))
    root.wantsLayer = true
    root.layer?.backgroundColor = HaruColors.surfaceBase.cgColor
    view = root
    preferredContentSize = CGSize(width: 620, height: 520)

    presenter.install(in: root, library: library, rowID: library.items.first?.id ?? UUID())

    let titleLabel = NSTextField(labelWithString: String(localized: "Media"))
    titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
    titleLabel.textColor = HaruColors.textPrimary

    searchField.placeholderString = String(localized: "Search media or text in images")
    searchField.delegate = self
    searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 240).isActive = true

    let doneButton = NSButton(title: String(localized: "Done"), target: self, action: #selector(closeSheet))
    doneButton.keyEquivalent = "\u{1b}"

    let header = NSStackView(views: [titleLabel, NSView(), searchField, doneButton])
    header.orientation = .horizontal
    header.alignment = .centerY
    header.spacing = 10
    header.translatesAutoresizingMaskIntoConstraints = false

    let divider = NSBox()
    divider.boxType = .separator
    divider.translatesAutoresizingMaskIntoConstraints = false

    contentStack.orientation = .vertical
    contentStack.alignment = .leading
    contentStack.spacing = 16
    contentStack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
    contentStack.translatesAutoresizingMaskIntoConstraints = false

    let clipDoc = FlippedDocumentView()
    clipDoc.translatesAutoresizingMaskIntoConstraints = false
    clipDoc.addSubview(contentStack)

    scrollView.documentView = clipDoc
    scrollView.hasVerticalScroller = true
    scrollView.drawsBackground = false
    scrollView.translatesAutoresizingMaskIntoConstraints = false

    let emptyIcon = NSImageView()
    emptyIcon.image = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)
    emptyIcon.contentTintColor = HaruColors.textSecondary
    emptyIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 30, weight: .regular)
    emptyTitle.font = .systemFont(ofSize: 15, weight: .semibold)
    emptyTitle.textColor = HaruColors.textPrimary
    emptyDesc.font = .systemFont(ofSize: 12)
    emptyDesc.textColor = HaruColors.textSecondary
    emptyDesc.alignment = .center

    emptyContainer.orientation = .vertical
    emptyContainer.alignment = .centerX
    emptyContainer.spacing = 8
    emptyContainer.translatesAutoresizingMaskIntoConstraints = false
    emptyContainer.addArrangedSubview(emptyIcon)
    emptyContainer.addArrangedSubview(emptyTitle)
    emptyContainer.addArrangedSubview(emptyDesc)

    root.addSubview(header)
    root.addSubview(divider)
    root.addSubview(scrollView)
    root.addSubview(emptyContainer)

    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
      header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

      divider.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
      divider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      divider.trailingAnchor.constraint(equalTo: root.trailingAnchor),

      scrollView.topAnchor.constraint(equalTo: divider.bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

      clipDoc.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),
      contentStack.topAnchor.constraint(equalTo: clipDoc.topAnchor),
      contentStack.leadingAnchor.constraint(equalTo: clipDoc.leadingAnchor),
      contentStack.trailingAnchor.constraint(equalTo: clipDoc.trailingAnchor),
      contentStack.bottomAnchor.constraint(equalTo: clipDoc.bottomAnchor),

      emptyContainer.centerXAnchor.constraint(equalTo: root.centerXAnchor),
      emptyContainer.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: 12),
      emptyContainer.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 24),
      emptyContainer.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -24),
    ])

    observation = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.rebuild()
    }
    rebuild()
    preloadOCR()
  }

  override func viewWillAppear() {
    super.viewWillAppear()
    if let preloadTask, !preloadTask.isCancelled { return }
    preloadOCR()
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    ocrJob?.cancel()
    preloadTask?.cancel()
    presenter.detach()
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    let next = galleryColumns()
    if next != columns {
      columns = next
      rebuild()
    }
  }

  private func galleryColumns() -> Int {
    let available = max(0, view.bounds.width - 32)
    let width = available > 0 ? available : 588
    return max(1, Int((width + 10) / (132 + 10)))
  }

  func controlTextDidChange(_ obj: Notification) {
    query = searchField.stringValue
    rebuild()
  }

  private func preloadOCR() {
    let items = collectGalleryItems(library: library, query: "", recognized: recognized)
    let keys = Set(items.map(\.key)).subtracting(recognized.keys)
    guard !keys.isEmpty else { return }
    let kind = library.kind
    preloadTask = Task(priority: .utility) { [weak self] in
      let texts = await GalleryTextReader().read(keys, kind: kind)
      guard !Task.isCancelled, !texts.isEmpty, let self else { return }
      self.recognized.merge(texts) { current, _ in current }
      self.rebuild()
    }
  }

  private func photoTile(for item: GalleryItem<Record>) -> GalleryThumbnail<Record> {
    let action: () -> Void = { [weak self] in
      guard let self else { return }
      self.presenter.presentPreview(
        key: item.key, name: item.name, library: self.library, rowID: item.row.id,
        recordID: item.recordID)
    }
    if let tile = photoTiles[item.id], tile.contentKey == item.key {
      tile.update(subtitle: item.row.name, action: action)
      return tile
    }
    photoTiles.removeValue(forKey: item.id)
    let tile = GalleryThumbnail(
      library: library,
      cache: thumbnails,
      rowID: item.row.id,
      key: item.key,
      subtitle: item.row.name,
      action: action
    )
    tile.heightAnchor.constraint(equalToConstant: 120).isActive = true
    photoTiles[item.id] = tile
    return tile
  }

  private func rebuild() {
    for sub in contentStack.arrangedSubviews {
      contentStack.removeArrangedSubview(sub)
      sub.removeFromSuperview()
    }
    let items = collectGalleryItems(library: library, query: query, recognized: recognized)
    let photos = items.filter { $0.kind == .image }
    let files = items.filter { $0.kind != .image }
    let photoIDs = Set(photos.map(\.id))
    for id in photoTiles.keys.filter({ !photoIDs.contains($0) }) {
      photoTiles.removeValue(forKey: id)?.removeFromSuperview()
    }

    if items.isEmpty {
      scrollView.isHidden = true
      emptyContainer.isHidden = false
      emptyTitle.stringValue = query.isEmpty ? String(localized: "No Media") : String(localized: "No Matching Media")
      emptyDesc.stringValue = query.isEmpty
        ? String(localized: "Photos, PDFs, recordings, and files you add will appear here.")
        : String(localized: "Try a different filename or indexed text query.")
      return
    }

    scrollView.isHidden = false
    emptyContainer.isHidden = true

    if let statusMessage {
      let msg = NSTextField(wrappingLabelWithString: statusMessage)
      msg.font = .systemFont(ofSize: 12)
      msg.textColor = HaruColors.textSecondary
      contentStack.addArrangedSubview(msg)
    }

    if !photos.isEmpty {
      let columnCount = max(1, columns)
      var idx = 0
      while idx < photos.count {
        let rowStack = NSStackView()
        rowStack.orientation = .horizontal
        rowStack.distribution = .fillEqually
        rowStack.spacing = 10
        for col in 0..<columnCount {
          let i = idx + col
          if i < photos.count {
            let item = photos[i]
            let tile = photoTile(for: item)
            tile.removeFromSuperview()
            tile.contextMenuBuilder = { [weak self] in self?.buildContextMenu(for: item) ?? NSMenu() }
            rowStack.addArrangedSubview(tile)
          } else {
            let spacer = NSView()
            spacer.heightAnchor.constraint(equalToConstant: 120).isActive = true
            rowStack.addArrangedSubview(spacer)
          }
        }
        contentStack.addArrangedSubview(rowStack)
        rowStack.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32).isActive = true
        idx += columnCount
      }
    }

    if !files.isEmpty {
      if !photos.isEmpty {
        let heading = NSTextField(labelWithString: String(localized: "Files"))
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        heading.textColor = HaruColors.textSecondary
        contentStack.addArrangedSubview(heading)
      }
      for item in files {
        let rowView = makeFileRow(item)
        contentStack.addArrangedSubview(rowView)
        rowView.widthAnchor.constraint(equalTo: contentStack.widthAnchor, constant: -32).isActive = true
      }
    }
  }

  private func makeFileRow(_ item: GalleryItem<Record>) -> NSView {
    let container = ContextMenuContainerView()
    container.wantsLayer = true
    container.layer?.backgroundColor = HaruColors.surfaceInput.cgColor
    container.layer?.cornerRadius = 10
    container.contextMenuBuilder = { [weak self] in self?.buildContextMenu(for: item) ?? NSMenu() }

    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: galleryIcon(for: item.kind), accessibilityDescription: nil)
    icon.contentTintColor = item.kind == .sealed ? HaruColors.statusWaiting : HaruColors.textSecondary
    icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 16, weight: .regular)
    icon.widthAnchor.constraint(equalToConstant: 28).isActive = true

    let nameLabel = NSTextField(labelWithString: item.name)
    nameLabel.font = .systemFont(ofSize: 13, weight: .medium)
    nameLabel.textColor = HaruColors.textPrimary
    nameLabel.lineBreakMode = .byTruncatingTail

    let meta = [item.row.name, AttachmentFactory.byteSubtitle(item.bytes)].filter { !$0.isEmpty }.joined(separator: " · ")
    let metaLabel = NSTextField(labelWithString: meta)
    metaLabel.font = .systemFont(ofSize: 11)
    metaLabel.textColor = HaruColors.textSecondary
    metaLabel.lineBreakMode = .byTruncatingTail

    let textStack = NSStackView(views: [nameLabel, metaLabel])
    textStack.orientation = .vertical
    textStack.alignment = .leading
    textStack.spacing = 2

    let ocrText = recognized[item.key] ?? ""
    if !ocrText.isEmpty {
      let snippet = NSTextField(wrappingLabelWithString: ocrText.passage(matching: query))
      snippet.font = .systemFont(ofSize: 10)
      snippet.textColor = HaruColors.textSecondary
      snippet.maximumNumberOfLines = 2
      textStack.addArrangedSubview(snippet)
    }

    let hStack = NSStackView(views: [icon, textStack, NSView()])
    hStack.orientation = .horizontal
    hStack.alignment = .centerY
    hStack.spacing = 10
    hStack.translatesAutoresizingMaskIntoConstraints = false

    if busyKey == item.key {
      let spinner = NSProgressIndicator()
      spinner.style = .spinning
      spinner.controlSize = .small
      spinner.startAnimation(nil)
      hStack.addArrangedSubview(spinner)
    }

    let previewButton = MediaButton()
    previewButton.show(
      item.kind == .sealed ? String(localized: "Unlock private text") : String(localized: "Preview attachment"),
      symbol: item.kind == .sealed ? "lock.open" : "eye"
    )
    previewButton.performAction = { [weak self] in
      guard let self else { return }
      self.presenter.presentPreview(key: item.key, name: item.name, library: self.library, rowID: item.row.id)
    }
    hStack.addArrangedSubview(previewButton)

    let openButton = MediaButton()
    openButton.show(String(localized: "Open \(Record.domain.singular)"), symbol: "arrow.up.right.square")
    openButton.performAction = { [weak self] in
      guard let self else { return }
      self.closeSheet()
      self.open(item.row)
    }
    hStack.addArrangedSubview(openButton)

    container.addSubview(hStack)
    NSLayoutConstraint.activate([
      hStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 9),
      hStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -9),
      hStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
      hStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
    ])
    return container
  }

  private func buildContextMenu(for item: GalleryItem<Record>) -> NSMenu {
    let menu = NSMenu()
    addMenuItem(to: menu, title: String(localized: "Preview")) { [weak self] in
      guard let self else { return }
      self.presenter.presentPreview(
        key: item.key, name: item.name, library: self.library, rowID: item.row.id, recordID: item.recordID
      )
    }
    addMenuItem(to: menu, title: String(localized: "Open \(Record.domain.singular)")) { [weak self] in
      guard let self else { return }
      self.closeSheet()
      self.open(item.row)
    }
    addMenuItem(to: menu, title: String(localized: "Save a copy…")) { [weak self] in
      guard let self else { return }
      self.presenter.saveCopy(key: item.key, name: item.name, library: self.library, rowID: item.row.id)
    }
    menu.addItem(.separator())
    let ocr = recognized[item.key] ?? ""
    if ocr.isEmpty {
      addMenuItem(to: menu, title: String(localized: "Recognize text (OCR)")) { [weak self] in
        self?.recognize(item.key, item.row)
      }
    } else {
      addMenuItem(to: menu, title: String(localized: "Edit indexed text")) { [weak self] in
        self?.presentIndexedTextEditor(key: item.key, initialText: ocr)
      }
      addMenuItem(to: menu, title: String(localized: "Remove indexed text")) { [weak self] in
        self?.store("", item.key)
      }
    }
    if let recordID = item.recordID {
      menu.addItem(.separator())
      addMenuItem(to: menu, title: String(localized: "Delete")) { [weak self] in
        self?.library.deleteAttachment(recordID, from: item.row.id)
      }
    }
    return menu
  }

  private func addMenuItem(to menu: NSMenu, title: String, action: @escaping () -> Void) {
    let item = NSMenuItem(title: title, action: #selector(invokeMenuAction(_:)), keyEquivalent: "")
    item.target = self
    item.representedObject = action
    menu.addItem(item)
  }

  @objc private func invokeMenuAction(_ item: NSMenuItem) {
    (item.representedObject as? () -> Void)?()
  }

  private func presentIndexedTextEditor(key: String, initialText: String) {
    guard let window = view.window else { return }
    let editor = IndexedTextEditorController(initialText: initialText) { [weak self] newText in
      guard let self else { return nil }
      self.store(newText, key)
      return self.statusMessage
    }
    let sheet = NSWindow(contentViewController: editor)
    sheet.isReleasedWhenClosed = false
    installHaruTooltips(in: sheet)
    window.beginSheet(sheet)
  }

  private func store(_ text: String, _ key: String) {
    do {
      let req = try Storage.Request(library.kind, .recognize(name: key, data: text))
      _ = try Storage.perform(req, as: String.self)
      statusMessage = nil
      recognized[key] = text
      library.refreshSearch()
      library.objectWillChange.send()
      rebuild()
    } catch {
      statusMessage = error.localizedDescription
      rebuild()
    }
  }

  private func recognize(_ key: String, _ row: Record) {
    do {
      let data = try library.file(key, for: row.id)
      busyKey = key
      statusMessage = nil
      rebuild()
      ocrJob = Task { [weak self] in
        guard let self else { return }
        defer {
          self.busyKey = nil
          self.rebuild()
        }
        do {
          let work = Task.detached(priority: .utility) { try TextRecognition.extract(data) }
          let text = try await withTaskCancellationHandler(
            operation: { try await work.value }, onCancel: { work.cancel() })
          try Task.checkCancellation()
          if text.isEmpty { self.statusMessage = "No text recognized." } else { self.store(text, key) }
        } catch { self.statusMessage = error.localizedDescription }
      }
    } catch {
      statusMessage = error.localizedDescription
      rebuild()
    }
  }

  @objc private func closeSheet() {
    if let window = view.window, let parent = window.sheetParent {
      parent.endSheet(window)
    } else {
      dismiss(nil)
    }
  }
}

private final class FlippedDocumentView: NSView {
  override var isFlipped: Bool { true }
}

private final class ContextMenuContainerView: NSView {
  var contextMenuBuilder: (() -> NSMenu)?
  override func menu(for event: NSEvent) -> NSMenu? { contextMenuBuilder?() }
}

@MainActor
private final class IndexedTextEditorController: NSViewController {
  private let initialText: String
  private let onSave: (String) -> String?
  private let textView = NSTextView()
  private let errorLabel = NSTextField(wrappingLabelWithString: "")

  init(initialText: String, onSave: @escaping (String) -> String?) {
    self.initialText = initialText
    self.onSave = onSave
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let root = NSView(frame: CGRect(x: 0, y: 0, width: 440, height: 360))
    root.wantsLayer = true
    root.layer?.backgroundColor = HaruColors.surfaceBase.cgColor
    view = root
    preferredContentSize = CGSize(width: 440, height: 360)

    let titleLabel = NSTextField(labelWithString: String(localized: "Indexed text"))
    titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
    titleLabel.textColor = HaruColors.textPrimary

    let cancelButton = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(closeSheet))
    cancelButton.keyEquivalent = "\u{1b}"
    let saveButton = NSButton(title: String(localized: "Save"), target: self, action: #selector(saveTapped))
    saveButton.keyEquivalent = "\r"
    saveButton.bezelColor = HaruColors.primaryAction

    let header = NSStackView(views: [cancelButton, NSView(), titleLabel, NSView(), saveButton])
    header.orientation = .horizontal
    header.alignment = .centerY
    header.translatesAutoresizingMaskIntoConstraints = false

    let caption = NSTextField(
      wrappingLabelWithString: String(
        localized: "This text is searchable on this device wherever the attachment appears."
      )
    )
    caption.font = .systemFont(ofSize: 12)
    caption.textColor = HaruColors.textSecondary
    caption.translatesAutoresizingMaskIntoConstraints = false

    textView.isEditable = true
    textView.isRichText = false
    textView.font = .systemFont(ofSize: 13)
    textView.textColor = HaruColors.textPrimary
    textView.backgroundColor = HaruColors.surfaceInput
    textView.string = initialText
    textView.autoresizingMask = [.width]

    let scroll = NSScrollView()
    scroll.documentView = textView
    scroll.hasVerticalScroller = true
    scroll.borderType = .bezelBorder
    scroll.translatesAutoresizingMaskIntoConstraints = false

    errorLabel.font = .systemFont(ofSize: 12)
    errorLabel.textColor = HaruColors.validationError
    errorLabel.isHidden = true
    errorLabel.translatesAutoresizingMaskIntoConstraints = false

    root.addSubview(header)
    root.addSubview(caption)
    root.addSubview(scroll)
    root.addSubview(errorLabel)

    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
      header.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      header.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

      caption.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 12),
      caption.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      caption.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

      scroll.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 10),
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      scroll.bottomAnchor.constraint(equalTo: errorLabel.topAnchor, constant: -8),

      errorLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
      errorLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
      errorLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
    ])
  }

  @objc private func saveTapped() {
    if let err = onSave(textView.string) {
      errorLabel.stringValue = err
      errorLabel.isHidden = false
    } else {
      closeSheet()
    }
  }

  @objc private func closeSheet() {
    if let window = view.window, let parent = window.sheetParent {
      parent.endSheet(window)
    } else {
      dismiss(nil)
    }
  }
}
#else
@MainActor
final class AttachmentBrowser<Record: Entity>: UIViewController, UISearchResultsUpdating {
  private let library: Library<Record>
  private let open: (Record) -> Void
  private let thumbnails = GalleryThumbnails()
  private let presenter = AttachmentPresenter<Record>()

  private var query = ""
  private var busyKey: String?
  private var statusMessage: String?
  private var recognized: [String: String] = [:]
  private var ocrJob: Task<Void, Never>?
  private var preloadTask: Task<Void, Never>?
  private var observation: AnyCancellable?
  private var photoTiles: [String: GalleryThumbnail<Record>] = [:]
  private var columns = 2

  private let searchController = UISearchController(searchResultsController: nil)
  private let scrollView = UIScrollView()
  private let contentStack = UIStackView()
  private let emptyStack = UIStackView()
  private let emptyTitle = UILabel()
  private let emptyDesc = UILabel()

  init(library: Library<Record>, open: @escaping (Record) -> Void) {
    self.library = library
    self.open = open
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "Media")
    view.backgroundColor = HaruColors.surfaceBase
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .done,
      primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
    )

    searchController.obscuresBackgroundDuringPresentation = false
    searchController.searchResultsUpdater = self
    searchController.searchBar.placeholder = String(localized: "Search media or text in images")
    navigationItem.searchController = searchController
    navigationItem.hidesSearchBarWhenScrolling = false

    presenter.install(in: view, library: library, rowID: library.items.first?.id ?? UUID())

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    contentStack.axis = .vertical
    contentStack.spacing = 16
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(contentStack)

    let emptyIcon = UIImageView(image: UIImage(systemName: "photo.on.rectangle.angled"))
    emptyIcon.tintColor = HaruColors.textSecondary
    emptyIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 32, weight: .regular)
    emptyTitle.font = .preferredFont(forTextStyle: .headline)
    emptyTitle.textColor = HaruColors.textPrimary
    emptyDesc.font = .preferredFont(forTextStyle: .subheadline)
    emptyDesc.textColor = HaruColors.textSecondary
    emptyDesc.textAlignment = .center
    emptyDesc.numberOfLines = 0

    emptyStack.axis = .vertical
    emptyStack.alignment = .center
    emptyStack.spacing = 8
    emptyStack.translatesAutoresizingMaskIntoConstraints = false
    emptyStack.addArrangedSubview(emptyIcon)
    emptyStack.addArrangedSubview(emptyTitle)
    emptyStack.addArrangedSubview(emptyDesc)

    view.addSubview(scrollView)
    view.addSubview(emptyStack)

    NSLayoutConstraint.activate([
      scrollView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      contentStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
      contentStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
      contentStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
      contentStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16),
      contentStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),

      emptyStack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      emptyStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      emptyStack.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
      emptyStack.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
    ])

    observation = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.rebuild()
    }
    rebuild()
    preloadOCR()
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    if let preloadTask, !preloadTask.isCancelled { return }
    preloadOCR()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    ocrJob?.cancel()
    preloadTask?.cancel()
    if isBeingDismissed || isMovingFromParent
      || navigationController?.isBeingDismissed == true
    {
      presenter.detach()
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    let next = galleryColumns()
    if next != columns {
      columns = next
      rebuild()
    }
  }

  private func galleryColumns() -> Int {
    let available = max(0, view.bounds.width - 32)
    let width = available > 0 ? available : 358
    return max(1, Int((width + 10) / (132 + 10)))
  }

  func updateSearchResults(for searchController: UISearchController) {
    query = searchController.searchBar.text ?? ""
    rebuild()
  }

  private func preloadOCR() {
    let items = collectGalleryItems(library: library, query: "", recognized: recognized)
    let keys = Set(items.map(\.key)).subtracting(recognized.keys)
    guard !keys.isEmpty else { return }
    let kind = library.kind
    preloadTask = Task(priority: .utility) { [weak self] in
      let texts = await GalleryTextReader().read(keys, kind: kind)
      guard !Task.isCancelled, !texts.isEmpty, let self else { return }
      self.recognized.merge(texts) { current, _ in current }
      self.rebuild()
    }
  }

  private func photoTile(for item: GalleryItem<Record>) -> GalleryThumbnail<Record> {
    let action: () -> Void = { [weak self] in
      guard let self else { return }
      self.presenter.presentPreview(
        key: item.key, name: item.name, library: self.library, rowID: item.row.id,
        recordID: item.recordID)
    }
    if let tile = photoTiles[item.id], tile.contentKey == item.key {
      tile.update(subtitle: item.row.name, action: action)
      return tile
    }
    photoTiles.removeValue(forKey: item.id)
    let tile = GalleryThumbnail(
      library: library,
      cache: thumbnails,
      rowID: item.row.id,
      key: item.key,
      subtitle: item.row.name,
      action: action
    )
    tile.heightAnchor.constraint(equalToConstant: 120).isActive = true
    photoTiles[item.id] = tile
    return tile
  }

  private func rebuild() {
    for sub in contentStack.arrangedSubviews {
      contentStack.removeArrangedSubview(sub)
      sub.removeFromSuperview()
    }
    let items = collectGalleryItems(library: library, query: query, recognized: recognized)
    let photos = items.filter { $0.kind == .image }
    let files = items.filter { $0.kind != .image }
    let photoIDs = Set(photos.map(\.id))
    for id in photoTiles.keys.filter({ !photoIDs.contains($0) }) {
      photoTiles.removeValue(forKey: id)?.removeFromSuperview()
    }

    if items.isEmpty {
      scrollView.isHidden = true
      emptyStack.isHidden = false
      emptyTitle.text = query.isEmpty ? String(localized: "No Media") : String(localized: "No Matching Media")
      emptyDesc.text = query.isEmpty
        ? String(localized: "Photos, PDFs, recordings, and files you add will appear here.")
        : String(localized: "Try a different filename or indexed text query.")
      return
    }

    scrollView.isHidden = false
    emptyStack.isHidden = true

    if let statusMessage {
      let msg = UILabel()
      msg.text = statusMessage
      msg.font = .preferredFont(forTextStyle: .caption1)
      msg.textColor = HaruColors.textSecondary
      msg.numberOfLines = 0
      contentStack.addArrangedSubview(msg)
    }

    if !photos.isEmpty {
      let columnCount = max(1, columns)
      var idx = 0
      while idx < photos.count {
        let rowStack = UIStackView()
        rowStack.axis = .horizontal
        rowStack.distribution = .fillEqually
        rowStack.spacing = 10
        for col in 0..<columnCount {
          let i = idx + col
          if i < photos.count {
            let item = photos[i]
            let tile = photoTile(for: item)
            tile.removeFromSuperview()
            tile.contextMenuBuilder = { [weak self] in self?.buildContextMenu(for: item) ?? UIMenu() }
            rowStack.addArrangedSubview(tile)
          } else {
            let spacer = UIView()
            spacer.heightAnchor.constraint(equalToConstant: 120).isActive = true
            rowStack.addArrangedSubview(spacer)
          }
        }
        contentStack.addArrangedSubview(rowStack)
        idx += columnCount
      }
    }

    if !files.isEmpty {
      if !photos.isEmpty {
        let heading = UILabel()
        heading.text = String(localized: "Files")
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.textColor = HaruColors.textSecondary
        contentStack.addArrangedSubview(heading)
      }
      for item in files {
        contentStack.addArrangedSubview(makeFileRow(item))
      }
    }
  }

  private func makeFileRow(_ item: GalleryItem<Record>) -> UIView {
    let container = ContextMenuContainerView()
    container.backgroundColor = HaruColors.surfaceInput
    container.layer.cornerRadius = 10
    container.contextMenuBuilder = { [weak self] in self?.buildContextMenu(for: item) ?? UIMenu() }

    let icon = UIImageView(image: UIImage(systemName: galleryIcon(for: item.kind)))
    icon.tintColor = item.kind == .sealed ? HaruColors.statusWaiting : HaruColors.textSecondary
    icon.contentMode = .scaleAspectFit
    icon.widthAnchor.constraint(equalToConstant: 28).isActive = true

    let nameLabel = UILabel()
    nameLabel.text = item.name
    nameLabel.font = .preferredFont(forTextStyle: .subheadline)
    nameLabel.textColor = HaruColors.textPrimary
    nameLabel.lineBreakMode = .byTruncatingTail

    let meta = [item.row.name, AttachmentFactory.byteSubtitle(item.bytes)].filter { !$0.isEmpty }.joined(separator: " · ")
    let metaLabel = UILabel()
    metaLabel.text = meta
    metaLabel.font = .preferredFont(forTextStyle: .caption1)
    metaLabel.textColor = HaruColors.textSecondary
    metaLabel.lineBreakMode = .byTruncatingTail

    let textStack = UIStackView(arrangedSubviews: [nameLabel, metaLabel])
    textStack.axis = .vertical
    textStack.spacing = 2

    let ocrText = recognized[item.key] ?? ""
    if !ocrText.isEmpty {
      let snippet = UILabel()
      snippet.text = ocrText.passage(matching: query)
      snippet.font = .preferredFont(forTextStyle: .caption2)
      snippet.textColor = HaruColors.textSecondary
      snippet.numberOfLines = 2
      textStack.addArrangedSubview(snippet)
    }

    let hStack = UIStackView(arrangedSubviews: [icon, textStack])
    hStack.axis = .horizontal
    hStack.alignment = .center
    hStack.spacing = 10
    hStack.translatesAutoresizingMaskIntoConstraints = false

    if busyKey == item.key {
      let spinner = UIActivityIndicatorView(style: .medium)
      spinner.startAnimating()
      hStack.addArrangedSubview(spinner)
    }

    let previewButton = UIButton(type: .system)
    previewButton.setImage(UIImage(systemName: item.kind == .sealed ? "lock.open" : "eye"), for: .normal)
    previewButton.accessibilityLabel = item.kind == .sealed
      ? String(localized: "Unlock private text")
      : String(localized: "Preview attachment")
    previewButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.presenter.presentPreview(key: item.key, name: item.name, library: self.library, rowID: item.row.id)
    }, for: .touchUpInside)
    previewButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
    previewButton.heightAnchor.constraint(equalToConstant: 36).isActive = true
    hStack.addArrangedSubview(previewButton)

    let openButton = UIButton(type: .system)
    openButton.setImage(UIImage(systemName: "arrow.up.right.square"), for: .normal)
    openButton.accessibilityLabel = String(localized: "Open \(Record.domain.singular)")
    openButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      self.dismiss(animated: true) {
        self.open(item.row)
      }
    }, for: .touchUpInside)
    openButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
    openButton.heightAnchor.constraint(equalToConstant: 36).isActive = true
    hStack.addArrangedSubview(openButton)

    container.addSubview(hStack)
    NSLayoutConstraint.activate([
      hStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 9),
      hStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -9),
      hStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
      hStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12),
    ])
    return container
  }

  private func buildContextMenu(for item: GalleryItem<Record>) -> UIMenu {
    var actions: [UIMenuElement] = [
      UIAction(title: String(localized: "Preview"), image: UIImage(systemName: "eye")) { [weak self] _ in
        guard let self else { return }
        self.presenter.presentPreview(
          key: item.key, name: item.name, library: self.library, rowID: item.row.id, recordID: item.recordID
        )
      },
      UIAction(title: String(localized: "Open \(Record.domain.singular)"), image: UIImage(systemName: "arrow.up.right.square")) { [weak self] _ in
        guard let self else { return }
        self.dismiss(animated: true) { self.open(item.row) }
      },
      UIAction(title: String(localized: "Save a copy…"), image: UIImage(systemName: "square.and.arrow.down")) { [weak self] _ in
        guard let self else { return }
        self.presenter.saveCopy(key: item.key, name: item.name, library: self.library, rowID: item.row.id)
      },
    ]

    let ocr = recognized[item.key] ?? ""
    if ocr.isEmpty {
      actions.append(UIAction(title: String(localized: "Recognize text (OCR)"), image: UIImage(systemName: "text.viewfinder")) { [weak self] _ in
        self?.recognize(item.key, item.row)
      })
    } else {
      actions.append(UIAction(title: String(localized: "Edit indexed text"), image: UIImage(systemName: "pencil")) { [weak self] _ in
        self?.presentIndexedTextEditor(key: item.key, initialText: ocr)
      })
      actions.append(UIAction(title: String(localized: "Remove indexed text")) { [weak self] _ in
        self?.store("", item.key)
      })
    }

    if let recordID = item.recordID {
      actions.append(UIAction(title: String(localized: "Delete"), image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in
        self?.library.deleteAttachment(recordID, from: item.row.id)
      })
    }
    return UIMenu(children: actions)
  }

  private func presentIndexedTextEditor(key: String, initialText: String) {
    let editor = IndexedTextEditorController(initialText: initialText) { [weak self] newText in
      guard let self else { return nil }
      self.store(newText, key)
      return self.statusMessage
    }
    let nav = UINavigationController(rootViewController: editor)
    present(nav, animated: true)
  }

  private func store(_ text: String, _ key: String) {
    do {
      let req = try Storage.Request(library.kind, .recognize(name: key, data: text))
      _ = try Storage.perform(req, as: String.self)
      statusMessage = nil
      recognized[key] = text
      library.refreshSearch()
      library.objectWillChange.send()
      rebuild()
    } catch {
      statusMessage = error.localizedDescription
      rebuild()
    }
  }

  private func recognize(_ key: String, _ row: Record) {
    do {
      let data = try library.file(key, for: row.id)
      busyKey = key
      statusMessage = nil
      rebuild()
      ocrJob = Task { [weak self] in
        guard let self else { return }
        defer {
          self.busyKey = nil
          self.rebuild()
        }
        do {
          let work = Task.detached(priority: .utility) { try TextRecognition.extract(data) }
          let text = try await withTaskCancellationHandler(
            operation: { try await work.value }, onCancel: { work.cancel() })
          try Task.checkCancellation()
          if text.isEmpty { self.statusMessage = "No text recognized." } else { self.store(text, key) }
        } catch { self.statusMessage = error.localizedDescription }
      }
    } catch {
      statusMessage = error.localizedDescription
      rebuild()
    }
  }
}

private final class ContextMenuContainerView: UIView, UIContextMenuInteractionDelegate {
  var contextMenuBuilder: (() -> UIMenu)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    addInteraction(UIContextMenuInteraction(delegate: self))
  }

  required init?(coder: NSCoder) { nil }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let builder = contextMenuBuilder else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in builder() }
  }
}

@MainActor
private final class IndexedTextEditorController: UIViewController {
  private let initialText: String
  private let onSave: (String) -> String?
  private let textView = UITextView()
  private let errorLabel = UILabel()

  init(initialText: String, onSave: @escaping (String) -> String?) {
    self.initialText = initialText
    self.onSave = onSave
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    title = String(localized: "Indexed text")
    view.backgroundColor = HaruColors.surfaceBase
    navigationItem.leftBarButtonItem = UIBarButtonItem(
      systemItem: .cancel,
      primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
    )
    navigationItem.rightBarButtonItem = UIBarButtonItem(
      systemItem: .save,
      primaryAction: UIAction { [weak self] _ in self?.saveTapped() }
    )

    let caption = UILabel()
    caption.text = String(localized: "This text is searchable on this device wherever the attachment appears.")
    caption.font = .preferredFont(forTextStyle: .caption1)
    caption.textColor = HaruColors.textSecondary
    caption.numberOfLines = 0
    caption.translatesAutoresizingMaskIntoConstraints = false

    textView.text = initialText
    textView.font = .preferredFont(forTextStyle: .body)
    textView.textColor = HaruColors.textPrimary
    textView.backgroundColor = HaruColors.surfaceInput
    textView.layer.cornerRadius = 8
    textView.translatesAutoresizingMaskIntoConstraints = false

    errorLabel.font = .preferredFont(forTextStyle: .caption1)
    errorLabel.textColor = HaruColors.validationError
    errorLabel.numberOfLines = 0
    errorLabel.isHidden = true
    errorLabel.translatesAutoresizingMaskIntoConstraints = false

    view.addSubview(caption)
    view.addSubview(textView)
    view.addSubview(errorLabel)

    NSLayoutConstraint.activate([
      caption.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 16),
      caption.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      caption.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),

      textView.topAnchor.constraint(equalTo: caption.bottomAnchor, constant: 12),
      textView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      textView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
      textView.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),

      errorLabel.topAnchor.constraint(equalTo: textView.bottomAnchor, constant: 8),
      errorLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      errorLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
    ])
  }

  private func saveTapped() {
    if let err = onSave(textView.text ?? "") {
      errorLabel.text = err
      errorLabel.isHidden = false
    } else {
      dismiss(animated: true)
    }
  }
}
#endif
