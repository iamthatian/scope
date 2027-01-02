#if JOURNAL
  import Combine
  import QuickLook
  import UniformTypeIdentifiers
  #if os(macOS)
    import AppKit
    import QuickLookUI
  #else
    import UIKit
  #endif

  struct JournalMediaItem: Identifiable {
    let id: String
    let entry: Entry
    let key: String
    let name: String
    let kind: AttachmentKind
    let bytes: Int?
    let recordID: String?
  }

  private enum MediaTypeFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case photos = "Photos"
    case videos = "Videos"
    case audio = "Audio"
    case files = "Files"

    var id: String { rawValue }

    func matches(_ kind: AttachmentKind) -> Bool {
      switch self {
      case .all: true
      case .photos: kind == .image
      case .videos: kind == .video
      case .audio: kind == .audio
      case .files: kind == .pdf || kind == .file || kind == .sealed
      }
    }
  }

  @MainActor
  private func indexedJournalMedia(in w: Diary) -> [JournalMediaItem] {
    if let cached = w.mediaCache { return cached }
    var list: [JournalMediaItem] = []
    for entry in w.scopedEntries where entry.hasAnyAttachments {
      var seenKeys = Set<String>()
      for att in entry.orderedAttachments {
        seenKeys.insert(att.key)
        list.append(
          JournalMediaItem(
            id: "\(entry.id.uuidString):\(att.id)",
            entry: entry,
            key: att.key,
            name: att.name,
            kind: att.kind,
            bytes: att.bytes,
            recordID: att.id
          )
        )
      }
      for span in Writing.spans(entry.body) {
        guard let key = span.fileKey, !seenKeys.contains(key) else { continue }
        let name = span.fileName(in: entry.body) ?? "Attachment"
        let ext = (name as NSString).pathExtension.lowercased()
        let uti = UTType(filenameExtension: ext)
        let kind: AttachmentKind =
          ext == "harusealed"
          ? .sealed
          : uti?.conforms(to: .image) == true
            ? .image
            : uti?.conforms(to: .video) == true
              ? .video
              : uti?.conforms(to: .pdf) == true
                ? .pdf
                : uti?.conforms(to: .audio) == true ? .audio : .file
        list.append(
          JournalMediaItem(
            id: "\(entry.id.uuidString):legacy:\(span.start)",
            entry: entry,
            key: key,
            name: name,
            kind: kind,
            bytes: nil,
            recordID: nil
          )
        )
      }
    }
    w.mediaCache = list
    return list
  }

  private func mediaSymbol(for kind: AttachmentKind) -> String {
    switch kind {
    case .image: "photo"
    case .pdf: "doc.richtext"
    case .audio: "waveform"
    case .video: "film"
    case .sealed: "lock.doc"
    case .file: "doc"
    }
  }

  // MARK: - macOS Implementation

  #if os(macOS)
    private final class MediaFlippedView: NSView {
      override var isFlipped: Bool { true }
      var fill: NSColor = .clear { didSet { needsDisplay = true } }
      var cornerRadius: CGFloat = 0 { didSet { needsDisplay = true } }
      var borderColor: NSColor? { didSet { needsDisplay = true } }
      override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: cornerRadius, yRadius: cornerRadius)
        if fill != .clear {
          fill.setFill()
          path.fill()
        }
        if let borderColor {
          borderColor.setStroke()
          path.lineWidth = 1
          path.stroke()
        }
      }
    }

    private final class MediaFilterPill: NSButton {
      var active = false { didSet { needsDisplay = true } }
      var onTap: (() -> Void)?
      init(title: String, onTap: @escaping () -> Void) {
        self.onTap = onTap
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        target = self
        action = #selector(tapped)
        toolTip = title
        setAccessibilityLabel(title)
      }
      required init?(coder: NSCoder) { nil }
      @objc private func tapped() { onTap?() }
      override func draw(_ dirtyRect: NSRect) {
        let bg = active ? Kind.journal.stamp : HaruColors.primaryTone(opacity: 0.06)
        bg.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        let attrs: [NSAttributedString.Key: Any] = [
          .font: NSFont.systemFont(ofSize: 11.5, weight: active ? .semibold : .regular),
          .foregroundColor: active ? HaruColors.onPrimaryAction : HaruColors.textPrimary,
        ]
        let sz = (title as NSString).size(withAttributes: attrs)
        (title as NSString).draw(
          at: CGPoint(x: round((bounds.width - sz.width) / 2), y: round((bounds.height - sz.height) / 2)),
          withAttributes: attrs
        )
      }
    }

    @MainActor
    private final class MediaTileView: NSView {
      private let item: JournalMediaItem
      private let onOpenPreview: () -> Void
      private let makeMenu: () -> NSMenu
      private let canvas = MediaPreviewImage.Canvas(frame: .zero)
      private let fallbackImage = NSImageView()
      private let captionBox = MediaFlippedView()
      private let captionLabel = NSTextField(labelWithString: "")
      private var loadTask: Task<Void, Never>?

      override var isFlipped: Bool { true }

      init(
        item: JournalMediaItem,
        caption: String,
        library: Diary,
        cache: GalleryThumbnails,
        onOpenPreview: @escaping () -> Void,
        makeMenu: @escaping () -> NSMenu
      ) {
        self.item = item
        self.onOpenPreview = onOpenPreview
        self.makeMenu = makeMenu
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.backgroundColor = HaruColors.primaryTone(opacity: 0.06).cgColor

        canvas.install()
        addSubview(canvas)
        fallbackImage.imageScaling = .scaleProportionallyUpOrDown
        fallbackImage.isHidden = true
        addSubview(fallbackImage)

        captionBox.fill = HaruColors.blackOverlay(opacity: 0.45)
        addSubview(captionBox)

        captionLabel.stringValue = caption
        captionLabel.font = .systemFont(ofSize: 11, weight: .medium)
        captionLabel.textColor = HaruColors.onDarkSurface
        captionLabel.lineBreakMode = .byTruncatingTail
        captionBox.addSubview(captionLabel)

        toolTip = caption
        setAccessibilityRole(.button)
        setAccessibilityLabel(caption)

        let key = item.key
        let rowID = item.entry.id
        let kind = item.kind
        loadTask = Task { @MainActor [weak self] in
          let cg = await cache.thumbnail(key, row: rowID, library: library)
          guard let self, !Task.isCancelled else { return }
          if let cg {
            self.canvas.display(MediaPreviewImage(image: cg, fill: true))
            self.fallbackImage.isHidden = true
          } else if kind == .video {
            self.fallbackImage.image = NSImage(systemSymbolName: "film", accessibilityDescription: nil)?
              .withSymbolConfiguration(.init(pointSize: 28, weight: .regular))
            self.fallbackImage.contentTintColor = HaruColors.textSecondary
            self.fallbackImage.isHidden = false
          }
        }
      }

      required init?(coder: NSCoder) { nil }

      deinit { loadTask?.cancel() }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { loadTask?.cancel() }
        super.viewWillMove(toWindow: newWindow)
      }

      override func layout() {
        super.layout()
        canvas.frame = bounds
        fallbackImage.frame = bounds
        let barH: CGFloat = 24
        captionBox.frame = CGRect(x: 0, y: max(0, bounds.height - barH), width: bounds.width, height: barH)
        captionLabel.frame = CGRect(x: 8, y: 4, width: max(0, bounds.width - 16), height: 16)
      }

      override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
          rightMouseDown(with: event)
        } else {
          onOpenPreview()
        }
      }

      override func rightMouseDown(with event: NSEvent) {
        NSMenu.popUpContextMenu(makeMenu(), with: event, for: self)
      }
    }

    @MainActor
    private final class MediaFileRowView: NSView {
      private let makeMenu: () -> NSMenu
      private let background = MediaFlippedView()
      private let iconView = NSImageView()
      private let titleLabel = NSTextField(labelWithString: "")
      private let metaLabel = NSTextField(labelWithString: "")
      private let previewButton = NSButton()
      private let openButton = NSButton()
      private let onPreview: () -> Void
      private let onOpenEntry: () -> Void

      override var isFlipped: Bool { true }

      init(
        item: JournalMediaItem,
        showFilenames: Bool,
        onPreview: @escaping () -> Void,
        onOpenEntry: @escaping () -> Void,
        makeMenu: @escaping () -> NSMenu
      ) {
        self.onPreview = onPreview
        self.onOpenEntry = onOpenEntry
        self.makeMenu = makeMenu
        super.init(frame: .zero)

        background.fill = HaruColors.surfaceSidebar
        background.cornerRadius = 10
        background.borderColor = HaruColors.primaryTone(opacity: 0.07)
        addSubview(background)

        let tint = item.kind == .sealed ? HaruColors.statusWaiting : Kind.journal.tint
        iconView.image = NSImage(systemSymbolName: mediaSymbol(for: item.kind), accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 18, weight: .regular).applying(.init(paletteColors: [tint])))
        background.addSubview(iconView)

        titleLabel.stringValue = showFilenames ? item.name : item.entry.name
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = HaruColors.textPrimary
        titleLabel.lineBreakMode = .byTruncatingTail
        background.addSubview(titleLabel)

        let meta = [
          item.entry.date.formatted(date: .abbreviated, time: .shortened),
          AttachmentFactory.byteSubtitle(item.bytes),
        ].filter { !$0.isEmpty }.joined(separator: " · ")
        metaLabel.stringValue = meta
        metaLabel.font = .systemFont(ofSize: 11.5)
        metaLabel.textColor = HaruColors.textSecondary
        metaLabel.lineBreakMode = .byTruncatingTail
        background.addSubview(metaLabel)

        previewButton.isBordered = false
        previewButton.image = NSImage(
          systemSymbolName: item.kind == .sealed ? "lock.open" : "eye",
          accessibilityDescription: nil
        )
        previewButton.contentTintColor = HaruColors.textSecondary
        previewButton.toolTip = String(localized: "Quick Look")
        previewButton.target = self
        previewButton.action = #selector(previewTapped)
        background.addSubview(previewButton)

        openButton.isBordered = false
        openButton.image = NSImage(systemSymbolName: "arrow.up.right.square", accessibilityDescription: nil)
        openButton.contentTintColor = HaruColors.textSecondary
        openButton.toolTip = String(localized: "Open Entry")
        openButton.target = self
        openButton.action = #selector(openTapped)
        background.addSubview(openButton)
      }

      required init?(coder: NSCoder) { nil }

      @objc private func previewTapped() { onPreview() }
      @objc private func openTapped() { onOpenEntry() }

      override func rightMouseDown(with event: NSEvent) {
        NSMenu.popUpContextMenu(makeMenu(), with: event, for: self)
      }

      override func layout() {
        super.layout()
        background.frame = bounds
        let w = bounds.width
        iconView.frame = CGRect(x: 12, y: 12, width: 28, height: 28)
        let textW = max(0, w - 122)
        titleLabel.frame = CGRect(x: 50, y: 9, width: textW, height: 17)
        metaLabel.frame = CGRect(x: 50, y: 27, width: textW, height: 15)
        previewButton.frame = CGRect(x: w - 64, y: 14, width: 24, height: 24)
        openButton.frame = CGRect(x: w - 34, y: 14, width: 24, height: 24)
      }
    }

    @MainActor final class JournalMedia: NSView, NSSearchFieldDelegate, QLPreviewPanelDataSource {
      private let w: Diary
      private let open: (Entry) -> Void
      private var typeFilter: MediaTypeFilter = .all
      private var query = ""
      private var tileSize: CGFloat = 156
      private var showFilenames = false
      private var recognized = [String: String]()
      private let thumbnails = GalleryThumbnails()
      private let viewer = ImagePresentation()
      private var quickLookURL: URL?
      private var quickLookDir: URL?
      private var cancellables = Set<AnyCancellable>()

      private let header = MediaFlippedView()
      private var pills: [MediaFilterPill] = []
      private let searchField = NSSearchField()
      private let sliderIcon = NSImageView()
      private let sizeSlider = NSSlider()
      private let filenamesToggle = NSButton()
      private let divider = MediaFlippedView()
      private let scrollView = NSScrollView()
      private let docView = MediaFlippedView()
      private let emptyBox = MediaFlippedView()
      private let emptyIcon = NSImageView()
      private let emptyTitle = NSTextField(labelWithString: "")
      private let emptyBody = NSTextField(wrappingLabelWithString: "")

      private var tileViews: [MediaTileView] = []
      private var otherHeading: NSTextField?
      private var fileRowViews: [MediaFileRowView] = []
      private var contextCallbacks: [() -> Void] = []

      override var isFlipped: Bool { true }

      init(w: Diary, open: @escaping (Entry) -> Void) {
        self.w = w
        self.open = open
        super.init(frame: .zero)
        setupUI()
        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in self?.rebuild() }
          .store(in: &cancellables)
        loadRecognizedText()
        rebuild()
      }

      required init?(coder: NSCoder) { nil }

      deinit {
        if let dir = quickLookDir { try? FileManager.default.removeItem(at: dir) }
      }

      override func draw(_ dirtyRect: NSRect) {
        HaruColors.surfaceBase.setFill()
        dirtyRect.fill()
      }

      private func setupUI() {
        header.fill = HaruColors.surfaceBase
        addSubview(header)

        pills = MediaTypeFilter.allCases.map { filter in
          let pill = MediaFilterPill(title: filter.rawValue) { [weak self] in
            self?.typeFilter = filter
            self?.rebuild()
          }
          header.addSubview(pill)
          return pill
        }

        searchField.placeholderString = String(localized: "Search media…")
        searchField.delegate = self
        header.addSubview(searchField)

        sliderIcon.image = NSImage(systemSymbolName: "square.grid.3x3", accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        sliderIcon.contentTintColor = HaruColors.textSecondary
        header.addSubview(sliderIcon)

        sizeSlider.minValue = 100
        sizeSlider.maxValue = 220
        sizeSlider.doubleValue = Double(tileSize)
        sizeSlider.controlSize = .small
        sizeSlider.target = self
        sizeSlider.action = #selector(sliderChanged)
        header.addSubview(sizeSlider)

        filenamesToggle.title = String(localized: "Filenames")
        filenamesToggle.setButtonType(.pushOnPushOff)
        filenamesToggle.bezelStyle = .rounded
        filenamesToggle.controlSize = .small
        filenamesToggle.target = self
        filenamesToggle.action = #selector(toggleFilenames)
        header.addSubview(filenamesToggle)

        divider.fill = HaruColors.divider
        addSubview(divider)

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = docView
        addSubview(scrollView)

        emptyBox.fill = HaruColors.surfaceBase
        addSubview(emptyBox)
        emptyIcon.image = NSImage(systemSymbolName: "photo.on.rectangle.angled", accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 34, weight: .light))
        emptyIcon.contentTintColor = HaruColors.textTertiary
        emptyTitle.font = .systemFont(ofSize: 16, weight: .semibold)
        emptyTitle.textColor = HaruColors.textPrimary
        emptyTitle.alignment = .center
        emptyBody.font = .systemFont(ofSize: 12.5)
        emptyBody.textColor = HaruColors.textSecondary
        emptyBody.alignment = .center
        for sub in [emptyIcon, emptyTitle, emptyBody] { emptyBox.addSubview(sub) }
      }

      func controlTextDidChange(_ obj: Notification) {
        query = searchField.stringValue
        rebuild()
      }

      @objc private func sliderChanged() {
        tileSize = CGFloat(sizeSlider.doubleValue)
        layoutDocument()
      }

      @objc private func toggleFilenames() {
        showFilenames = filenamesToggle.state == .on
        rebuild()
      }

      private var filteredItems: [JournalMediaItem] {
        let all = indexedJournalMedia(in: w)
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return all.filter { item in
          guard typeFilter.matches(item.kind) else { return false }
          guard searching else { return true }
          let ocr = recognized[item.key] ?? ""
          return Writing.occurrence(query, in: item.entry.name + "\n" + item.name + "\n" + ocr) != nil
        }
      }

      private func rebuild() {
        for (pill, filter) in zip(pills, MediaTypeFilter.allCases) {
          pill.active = typeFilter == filter
        }

        let items = filteredItems
        let empty = items.isEmpty
        emptyBox.isHidden = !empty
        scrollView.isHidden = empty
        if empty {
          emptyTitle.stringValue = query.isEmpty ? String(localized: "No Media") : String(localized: "No Matching Media")
          emptyBody.stringValue = query.isEmpty
            ? String(localized: "Photos, videos, recordings, and files from your entries appear here.")
            : String(localized: "Try a different search query or media filter.")
          needsLayout = true
          return
        }

        docView.subviews.forEach { $0.removeFromSuperview() }
        tileViews.removeAll()
        fileRowViews.removeAll()
        otherHeading = nil
        contextCallbacks.removeAll()

        let visualItems = items.filter { $0.kind == .image || $0.kind == .video }
        let otherItems = items.filter { $0.kind != .image && $0.kind != .video }

        for item in visualItems {
          let caption = showFilenames ? item.name : item.entry.name
          let tile = MediaTileView(
            item: item,
            caption: caption,
            library: w,
            cache: thumbnails,
            onOpenPreview: { [weak self] in self?.previewItem(item) },
            makeMenu: { [weak self] in self?.buildMenu(for: item, allowDelete: true) ?? NSMenu() }
          )
          docView.addSubview(tile)
          tileViews.append(tile)
        }

        if !otherItems.isEmpty {
          if !visualItems.isEmpty {
            let heading = NSTextField(labelWithString: String(localized: "Audio & Files"))
            heading.font = .systemFont(ofSize: 15, weight: .semibold)
            heading.textColor = HaruColors.textSecondary
            docView.addSubview(heading)
            otherHeading = heading
          }
          for item in otherItems {
            let row = MediaFileRowView(
              item: item,
              showFilenames: showFilenames,
              onPreview: { [weak self] in self?.previewItem(item) },
              onOpenEntry: { [weak self] in self?.open(item.entry) },
              makeMenu: { [weak self] in self?.buildMenu(for: item, allowDelete: false) ?? NSMenu() }
            )
            docView.addSubview(row)
            fileRowViews.append(row)
          }
        }

        layoutDocument()
        needsLayout = true
      }

      private func buildMenu(for item: JournalMediaItem, allowDelete: Bool) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, symbol: String, destructive: Bool = false, action: @escaping () -> Void) {
          let idx = contextCallbacks.count
          contextCallbacks.append(action)
          let mi = NSMenuItem(title: title, action: #selector(invokeContext(_:)), keyEquivalent: "")
          mi.target = self
          mi.tag = idx
          mi.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
          if destructive {
            mi.attributedTitle = NSAttributedString(
              string: title,
              attributes: [.foregroundColor: HaruColors.destructive]
            )
          }
          menu.addItem(mi)
        }
        add(String(localized: "Quick Look"), symbol: "eye") { [weak self] in self?.previewItem(item) }
        add(String(localized: "Open Entry"), symbol: "arrow.up.right.square") { [weak self] in self?.open(item.entry) }
        add(String(localized: "Save a Copy…"), symbol: "square.and.arrow.down") { [weak self] in self?.saveCopy(item) }
        if allowDelete, let recordID = item.recordID {
          menu.addItem(.separator())
          add(String(localized: "Delete Attachment"), symbol: "trash", destructive: true) { [weak self] in
            self?.w.deleteAttachment(recordID, from: item.entry.id)
          }
        }
        return menu
      }

      @objc private func invokeContext(_ sender: NSMenuItem) {
        guard sender.tag >= 0 && sender.tag < contextCallbacks.count else { return }
        contextCallbacks[sender.tag]()
      }

      private func previewItem(_ item: JournalMediaItem) {
        do {
          let data = try w.file(item.key, for: item.entry.id)
          if item.kind == .image, let window = window ?? NSApp.keyWindow ?? NSApp.mainWindow {
            let req = ImageViewerRequest(
              recordID: item.recordID,
              rowID: item.entry.id,
              key: item.key,
              name: item.name,
              data: data
            )
            let actions = ViewerActions(
              copy: { [weak self] in
                guard let self, let cg = ImageTransform.fullImage(data) else { return }
                let board = NSPasteboard.general
                board.clearContents()
                board.writeObjects([NSImage(cgImage: cg, size: .zero)])
                self.w.feedback.success("Image copied")
              },
              download: { [weak self] in self?.saveCopy(item) },
              close: { [weak self] in self?.viewer.close() }
            )
            viewer.show(req, actions: actions, in: window)
            return
          }
          if let dir = quickLookDir { try? FileManager.default.removeItem(at: dir) }
          let folder = try MediaStaging.make()
          quickLookDir = folder
          let safe = String(item.name.prefix(70))
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
          let url = folder.appendingPathComponent("Haru-" + safe)
          try data.write(to: url, options: .atomic)
          quickLookURL = url
          if let panel = QLPreviewPanel.shared() {
            panel.dataSource = self
            panel.reloadData()
            panel.makeKeyAndOrderFront(nil)
          }
        } catch {
          w.error = error.localizedDescription
        }
      }

      private func saveCopy(_ item: JournalMediaItem) {
        do {
          let data = try w.file(item.key, for: item.entry.id)
          let safeName = item.name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
          let panel = NSSavePanel()
          panel.nameFieldStringValue = safeName
          panel.canCreateDirectories = true
          if panel.runModal() == .OK, let url = panel.url {
            try data.write(to: url, options: .atomic)
          }
        } catch {
          w.error = error.localizedDescription
        }
      }

      func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        quickLookURL == nil ? 0 : 1
      }

      func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        quickLookURL as NSURL?
      }

      private func loadRecognizedText() {
        for item in indexedJournalMedia(in: w) where recognized[item.key] == nil {
          if let req = try? Storage.Request(w.kind, .recognized(name: item.key)),
            let text = try? Storage.perform(req, as: String.self).name
          {
            recognized[item.key] = text
          }
        }
      }

      private func layoutDocument() {
        let pad: CGFloat = 18
        let width = max(200, scrollView.contentSize.width)
        let inner = max(120, width - pad * 2)
        var y = pad

        if !tileViews.isEmpty {
          let gap: CGFloat = 12
          let cols = max(1, Int(floor((inner + gap) / (tileSize + gap))))
          let cellW = floor((inner - gap * CGFloat(cols - 1)) / CGFloat(cols))
          for (idx, tile) in tileViews.enumerated() {
            let col = idx % cols
            let row = idx / cols
            tile.frame = CGRect(
              x: pad + CGFloat(col) * (cellW + gap),
              y: y + CGFloat(row) * (cellW + gap),
              width: cellW,
              height: cellW
            )
          }
          let rows = (tileViews.count + cols - 1) / cols
          y += CGFloat(rows) * cellW + CGFloat(max(0, rows - 1)) * gap + 20
        }

        if let heading = otherHeading {
          heading.frame = CGRect(x: pad, y: y, width: inner, height: 22)
          y += 30
        }

        for row in fileRowViews {
          row.frame = CGRect(x: pad, y: y, width: inner, height: 52)
          y += 60
        }

        docView.frame = CGRect(x: 0, y: 0, width: width, height: max(scrollView.contentSize.height, y + pad))
      }

      override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        let headerH: CGFloat = 76
        header.frame = CGRect(x: 0, y: 0, width: w, height: headerH)

        var px: CGFloat = 14
        for pill in pills {
          let sz = (pill.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .semibold)])
          let pw = ceil(sz.width) + 20
          pill.frame = CGRect(x: px, y: 10, width: pw, height: 24)
          px += pw + 6
        }

        let toggleW: CGFloat = 80
        let sliderW: CGFloat = 72
        let searchW = max(120, w - 28 - toggleW - sliderW - 34)
        searchField.frame = CGRect(x: 14, y: 42, width: searchW, height: 24)
        sliderIcon.frame = CGRect(x: searchField.frame.maxX + 10, y: 46, width: 16, height: 16)
        sizeSlider.frame = CGRect(x: sliderIcon.frame.maxX + 4, y: 44, width: sliderW, height: 20)
        filenamesToggle.frame = CGRect(x: max(sizeSlider.frame.maxX + 8, w - 14 - toggleW), y: 43, width: toggleW, height: 22)

        divider.frame = CGRect(x: 0, y: headerH, width: w, height: 1)
        let contentFrame = CGRect(x: 0, y: headerH + 1, width: w, height: max(0, h - headerH - 1))
        scrollView.frame = contentFrame
        emptyBox.frame = contentFrame

        let cy = contentFrame.height / 2
        emptyIcon.frame = CGRect(x: (w - 44) / 2, y: cy - 60, width: 44, height: 44)
        emptyTitle.frame = CGRect(x: 24, y: cy - 10, width: max(0, w - 48), height: 22)
        emptyBody.frame = CGRect(x: max(24, (w - 360) / 2), y: cy + 16, width: min(360, max(0, w - 48)), height: 40)

        layoutDocument()
      }
    }
  #else
    @MainActor
    private final class MediaTileButton: UIButton {
      private let placeholderView = UIImageView(image: UIImage(systemName: "photo"))
      private let thumbnailView = UIImageView()
      private let makeMenu: () -> UIMenu
      private var loadTask: Task<Void, Never>?
      private var loadToken = 0
      private var key = ""
      private var rowID = UUID()
      private var kind: AttachmentKind = .file
      private var library: Diary?
      private var cache: GalleryThumbnails?

      init(caption: String, onPreview: @escaping () -> Void, makeMenu: @escaping () -> UIMenu) {
        self.makeMenu = makeMenu
        super.init(frame: .zero)
        backgroundColor = HaruColors.primaryTone(opacity: 0.06)
        layer.cornerRadius = 10
        clipsToBounds = true
        addAction(UIAction { _ in onPreview() }, for: .touchUpInside)
        addInteraction(UIContextMenuInteraction(delegate: self))
        accessibilityLabel = caption

        placeholderView.contentMode = .center
        placeholderView.tintColor = HaruColors.textTertiary
        placeholderView.isUserInteractionEnabled = false
        placeholderView.isAccessibilityElement = false
        placeholderView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholderView)

        thumbnailView.contentMode = .scaleAspectFill
        thumbnailView.clipsToBounds = true
        thumbnailView.isHidden = true
        thumbnailView.isUserInteractionEnabled = false
        thumbnailView.isAccessibilityElement = false
        thumbnailView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(thumbnailView)

        let captionBg = UIView()
        captionBg.backgroundColor = HaruColors.blackOverlay(opacity: 0.45)
        captionBg.isUserInteractionEnabled = false
        captionBg.translatesAutoresizingMaskIntoConstraints = false
        addSubview(captionBg)

        let captionLabel = UILabel()
        captionLabel.text = caption
        captionLabel.font = .preferredFont(forTextStyle: .caption2)
        captionLabel.textColor = HaruColors.onDarkSurface
        captionLabel.lineBreakMode = .byTruncatingTail
        captionLabel.translatesAutoresizingMaskIntoConstraints = false
        captionBg.addSubview(captionLabel)

        NSLayoutConstraint.activate([
          placeholderView.topAnchor.constraint(equalTo: topAnchor),
          placeholderView.leadingAnchor.constraint(equalTo: leadingAnchor),
          placeholderView.trailingAnchor.constraint(equalTo: trailingAnchor),
          placeholderView.bottomAnchor.constraint(equalTo: bottomAnchor),
          thumbnailView.topAnchor.constraint(equalTo: topAnchor),
          thumbnailView.leadingAnchor.constraint(equalTo: leadingAnchor),
          thumbnailView.trailingAnchor.constraint(equalTo: trailingAnchor),
          thumbnailView.bottomAnchor.constraint(equalTo: bottomAnchor),
          captionBg.leadingAnchor.constraint(equalTo: leadingAnchor),
          captionBg.trailingAnchor.constraint(equalTo: trailingAnchor),
          captionBg.bottomAnchor.constraint(equalTo: bottomAnchor),
          captionBg.heightAnchor.constraint(equalToConstant: 24),
          captionBg.topAnchor.constraint(greaterThanOrEqualTo: topAnchor),
          captionLabel.leadingAnchor.constraint(equalTo: captionBg.leadingAnchor, constant: 8),
          captionLabel.trailingAnchor.constraint(equalTo: captionBg.trailingAnchor, constant: -8),
          captionLabel.centerYAnchor.constraint(equalTo: captionBg.centerYAnchor),
        ])
      }

      required init?(coder: NSCoder) { nil }

      deinit { loadTask?.cancel() }

      func prepare(item: JournalMediaItem, library: Diary, cache: GalleryThumbnails) {
        key = item.key
        rowID = item.entry.id
        kind = item.kind
        self.library = library
        self.cache = cache
        if window != nil { loadIfNeeded() }
      }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelLoad() } else { loadIfNeeded() }
      }

      func cancelLoad() {
        loadToken &+= 1
        loadTask?.cancel()
        loadTask = nil
      }

      func resume() {
        loadIfNeeded()
      }

      private func loadIfNeeded() {
        guard thumbnailView.image == nil, loadTask == nil, !key.isEmpty,
          let library, let cache
        else { return }
        loadToken &+= 1
        let expected = loadToken
        let key = self.key
        let rowID = self.rowID
        let kind = self.kind
        loadTask = Task { @MainActor [weak self] in
          let cg = await cache.thumbnail(key, row: rowID, library: library)
          guard let self, self.loadToken == expected, !Task.isCancelled else { return }
          self.loadTask = nil
          if let cg {
            self.thumbnailView.image = UIImage(cgImage: cg)
            self.thumbnailView.isHidden = false
            self.placeholderView.isHidden = true
          } else if kind == .video {
            self.placeholderView.image = UIImage(systemName: "film")
            self.placeholderView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(
              pointSize: 28, weight: .regular)
            self.placeholderView.tintColor = HaruColors.textSecondary
            self.placeholderView.isHidden = false
          }
        }
      }

      override func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
      ) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
          self?.makeMenu() ?? UIMenu()
        }
      }
    }

    @MainActor
    private final class MediaFileCard: UIView, UIContextMenuInteractionDelegate {
      private let makeMenu: () -> UIMenu

      init(makeMenu: @escaping () -> UIMenu) {
        self.makeMenu = makeMenu
        super.init(frame: .zero)
        addInteraction(UIContextMenuInteraction(delegate: self))
      }

      required init?(coder: NSCoder) { nil }

      func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
      ) -> UIContextMenuConfiguration? {
        UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
          self?.makeMenu() ?? UIMenu()
        }
      }
    }

    @MainActor final class JournalMedia: UIViewController, UITextFieldDelegate, QLPreviewControllerDataSource {
      private let w: Diary
      private let open: (Entry) -> Void
      private var typeFilter: MediaTypeFilter = .all
      private var query = ""
      private var showFilenames = false
      private var recognized = [String: String]()
      private let thumbnails = GalleryThumbnails()
      private let viewer = ImagePresentation()
      private var needsRebuild = false
      private var isVisible = false
      private var quickLookURL: URL?
      private var quickLookDir: URL?
      private var cancellables = Set<AnyCancellable>()

      private let pillsScroll = UIScrollView()
      private let pillsStack = UIStackView()
      private var pillButtons: [UIButton] = []
      private let searchField = UISearchTextField()
      private let filenamesButton = UIButton(type: .system)
      private let contentScroll = UIScrollView()
      private let contentStack = UIStackView()
      private let emptyStack = UIStackView()
      private let emptyTitle = UILabel()
      private let emptyBody = UILabel()

      init(w: Diary, open: @escaping (Entry) -> Void) {
        self.w = w
        self.open = open
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { nil }

      deinit {
        if let dir = quickLookDir { try? FileManager.default.removeItem(at: dir) }
      }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfaceBase
        setupUI()
        w.objectWillChange
          .receive(on: DispatchQueue.main)
          .sink { [weak self] _ in
            guard let self else { return }
            if !self.isVisible || self.viewIfLoaded?.window == nil {
              self.needsRebuild = true
            } else {
              self.rebuild()
            }
          }
          .store(in: &cancellables)
        loadRecognizedText()
        rebuild()
      }

      override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        isVisible = true
        loadRecognizedText()
        if needsRebuild {
          needsRebuild = false
          rebuild()
        } else {
          resumeThumbnailLoads()
        }
      }

      override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        isVisible = false
        cancelThumbnailLoads()
      }

      private func cancelThumbnailLoads() {
        for row in contentStack.arrangedSubviews {
          if let tile = row as? MediaTileButton { tile.cancelLoad() }
          for sub in row.subviews {
            (sub as? MediaTileButton)?.cancelLoad()
          }
        }
      }

      private func resumeThumbnailLoads() {
        for row in contentStack.arrangedSubviews {
          if let tile = row as? MediaTileButton { tile.resume() }
          for sub in row.subviews {
            (sub as? MediaTileButton)?.resume()
          }
        }
      }

      private func setupUI() {
        let header = UIStackView()
        header.axis = .vertical
        header.spacing = 8
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)

        pillsScroll.showsHorizontalScrollIndicator = false
        pillsScroll.translatesAutoresizingMaskIntoConstraints = false
        pillsScroll.heightAnchor.constraint(equalToConstant: 32).isActive = true
        pillsStack.axis = .horizontal
        pillsStack.spacing = 6
        pillsStack.translatesAutoresizingMaskIntoConstraints = false
        pillsScroll.addSubview(pillsStack)
        NSLayoutConstraint.activate([
          pillsStack.topAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.topAnchor),
          pillsStack.leadingAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.leadingAnchor),
          pillsStack.trailingAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.trailingAnchor),
          pillsStack.bottomAnchor.constraint(equalTo: pillsScroll.contentLayoutGuide.bottomAnchor),
          pillsStack.heightAnchor.constraint(equalTo: pillsScroll.frameLayoutGuide.heightAnchor),
        ])

        for filter in MediaTypeFilter.allCases {
          let btn = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in
            self?.typeFilter = filter
            self?.rebuild()
          })
          btn.accessibilityLabel = filter.rawValue
          pillButtons.append(btn)
          pillsStack.addArrangedSubview(btn)
        }
        header.addArrangedSubview(pillsScroll)

        let searchRow = UIStackView()
        searchRow.axis = .horizontal
        searchRow.spacing = 8
        searchField.placeholder = String(localized: "Search media…")
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
        filenamesButton.addTarget(self, action: #selector(toggleFilenames), for: .touchUpInside)
        filenamesButton.setContentHuggingPriority(.required, for: .horizontal)
        searchRow.addArrangedSubview(searchField)
        searchRow.addArrangedSubview(filenamesButton)
        header.addArrangedSubview(searchRow)

        let divider = UIView()
        divider.backgroundColor = HaruColors.divider
        divider.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(divider)

        contentScroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(contentScroll)
        contentStack.axis = .vertical
        contentStack.spacing = 16
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        contentScroll.addSubview(contentStack)

        emptyStack.axis = .vertical
        emptyStack.alignment = .center
        emptyStack.spacing = 8
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        let icon = UIImageView(image: UIImage(systemName: "photo.on.rectangle.angled"))
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 36, weight: .light)
        icon.tintColor = HaruColors.textTertiary
        emptyTitle.font = .preferredFont(forTextStyle: .headline)
        emptyTitle.textColor = HaruColors.textPrimary
        emptyBody.font = .preferredFont(forTextStyle: .subheadline)
        emptyBody.textColor = HaruColors.textSecondary
        emptyBody.textAlignment = .center
        emptyBody.numberOfLines = 0
        emptyStack.addArrangedSubview(icon)
        emptyStack.addArrangedSubview(emptyTitle)
        emptyStack.addArrangedSubview(emptyBody)
        view.addSubview(emptyStack)

        NSLayoutConstraint.activate([
          header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
          header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 14),
          header.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -14),

          divider.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 10),
          divider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          divider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          divider.heightAnchor.constraint(equalToConstant: 1),

          contentScroll.topAnchor.constraint(equalTo: divider.bottomAnchor),
          contentScroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
          contentScroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
          contentScroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

          contentStack.topAnchor.constraint(equalTo: contentScroll.contentLayoutGuide.topAnchor, constant: 16),
          contentStack.leadingAnchor.constraint(equalTo: contentScroll.frameLayoutGuide.leadingAnchor, constant: 14),
          contentStack.trailingAnchor.constraint(equalTo: contentScroll.frameLayoutGuide.trailingAnchor, constant: -14),
          contentStack.bottomAnchor.constraint(equalTo: contentScroll.contentLayoutGuide.bottomAnchor, constant: -24),

          emptyStack.centerYAnchor.constraint(equalTo: contentScroll.centerYAnchor),
          emptyStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
          emptyStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
        ])
      }

      @objc private func searchChanged() {
        query = searchField.text ?? ""
        rebuild()
      }

      @objc private func toggleFilenames() {
        showFilenames.toggle()
        rebuild()
      }

      func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
      }

      private var filteredItems: [JournalMediaItem] {
        let all = indexedJournalMedia(in: w)
        let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return all.filter { item in
          guard typeFilter.matches(item.kind) else { return false }
          guard searching else { return true }
          let ocr = recognized[item.key] ?? ""
          return Writing.occurrence(query, in: item.entry.name + "\n" + item.name + "\n" + ocr) != nil
        }
      }

      private func rebuild() {
        for (btn, filter) in zip(pillButtons, MediaTypeFilter.allCases) {
          let active = typeFilter == filter
          var cfg = UIButton.Configuration.filled()
          cfg.title = filter.rawValue
          cfg.cornerStyle = .capsule
          cfg.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12)
          cfg.baseBackgroundColor = active ? Kind.journal.stamp : HaruColors.primaryTone(opacity: 0.06)
          cfg.baseForegroundColor = active ? HaruColors.onPrimaryAction : HaruColors.textPrimary
          cfg.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming
            out.font = .preferredFont(forTextStyle: .caption1)
            return out
          }
          btn.configuration = cfg
        }

        var fnCfg = UIButton.Configuration.tinted()
        fnCfg.title = String(localized: "Filenames")
        fnCfg.buttonSize = .small
        fnCfg.baseBackgroundColor = showFilenames ? Kind.journal.tint.withAlphaComponent(0.2) : HaruColors.surfaceSecondary
        fnCfg.baseForegroundColor = showFilenames ? Kind.journal.tint : HaruColors.textPrimary
        filenamesButton.configuration = fnCfg

        let items = filteredItems
        let empty = items.isEmpty
        emptyStack.isHidden = !empty
        contentScroll.isHidden = empty
        if empty {
          emptyTitle.text = query.isEmpty ? String(localized: "No Media") : String(localized: "No Matching Media")
          emptyBody.text = query.isEmpty
            ? String(localized: "Photos, videos, recordings, and files from your entries appear here.")
            : String(localized: "Try a different search query or media filter.")
          return
        }

        cancelThumbnailLoads()
        contentStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let visualItems = items.filter { $0.kind == .image || $0.kind == .video }
        let otherItems = items.filter { $0.kind != .image && $0.kind != .video }

        if !visualItems.isEmpty {
          var idx = 0
          let cols = 2
          while idx < visualItems.count {
            let row = UIStackView()
            row.axis = .horizontal
            row.spacing = 12
            row.distribution = .fillEqually
            for c in 0..<cols {
              let pos = idx + c
              if pos < visualItems.count {
                row.addArrangedSubview(makeTile(visualItems[pos]))
              } else {
                row.addArrangedSubview(UIView())
              }
            }
            contentStack.addArrangedSubview(row)
            idx += cols
          }
        }

        if !otherItems.isEmpty {
          if !visualItems.isEmpty {
            let heading = UILabel()
            heading.text = String(localized: "Audio & Files")
            heading.font = .preferredFont(forTextStyle: .headline)
            heading.textColor = HaruColors.textSecondary
            contentStack.addArrangedSubview(heading)
          }
          for item in otherItems {
            contentStack.addArrangedSubview(makeFileRow(item))
          }
        }
      }

      private func makeTile(_ item: JournalMediaItem) -> UIView {
        let captionText = showFilenames ? item.name : item.entry.name
        let container = MediaTileButton(
          caption: captionText,
          onPreview: { [weak self] in self?.previewItem(item) },
          makeMenu: { [weak self] in self?.buildUIMenu(for: item, allowDelete: true) ?? UIMenu() }
        )
        container.translatesAutoresizingMaskIntoConstraints = false
        container.heightAnchor.constraint(equalTo: container.widthAnchor).isActive = true
        container.prepare(item: item, library: w, cache: thumbnails)
        return container
      }

      private func makeFileRow(_ item: JournalMediaItem) -> UIView {
        let card = MediaFileCard { [weak self] in
          self?.buildUIMenu(for: item, allowDelete: false) ?? UIMenu()
        }
        card.backgroundColor = HaruColors.surfaceSidebar
        card.layer.cornerRadius = 10
        card.layer.borderWidth = 1
        card.layer.borderColor = HaruColors.primaryTone(opacity: 0.07).cgColor

        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
          row.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
          row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 12),
          row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -12),
          row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -10),
        ])

        let icon = UIImageView(image: UIImage(systemName: mediaSymbol(for: item.kind)))
        icon.tintColor = item.kind == .sealed ? HaruColors.statusWaiting : Kind.journal.tint
        icon.setContentHuggingPriority(.required, for: .horizontal)

        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.spacing = 2
        let title = UILabel()
        title.text = showFilenames ? item.name : item.entry.name
        title.font = .preferredFont(forTextStyle: .subheadline)
        title.textColor = HaruColors.textPrimary
        let meta = UILabel()
        meta.text = [
          item.entry.date.formatted(date: .abbreviated, time: .shortened),
          AttachmentFactory.byteSubtitle(item.bytes),
        ].filter { !$0.isEmpty }.joined(separator: " · ")
        meta.font = .preferredFont(forTextStyle: .caption1)
        meta.textColor = HaruColors.textSecondary
        textStack.addArrangedSubview(title)
        textStack.addArrangedSubview(meta)

        let previewBtn = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in
          self?.previewItem(item)
        })
        previewBtn.setImage(UIImage(systemName: item.kind == .sealed ? "lock.open" : "eye"), for: .normal)
        previewBtn.tintColor = HaruColors.textSecondary
        previewBtn.accessibilityLabel = String(localized: "Quick Look")
        previewBtn.setContentHuggingPriority(.required, for: .horizontal)

        let openBtn = UIButton(type: .system, primaryAction: UIAction { [weak self] _ in
          self?.open(item.entry)
        })
        openBtn.setImage(UIImage(systemName: "arrow.up.right.square"), for: .normal)
        openBtn.tintColor = HaruColors.textSecondary
        openBtn.accessibilityLabel = String(localized: "Open Entry")
        openBtn.setContentHuggingPriority(.required, for: .horizontal)

        row.addArrangedSubview(icon)
        row.addArrangedSubview(textStack)
        row.addArrangedSubview(previewBtn)
        row.addArrangedSubview(openBtn)
        return card
      }

      private func buildUIMenu(for item: JournalMediaItem, allowDelete: Bool) -> UIMenu {
        var actions: [UIMenuElement] = [
          UIAction(
            title: String(localized: "Quick Look"),
            image: UIImage(systemName: "eye")
          ) { [weak self] _ in self?.previewItem(item) },
          UIAction(
            title: String(localized: "Open Entry"),
            image: UIImage(systemName: "arrow.up.right.square")
          ) { [weak self] _ in self?.open(item.entry) },
          UIAction(
            title: String(localized: "Save a Copy…"),
            image: UIImage(systemName: "square.and.arrow.down")
          ) { [weak self] _ in self?.saveCopy(item) },
        ]
        if allowDelete, let recordID = item.recordID {
          actions.append(
            UIAction(
              title: String(localized: "Delete Attachment"),
              image: UIImage(systemName: "trash"),
              attributes: .destructive
            ) { [weak self] _ in self?.w.deleteAttachment(recordID, from: item.entry.id) })
        }
        return UIMenu(children: actions)
      }

      private func previewItem(_ item: JournalMediaItem) {
        do {
          let data = try w.file(item.key, for: item.entry.id)
          if item.kind == .image, let window = view.window {
            let req = ImageViewerRequest(
              recordID: item.recordID,
              rowID: item.entry.id,
              key: item.key,
              name: item.name,
              data: data
            )
            let actions = ViewerActions(
              copy: { [weak self] in
                guard let self, let cg = ImageTransform.fullImage(data) else { return }
                UIPasteboard.general.image = UIImage(cgImage: cg)
                self.w.feedback.success("Image copied")
              },
              download: { [weak self] in self?.saveCopy(item) },
              close: { [weak self] in self?.viewer.close() }
            )
            viewer.show(req, actions: actions, in: window)
            return
          }
          if let dir = quickLookDir { try? FileManager.default.removeItem(at: dir) }
          let folder = try MediaStaging.make()
          quickLookDir = folder
          let safe = String(item.name.prefix(70))
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
          let url = folder.appendingPathComponent("Haru-" + safe)
          try data.write(to: url, options: .atomic)
          quickLookURL = url
          let ql = QLPreviewController()
          ql.dataSource = self
          present(ql, animated: true)
        } catch {
          w.error = error.localizedDescription
        }
      }

      private func saveCopy(_ item: JournalMediaItem) {
        do {
          let data = try w.file(item.key, for: item.entry.id)
          let folder = try MediaStaging.make()
          let safe = item.name.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
          let url = folder.appendingPathComponent(safe)
          try data.write(to: url, options: .atomic)
          let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
          present(share, animated: true)
        } catch {
          w.error = error.localizedDescription
        }
      }

      func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        quickLookURL == nil ? 0 : 1
      }

      func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
        (quickLookURL ?? URL(fileURLWithPath: "/")) as NSURL
      }

      private func loadRecognizedText() {
        for item in indexedJournalMedia(in: w) where recognized[item.key] == nil {
          if let req = try? Storage.Request(w.kind, .recognized(name: item.key)),
            let text = try? Storage.perform(req, as: String.self).name
          {
            recognized[item.key] = text
          }
        }
      }
    }
  #endif
#endif
