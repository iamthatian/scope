import Combine
import AVKit
import AVFoundation
import ImageIO
import PDFKit
import SwiftUI

#if HARU_BENCH
@MainActor enum MediaLoadProbe {
  static var prepared: ((String) -> Void)?
  static var event: ((String, String) -> Void)?
}
#endif

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  private final class HaruImagePointerView: NSView {
    var onSelect: (() -> Void)?
    var opensBoard = false
    var onPreview: (() -> Void)?
    var onMove: ((CGPoint, Bool) -> Void)?
    weak var mediaHost: NSView?

    private var downPointInWindow: NSPoint?
    private var dragging = false
    private var handledDoubleClick = false

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func hostPoint(for event: NSEvent) -> CGPoint {
      guard let host = mediaHost else {
        let local = convert(event.locationInWindow, from: nil)
        return CGPoint(x: local.x, y: isFlipped ? local.y : bounds.height - local.y)
      }
      let pt = host.convert(event.locationInWindow, from: nil)
      return CGPoint(x: pt.x, y: host.isFlipped ? pt.y : host.bounds.height - pt.y)
    }

    override func mouseDown(with event: NSEvent) {
      downPointInWindow = event.locationInWindow
      dragging = false
      handledDoubleClick = false
      // Immediate selection on mouse-down without waiting for mouse-up,
      // double-click timeout, or thumbnail decoding.
      onSelect?()
      if !opensBoard && event.clickCount >= 2 {
        handledDoubleClick = true
        onPreview?()
      }
    }

    override func mouseDragged(with event: NSEvent) {
      guard !handledDoubleClick, let start = downPointInWindow else { return }
      let current = event.locationInWindow
      if !dragging {
        let distance = hypot(current.x - start.x, current.y - start.y)
        guard distance >= 5 else { return }
        dragging = true
        onMove?(current, false)
      }
    }

    override func mouseUp(with event: NSEvent) {
      if dragging {
        onMove?(event.locationInWindow, true)
      } else if opensBoard && bounds.contains(convert(event.locationInWindow, from: nil)) { onPreview?() }
      downPointInWindow = nil
      dragging = false
      handledDoubleClick = false
    }

    override func rightMouseDown(with event: NSEvent) {
      onSelect?()
      super.rightMouseDown(with: event)
    }
  }

  private struct NativeImagePointerOverlay: NSViewRepresentable {
    let attachment: HaruEmbedAttachment
    let image: CGImage?
    let presentation: AttachmentPresentation

    func makeNSView(context: Context) -> HaruImagePointerView {
      let view = HaruImagePointerView()
      configure(view)
      return view
    }

    func updateNSView(_ nsView: HaruImagePointerView, context: Context) {
      configure(nsView)
    }

    private func configure(_ view: HaruImagePointerView) {
      // Animate from the attachment in full-window viewer coordinates.
      attachment.previewOrigin = { [weak view] in
        guard let view, let window = view.window else { return nil }
        let rect = view.convert(view.bounds, to: nil)
        guard let root = window.contentView else { return nil }
        let content = root.convert(root.bounds, to: nil)
        guard content.intersects(rect) else { return nil }
        return CGRect(x: rect.minX - content.minX, y: content.maxY - rect.maxY,
                      width: rect.width, height: rect.height)
      }
      view.mediaHost = attachment.mediaHost
      view.onSelect = {
        if presentation.editor != nil { presentation.select() }
        else { attachment.onSelect?() }
      }
      #if TASKS
      view.opensBoard = attachment.title.hasSuffix(".haru.png")
      #endif
      view.onPreview = { attachment.onPreview?() }
      view.onMove = { point, finished in
        if presentation.editable { attachment.onMove?(image, point, finished) }
      }
    }
  }

#endif

@MainActor
final class HaruAttachmentViewProvider: NativeAttachmentViewProvider {
  override func loadView() {
    HaruEditorTrace.count("attachment.loadView")
    guard let embed = textAttachment as? HaruEmbedAttachment else {
      super.loadView()
      return
    }
    let media = embed.kindRaw == "image" || embed.kindRaw == "video"
    #if os(macOS)
    let reusable = media || embed.kindRaw == "bookmark" || embed.kindRaw == "pdf"
    if reusable, let content = embed.attachmentContent, let binding = embed.attachmentPresentation,
      binding.editor === editor, let editor,
      binding.offset == occurrence || binding.offset >= (editor.textStorage?.length ?? 0)
        || editor.textStorage?.attribute(.attachment, at: max(0, binding.offset), effectiveRange: nil) as? HaruEmbedAttachment !== embed {
      binding.bind(to: editor.attachmentMembership, editor: editor, attachment: embed, offset: occurrence)
      mount(content)
      HaruEditorTrace.count("attachment.reused")
      return
    }
    #endif
    let container = media ? MediaPreviewContainer(frame: .zero) : nil
    container?.fraction = { [weak embed] in embed?.displayFraction ?? 1 }
    let binding = AttachmentPresentation()
    let content = InlineMediaView(attachment: embed, container: container, presentation: binding)
    #if os(macOS)
      if let editor {
        binding.bind(to: editor.attachmentMembership, editor: editor, attachment: embed, offset: occurrence)
      }
    #endif
    #if os(macOS)
    if reusable {
      container?.addSubview(content)
      let root = container ?? content
      embed.attachmentContent = root
      mount(root)
      return
    }
    #endif
    if let container {
      container.addSubview(content)
      view = container
    } else {
      #if os(macOS)
      content.autoresizingMask = [.width, .height]
      #else
      content.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      #endif
      view = content
    }
  }

}

#if os(macOS)
  typealias PlatformView = NSView
#else
  typealias PlatformView = UIView
#endif

@MainActor
private final class InlineAudioPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
  @Published var playing = false
  @Published var currentTime: TimeInterval = 0
  @Published var duration: TimeInterval = 0
  private var player: AVAudioPlayer?
  private var timer: Timer?

  func prepare(_ data: Data) -> Bool {
    pause()
    player = try? AVAudioPlayer(data: data)
    player?.delegate = self
    duration = player?.duration ?? 0
    currentTime = 0
    return player != nil
  }

  func seek(_ seconds: TimeInterval) {
    currentTime = min(duration, max(0, seconds))
    player?.currentTime = currentTime
  }

  func toggle(data: Data?) {
    if playing {
      pause()
      return
    }
    if player == nil, let data {
      player = try? AVAudioPlayer(data: data)
      player?.delegate = self
      player?.prepareToPlay()
      duration = player?.duration ?? 0
    }
    guard let player else { return }
    if player.play() {
      playing = true
      timer?.invalidate()
      timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self, let player = self.player else { return }
          self.currentTime = player.currentTime
          self.duration = player.duration
        }
      }
    }
  }

  func pause() {
    player?.pause()
    playing = false
    timer?.invalidate()
    timer = nil
  }

  nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor [weak self] in
      self?.playing = false
      self?.seek(0)
      self?.timer?.invalidate()
      self?.timer = nil
    }
  }

  deinit {
    timer?.invalidate()
    player?.stop()
  }
}

struct MediaCacheKey: Hashable, Sendable {
  let scope: String
  let assetKey: String
  let pixelSize: Int
}

/// Shared, memory-bounded media presentation cache decoupled from SwiftUI view lifetimes.
/// Decoded thumbnails and in-flight decode tasks survive TextKit attachment view recreation
/// so typing, scrolling, or resizing never reloads or flashes placeholders for unchanged media.
@MainActor
final class HaruMediaPresentationCache {
  static let shared = HaruMediaPresentationCache()

  private final class ImageBox {
    let image: CGImage
    let pages: Int?
    init(image: CGImage, pages: Int? = nil) {
      self.image = image
      self.pages = pages
    }
  }

  private let images = NSCache<NSString, ImageBox>()
  private var inFlightImages: [MediaCacheKey: Task<CGImage?, Never>] = [:]
  private var inFlightPDFs: [MediaCacheKey: Task<(CGImage?, Int?), Never>] = [:]

  private init() {
    images.totalCostLimit = 64 * 1024 * 1024
    images.countLimit = 128
  }

  private func cacheKeyString(_ key: MediaCacheKey) -> NSString {
    "\(key.scope)|\(key.assetKey)|\(key.pixelSize)" as NSString
  }

  func cachedImage(for key: MediaCacheKey) -> CGImage? {
    images.object(forKey: cacheKeyString(key))?.image
  }

  func cachedPDF(for key: MediaCacheKey) -> (CGImage, Int?)? {
    guard let box = images.object(forKey: cacheKeyString(key)) else { return nil }
    return (box.image, box.pages)
  }

  func loadImage(
    key: MediaCacheKey,
    fetchBytes: @escaping @MainActor () async -> Data?
  ) async -> CGImage? {
    if let hit = cachedImage(for: key) {
      return hit
    }
    if let existing = inFlightImages[key] {
      return await existing.value
    }
    let task = Task<CGImage?, Never> {
      HaruEditorTrace.count("media.fileReads")
      guard let bytes = await fetchBytes() else { return nil }
      HaruEditorTrace.count("media.imageDecodes")
      let decoded = await Task.detached(priority: .utility) {
        ImagePreview.thumbnail(bytes)
      }.value
      if let decoded {
        let cost = decoded.bytesPerRow * decoded.height
        self.images.setObject(ImageBox(image: decoded), forKey: self.cacheKeyString(key), cost: max(1, cost))
      }
      return decoded
    }
    inFlightImages[key] = task
    let result = await task.value
    inFlightImages.removeValue(forKey: key)
    return result
  }

  func loadPDF(
    key: MediaCacheKey,
    fetchBytes: @escaping @MainActor () async -> Data?
  ) async -> (CGImage?, Int?) {
    if let hit = cachedPDF(for: key) {
      return (hit.0, hit.1)
    }
    if let existing = inFlightPDFs[key] {
      return await existing.value
    }
    let task = Task<(CGImage?, Int?), Never> {
      HaruEditorTrace.count("media.fileReads")
      guard let bytes = await fetchBytes() else { return (nil, nil) }
      HaruEditorTrace.count("media.pdfDecodes")
      let result = await Task.detached(priority: .utility) { () -> (CGImage?, Int?) in
        guard let doc = PDFDocument(data: bytes) else { return (nil, nil) }
        let pages = doc.pageCount
        guard let page = doc.page(at: 0) else { return (nil, pages) }
        let thumb = page.thumbnail(of: CGSize(width: 120, height: 156), for: .cropBox)
        #if os(macOS)
          let cg = thumb.cgImage(forProposedRect: nil, context: nil, hints: nil)
        #else
          let cg = thumb.cgImage
        #endif
        return (cg, pages)
      }.value
      if let cg = result.0 {
        let cost = cg.bytesPerRow * cg.height
        self.images.setObject(
          ImageBox(image: cg, pages: result.1), forKey: self.cacheKeyString(key), cost: max(1, cost))
      }
      return result
    }
    inFlightPDFs[key] = task
    let result = await task.value
    inFlightPDFs.removeValue(forKey: key)
    return result
  }

  func removeAll() {
    images.removeAllObjects()
    for task in inFlightImages.values { task.cancel() }
    for task in inFlightPDFs.values { task.cancel() }
    inFlightImages.removeAll()
    inFlightPDFs.removeAll()
  }
}

extension HaruEmbedAttachment {
  func mediaWidth(_ available: CGFloat) -> CGFloat {
    MediaPreviewLayout.width(available: available, fraction: displayFraction)
  }

  var imageCacheKey: MediaCacheKey {
    MediaCacheKey(scope: cacheScope, assetKey: mediaKey, pixelSize: 960)
  }

  var pdfCacheKey: MediaCacheKey {
    MediaCacheKey(scope: cacheScope, assetKey: mediaKey, pixelSize: 156)
  }
}

#if os(macOS)
typealias MediaButtonBase = NSButton
private typealias MediaLabel = NSTextField
private typealias MediaSlider = NSSlider
#else
typealias MediaButtonBase = UIButton
private typealias MediaLabel = UILabel
private typealias MediaSlider = UISlider
#endif

final class MediaButton: MediaButtonBase {
  var performAction: (() -> Void)?
  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      isBordered = false
      target = self
      action = #selector(invoke)
      imagePosition = .imageOnly
    #else
      addTarget(self, action: #selector(invoke), for: .touchUpInside)
    #endif
  }
  required init?(coder: NSCoder) { nil }
  @objc private func invoke() { performAction?() }
  func show(_ text: String, symbol: String? = nil) {
    #if os(macOS)
      image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: text) }
      imagePosition = symbol == nil ? .noImage : .imageOnly
      title = symbol == nil ? text : ""
      toolTip = text
      setAccessibilityLabel(text)
      #if HARU_BENCH
        identifier = NSUserInterfaceItemIdentifier("EmbedTest." + text)
      #endif
    #else
      setImage(symbol.flatMap { UIImage(systemName: $0) }, for: .normal)
      setTitle(symbol == nil ? text : nil, for: .normal)
      setTitleColor(tintColor, for: .normal)
      titleLabel?.font = .preferredFont(forTextStyle: .subheadline)
      accessibilityLabel = text
    #endif
  }
}

private final class AttachmentCaption: MediaLabel {
  override init(frame: CGRect) {
    super.init(frame: frame)
    #if os(macOS)
      isEditable = false
      isBordered = false
      drawsBackground = false
      lineBreakMode = .byTruncatingTail
    #else
      isUserInteractionEnabled = false
    #endif
  }
  required init?(coder: NSCoder) { nil }
  #if os(macOS)
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  #endif
  func display(_ text: String, strike: Bool = false) {
    let value = NSAttributedString(string: text, attributes: strike ? [.strikethroughStyle: 1] : [:])
    #if os(macOS)
      attributedStringValue = value
    #else
      attributedText = value
    #endif
  }
}

final class InlineMediaView: PlatformView {
  let attachment: HaruEmbedAttachment
  private let presentation: AttachmentPresentation
  private weak var container: MediaPreviewContainer?
  private let title = AttachmentCaption(), detail = AttachmentCaption(), transcript = AttachmentCaption()
  private let main = MediaButton(), expand = MediaButton(), fetch = MediaButton()
  private let slider = MediaSlider()
  private let bitmap = MediaPreviewImage.Canvas(frame: .zero)
  private var buttons = [MediaButton]()
  private var handles = [PlatformView]()
  private var image: CGImage?
  private var pdfThumb: CGImage?
  private var pdfPages: Int?
  private var unavailable = false
  private var loadedBytes: Data?
  private let audio = InlineAudioPlayer()
  private var observers = Set<AnyCancellable>()
  private var loading: Task<Void, Never>?
  private var video: InlineVideoSession?
  private let hostID = UUID()
  private var originalFraction: CGFloat?
  private var resizeWidth: CGFloat = 0
  private var fetchFailed = false
  private var reader: PlatformView?
  private var hovering = false
  #if os(macOS)
    private var tracking: NSTrackingArea?
    private let pointer = HaruImagePointerView()
    private lazy var playerView = AVPlayerView()
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var backing: CALayer { layer! }
  #else
    private lazy var playerController = AVPlayerViewController()
    private var playerView: UIView { playerController.view }
    private var backing: CALayer { layer }
  #endif

  init(attachment: HaruEmbedAttachment, container: MediaPreviewContainer? = nil,
       presentation: AttachmentPresentation) {
    self.attachment = attachment
    self.presentation = presentation
    self.container = container
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      identifier = NSUserInterfaceItemIdentifier("HaruAttachmentHost")
      attachment.mediaHost = self
      attachment.attachmentPresentation = presentation
      presentation.host = self
      slider.target = self
      slider.action = #selector(seek)
      slider.controlSize = .small
      detail.textColor = .secondaryLabelColor
      transcript.textColor = .secondaryLabelColor
      transcript.maximumNumberOfLines = 2
      NotificationCenter.default.publisher(for: InteractionContext.interrupted).sink { [weak self] note in
        guard let self, note.object as? NSWindow === self.window else { return }
        self.hovering = false
        self.finishResize(cancel: true)
        self.refresh()
      }.store(in: &observers)
    #else
      slider.addTarget(self, action: #selector(seek), for: .valueChanged)
      slider.accessibilityLabel = String(localized: "Playback position")
      detail.textColor = .secondaryLabel
      transcript.textColor = .secondaryLabel
      transcript.numberOfLines = 2
      addInteraction(UIContextMenuInteraction(delegate: self))
      let tap = UITapGestureRecognizer(target: self, action: #selector(activate))
      tap.delegate = self
      addGestureRecognizer(tap)
      if attachment.kindRaw == "image" {
        let double = UITapGestureRecognizer(target: self, action: #selector(preview))
        double.numberOfTapsRequired = 2
        double.delegate = self
        tap.require(toFail: double)
        addGestureRecognizer(double)
      }
    #endif
    title.font = .systemFont(ofSize: 14, weight: .medium)
    detail.font = .systemFont(ofSize: 12)
    transcript.font = .systemFont(ofSize: 12)
    bitmap.install()
    for control in [bitmap, title, detail, transcript, main, slider, fetch, expand] as [PlatformView] {
      addSubview(control)
    }
    main.performAction = { [weak self] in self?.mainAction() }
    expand.performAction = { [weak self] in self?.expandAction() }
    fetch.performAction = { [weak self] in self?.fetchPreview() }
    unavailable = attachment.isUnavailable
    if attachment.kindRaw == "image" {
      image = HaruMediaPresentationCache.shared.cachedImage(for: attachment.imageCacheKey)
      if image == nil { HaruEditorTrace.count("media.placeholderShown") }
      installImage()
    } else if attachment.kindRaw == "pdf" {
      if let cached = HaruMediaPresentationCache.shared.cachedPDF(for: attachment.pdfCacheKey) {
        pdfThumb = cached.0
        pdfPages = cached.1
      }
    } else if attachment.kindRaw == "video" {
      let key = MediaCacheKey(scope: attachment.cacheScope, assetKey: attachment.mediaKey, pixelSize: 0)
      if attachment.videoSession?.key != key { attachment.videoSession = InlineVideoSession(key: key) }
      video = attachment.videoSession
      #if os(macOS)
        playerView.controlsStyle = .inline
      #endif
      addSubview(playerView)
      expand.removeFromSuperview()
      addSubview(expand)
      video?.$player.sink { [weak self] player in
        #if os(macOS)
          self?.playerView.player = player
        #else
          self?.playerController.player = player
        #endif
        self?.playerView.isHidden = player == nil
      }.store(in: &observers)
      video?.$unavailable.sink { [weak self] failed in
        self?.unavailable = failed
        self?.refresh()
      }.store(in: &observers)
    } else if attachment.kindRaw == "audio" {
      audio.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
        self?.refreshAudio()
      }.store(in: &observers)
    } else if attachment.kindRaw == "entity" {
      EntityEmbedStore.shared.$revision.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.refresh()
      }.store(in: &observers)
    }
    if container != nil {
      for side: CGFloat in [-1, 1] {
        let handle = ResizeGrip(frame: .zero)
        handle.card = self
        handle.side = side
        addSubview(handle)
        handles.append(handle)
      }
    }
    presentation.$selected.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.refresh()
    }.store(in: &observers)
    refresh()
  }
  required init?(coder: NSCoder) { nil }

  private func installImage() {
    #if os(macOS)
      pointer.mediaHost = self
      pointer.onSelect = { [weak self] in self?.selectAttachment() }
      pointer.onPreview = { [weak self] in self?.preview() }
      pointer.opensBoard = isBoard
      pointer.onMove = { [weak self] point, finished in
        guard let self, self.presentation.editable else { return }
        self.attachment.onMove?(self.image, point, finished)
      }
      addSubview(pointer)
    #endif
    attachment.previewOrigin = { [weak self] in
      guard let self, let window = self.window else { return nil }
      let rect = self.bitmap.convert(self.bitmap.bounds, to: nil)
      #if os(macOS)
        guard let root = window.contentView else { return nil }
        let content = root.convert(root.bounds, to: nil)
        guard content.intersects(rect) else { return nil }
        return CGRect(x: rect.minX - content.minX, y: content.maxY - rect.maxY, width: rect.width, height: rect.height)
      #else
        return window.bounds.intersects(rect) ? rect : nil
      #endif
    }
    func add(_ symbol: String, _ label: String, _ action: @escaping () -> Void) {
      let button = MediaButton()
      button.show(label, symbol: symbol)
      button.performAction = action
      #if os(macOS)
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        button.contentTintColor = .white
      #else
        button.backgroundColor = UIColor.black.withAlphaComponent(0.72)
        button.tintColor = .white
      #endif
      buttons.append(button)
      addSubview(button)
    }
    if !isBoard {
      add("doc.on.doc", "Copy image") { [weak self] in self?.attachment.onCopy?() }
      if attachment.onCrop != nil {
        add("crop", "Crop image") { [weak self] in self?.attachment.onCrop?() }
      }
      add("arrow.up.left.and.arrow.down.right", "Fullscreen") { [weak self] in self?.preview() }
      add("arrow.down.circle", "Download") { [weak self] in self?.attachment.onSaveCopy?() }
    }
  }

  private func mounted(_ visible: Bool) {
    if !visible {
      loading?.cancel()
      loading = nil
      audio.pause()
      video?.detach(hostID)
      finishResize(cancel: true)
      #if os(macOS)
        presentation.capture?.releasePress(self)
        presentation.owner?.unbind(presentation)
        if let web = reader as? WKWebView { web.pauseAllMediaPlayback() }
      #else
        if video != nil { playerController.willMove(toParent: nil); playerController.removeFromParent() }
      #endif
      #if HARU_BENCH
        MediaLoadProbe.event?(attachment.title, "card.disappear")
      #endif
      return
    }
    #if HARU_BENCH
      MediaLoadProbe.event?(attachment.title, "card.appear")
    #endif
    #if os(macOS)
      presentation.owner?.bind(presentation)
    #else
      if video != nil, playerController.parent == nil {
        var ancestor: UIResponder? = self
        while let current = ancestor, !(current is UIViewController) { ancestor = current.next }
        if let parent = ancestor as? UIViewController {
          parent.addChild(playerController)
          playerController.didMove(toParent: parent)
        }
      }
    #endif
    video?.attach(hostID, to: attachment)
    loading = Task { [weak self] in
      guard let self else { return }
      if self.attachment.kindRaw == "bookmark", self.attachment.bookmark == nil {
        if let data = await self.fetchBytes(), !Task.isCancelled { self.attachment.bookmark = WebBookmark.read(data) }
      } else { await self.loadMedia() }
      guard !Task.isCancelled else { return }
      self.unavailable = self.unavailable || self.attachment.isUnavailable
      self.refresh()
      self.updateReader()
    }
  }

  #if os(macOS)
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); mounted(window != nil) }
    override func layout() { super.layout(); arrange() }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
        owner: self, userInfo: nil)
      tracking = area
      addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) { hovering = presentation.permitsHover; refresh() }
    override func mouseExited(with event: NSEvent) { hovering = false; refresh() }
    override func mouseDown(with event: NSEvent) { activate() }
    override func scrollWheel(with event: NSEvent) {
      let owner = HaruDocumentScrollCoordinator.shared
      if owner.shouldEmbeddedViewConsume(event, view: self, policy: .image, canScrollHorizontally: false) {
        super.scrollWheel(with: event)
      } else { owner.forwardToDocument(event, from: self) }
    }
  #else
    override func didMoveToWindow() { super.didMoveToWindow(); mounted(window != nil) }
    override func layoutSubviews() { super.layoutSubviews(); arrange() }
  #endif

  private var entity: EntityRef? {
    attachment.kindRaw == "entity" ? EntityRef.fromEmbedID(attachment.embedID) : nil
  }
  private var isBoard: Bool {
    #if TASKS && os(macOS)
      attachment.title.hasSuffix(".haru.png")
    #else
      false
    #endif
  }
  private func refresh() {
    let kind = attachment.kindRaw
    let media = kind == "image" || kind == "video"
    let selected = presentation.selected || originalFraction != nil
    let accent = PlatformColor.systemBlue
    backing.cornerRadius = entity == nil ? 10 : 4
    backing.borderColor = selected ? accent.cgColor : PlatformColor.gray.withAlphaComponent(0.25).cgColor
    backing.borderWidth = selected ? 2 : (media && !isBoard ? 0 : 0.5)
    backing.backgroundColor = media ? nil : PlatformColor.gray.withAlphaComponent(0.08).cgColor
    title.isHidden = media && !unavailable
    detail.isHidden = title.isHidden || entity != nil
    title.display(attachment.title)
    detail.display(attachment.subtitle.isEmpty ? "File" : attachment.subtitle)
    transcript.isHidden = true
    slider.isHidden = true
    fetch.isHidden = true
    main.isHidden = kind == "image"
    main.isEnabled = true
    main.show("Preview attachment", symbol: kind == "video" ? "arrow.up.left.and.arrow.down.right" : "eye")
    expand.isHidden = true
    bitmap.isHidden = true
    #if os(macOS)
      pointer.isHidden = unavailable
      let reveal = hovering
    #else
      let reveal = hovering || selected
    #endif
    for handle in handles {
      handle.isHidden = !presentation.editable || attachment.onResize == nil || !(reveal || originalFraction != nil)
    }
    for button in buttons {
      button.isHidden = !reveal || originalFraction != nil || unavailable
        || (!presentation.editable && buttons.count == 4 && button === buttons[1])
    }
    if unavailable {
      detail.display("Attachment unavailable · waiting for sync")
      main.isHidden = false
      main.show("Preview attachment", symbol: "icloud.and.arrow.down")
    } else if let ref = entity {
      let snap = EntityEmbedStore.shared.snapshot(for: ref)
      title.font = .systemFont(ofSize: attachment.fontSize)
      title.display(snap.title, strike: snap.completed && !snap.locked)
      let tint: PlatformColor = ref.domain == .tasks ? .systemBlue : ref.domain == .notes ? .systemOrange : .systemPurple
      title.textColor = snap.trashed || snap.unavailable ? .gray : tint
      backing.backgroundColor = tint.withAlphaComponent(selected ? 0.18 : 0.08).cgColor
      var icon = ref.domain.symbol
      var label = snap.title
      if snap.locked { icon = "lock.fill" }
      else if snap.trashed { icon = "trash" }
      else if snap.unavailable { icon = "exclamationmark.triangle" }
      else if ref.domain == .tasks {
        icon = snap.canceled ? "xmark.circle" : snap.completed ? "checkmark.circle.fill" : "circle"
        label = (snap.completed ? "Reopen " : "Complete ") + snap.title
        main.isEnabled = !snap.canceled
      }
      main.show(label, symbol: icon)
    } else if kind == "video" {
      main.isHidden = true
      expand.show("Expand video", symbol: "arrow.up.left.and.arrow.down.right")
      expand.isHidden = false
    } else if kind == "audio" {
      refreshAudio()
      if let text = attachment.transcript, !text.isEmpty {
        transcript.display(text)
        transcript.isHidden = false
      }
      expand.show("Preview attachment", symbol: "eye")
      expand.isHidden = false
    } else if kind == "sealed" {
      detail.display("Encrypted private text")
      main.show("Unlock private text…", symbol: "lock.open")
    } else if kind == "bookmark" || kind == "pdf" {
      if let bookmark = attachment.bookmark {
        title.display(bookmark.metadata?.title ?? bookmark.title)
        detail.display(bookmark.detail ?? bookmark.url.host ?? "")
        fetch.isHidden = bookmark.metadata != nil
        fetch.show(fetchFailed ? "Retry preview" : "Load preview")
      } else if kind == "pdf" {
        detail.display(["PDF", pdfPages.map { $0 == 1 ? "1 page" : "\($0) pages" },
          attachment.subtitle.isEmpty ? nil : attachment.subtitle].compactMap { $0 }.joined(separator: " · "))
      }
      #if os(macOS)
        expand.isHidden = attachment.onReflow == nil
        expand.show(attachment.expanded ? "Close" : (kind == "pdf" ? "Read" : "Embed"))
      #endif
    }
    if !unavailable, let preview = image ?? pdfThumb ?? (attachment.expanded ? nil : attachment.bookmark?.thumbnail) {
      bitmap.display(MediaPreviewImage(image: preview, fill: kind != "image"))
      bitmap.isHidden = false
    }
    #if os(macOS)
      needsLayout = true
    #else
      setNeedsLayout()
    #endif
  }

  private func arrange() {
    let width = bounds.width, height = bounds.height
    if !unavailable && (attachment.kindRaw == "image" || attachment.kindRaw == "video") {
      let rect = bounds.insetBy(dx: 6, dy: 6)
      bitmap.frame = rect
      if video != nil {
        playerView.frame = rect
        expand.frame = CGRect(x: width - 44, y: 12, width: 32, height: 32)
      }
      #if os(macOS)
        pointer.frame = rect
      #endif
      for (index, button) in buttons.enumerated() {
        button.frame = CGRect(x: width - 12 - CGFloat(buttons.count - index) * 28, y: 12, width: 28, height: 28)
      }
      for (index, handle) in handles.enumerated() {
        handle.frame = CGRect(x: index == 0 ? 0 : width - 14, y: height / 2 - 25, width: 14, height: 50)
      }
      return
    }
    if entity != nil {
      let side = min(height, ceil(attachment.fontSize * 1.35))
      main.frame = CGRect(x: 2, y: (height - side) / 2, width: side, height: side)
      title.frame = CGRect(x: side + 6, y: 0, width: max(0, width - side - 10), height: height)
      return
    }
    let audio = attachment.kindRaw == "audio"
    let y: CGFloat = audio ? 26 : min(42, height / 2)
    var left: CGFloat = 10
    var right = width - 8
    if !bitmap.isHidden {
      let w: CGFloat = attachment.kindRaw == "pdf" ? 44 : 72
      bitmap.frame = CGRect(x: left, y: y - 28, width: w, height: 56)
      left += w + 10
    }
    if !expand.isHidden {
      let size: CGFloat = audio ? 28 : 58
      right -= size
      expand.frame = CGRect(x: right, y: y - 16, width: size, height: 32)
    }
    if !fetch.isHidden {
      right -= 100
      fetch.frame = CGRect(x: right, y: y - 16, width: 100, height: 32)
    }
    if audio {
      main.frame = CGRect(x: left, y: y - 16, width: 32, height: 32)
      left += 38
    } else {
      right -= 28
      main.frame = CGRect(x: right, y: y - 16, width: 28, height: 32)
    }
    title.frame = CGRect(x: left, y: y - 20, width: max(0, right - left), height: 20)
    detail.frame = CGRect(x: left, y: y + 2, width: max(0, right - left), height: 17)
    slider.frame = CGRect(x: 12, y: 49, width: max(0, width - 24), height: 24)
    transcript.frame = CGRect(x: 12, y: 76, width: max(0, width - 24), height: 32)
    reader?.frame = CGRect(x: 8, y: 90, width: max(0, width - 16), height: max(0, height - 98))
  }

  private func selectAttachment() {
    #if os(macOS)
      if presentation.editor != nil { presentation.select(); return }
    #endif
    attachment.onSelect?()
  }
  @objc private func activate() {
    if let ref = entity {
      let snap = EntityEmbedStore.shared.snapshot(for: ref)
      if snap.locked { Task { await EntityEmbedStore.shared.unlockJournal() }; return }
      if snap.unavailable { selectAttachment(); return }
    }
    if unavailable || attachment.kindRaw == "image" {
      selectAttachment()
      #if os(iOS)
        hovering.toggle()
        refresh()
      #endif
      return
    }
    preview()
  }
  @objc private func preview() {
    if let url = attachment.bookmark?.url {
      #if os(macOS)
        NSWorkspace.shared.open(url)
      #else
        UIApplication.shared.open(url)
      #endif
    } else { video?.player?.pause(); attachment.onPreview?() }
  }
  private func mainAction() {
    if let ref = entity {
      let snap = EntityEmbedStore.shared.snapshot(for: ref)
      if ref.domain == .tasks, !snap.trashed, !snap.unavailable, !snap.locked {
        EntityEmbedStore.shared.toggleTask(ref.id)
      } else { activate() }
    } else if attachment.kindRaw == "audio" && !unavailable {
      audio.toggle(data: loadedBytes)
    } else { preview() }
  }
  private func refreshAudio() {
    main.show(audio.playing ? "Pause audio" : "Play audio", symbol: audio.playing ? "pause.circle.fill" : "play.circle.fill")
    slider.isHidden = audio.duration <= 0
    guard audio.duration > 0 else { return }
    detail.display(formatTime(audio.currentTime) + " / " + formatTime(audio.duration))
    #if os(macOS)
      slider.maxValue = audio.duration
      slider.doubleValue = audio.currentTime
    #else
      slider.maximumValue = Float(audio.duration)
      if !slider.isTracking { slider.value = Float(audio.currentTime) }
    #endif
  }
  @objc private func seek() {
    #if os(macOS)
      audio.seek(slider.doubleValue)
    #else
      audio.seek(Double(slider.value))
    #endif
  }
  private func fetchPreview() {
    guard var bookmark = attachment.bookmark else { return }
    fetch.isEnabled = false
    Task { [weak self] in
      do { try await bookmark.loadPreview(); self?.attachment.bookmark = bookmark }
      catch { self?.fetchFailed = true }
      self?.fetch.isEnabled = true
      self?.refresh()
    }
  }
  private func expandAction() {
    guard attachment.kindRaw == "pdf" || attachment.kindRaw == "bookmark" else { preview(); return }
    attachment.expanded.toggle()
    attachment.onReflow?()
    refresh()
    updateReader()
  }
  private func updateReader() {
    #if os(macOS)
      guard attachment.expanded else {
        if let web = reader as? WKWebView { web.stopLoading(); web.pauseAllMediaPlayback() }
        reader?.removeFromSuperview()
        reader = nil
        return
      }
      guard reader == nil else { return }
      if let url = attachment.bookmark?.readerURL {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let web = WKWebView(frame: .zero, configuration: config)
        var request = URLRequest(url: url)
        if url.host == "www.youtube-nocookie.com", let id = Bundle.main.bundleIdentifier {
          request.setValue("https://\(id.lowercased())/", forHTTPHeaderField: "Referer")
        }
        web.load(request)
        reader = web
        addSubview(web)
      } else if attachment.kindRaw == "pdf" {
        let pdf = PDFView()
        reader = pdf
        addSubview(pdf)
        Task { [weak self, weak pdf] in
          guard let data = await self?.fetchBytes(), let pdf, self?.reader === pdf else { return }
          pdf.displayMode = .singlePageContinuous
          pdf.document = PDFDocument(data: data)
          pdf.autoScales = true
        }
      }
      needsLayout = true
    #endif
  }

  fileprivate func resize(_ side: CGFloat, translation: CGFloat) {
    guard presentation.editable, let container else { finishResize(cancel: true); return }
    if originalFraction == nil {
      #if os(macOS)
        guard let window, window.interaction.permits(.beginDrag, self) else { return }
        presentation.capture = window.interaction
        window.interaction.capture(self) { [weak self] in self?.finishResize(cancel: true) }
      #endif
      originalFraction = attachment.displayFraction
      resizeWidth = container.metrics.width
      attachment.resizing = true
      attachment.onResizeBegin?()
      selectAttachment()
      refresh()
    }
    let available = container.metrics.available
    let width = min(available, max(136, resizeWidth + side * 2 * translation))
    guard width != container.metrics.width else { return }
    attachment.displayFraction = width / available
    container.placeCard()
    attachment.onReflow?()
  }
  fileprivate func finishResize(cancel: Bool) {
    guard let initial = originalFraction else { return }
    originalFraction = nil
    attachment.resizing = false
    #if os(macOS)
      presentation.capture?.releasePress(self)
    #endif
    if cancel || !presentation.editable {
      attachment.displayFraction = initial
      container?.placeCard()
      attachment.onReflow?()
    } else if attachment.displayFraction != initial { attachment.onResize?(attachment.displayFraction) }
    refresh()
  }
  fileprivate func adjust(_ delta: CGFloat) {
    guard presentation.editable else { return }
    attachment.onResizeBegin?()
    attachment.displayFraction = min(1, max(0.1, attachment.displayFraction + delta))
    container?.placeCard()
    attachment.onResize?(attachment.displayFraction)
    attachment.onReflow?()
  }

  private var actions: [(String, () -> Void)] {
    let file = attachment
    var items = [(String, () -> Void)]()
    if let ref = entity {
      let snap = EntityEmbedStore.shared.snapshot(for: ref)
      if snap.locked || !snap.unavailable {
        items.append((snap.locked ? "Unlock Journal" : "Open in Haru " + ref.domain.rawValue, { [weak self] in self?.activate() }))
      }
      items.append(("Remove", { file.onRemoveEmbed?() }))
      return items
    }
    if file.kindRaw == "image" {
      items.append(("Copy image", { file.onCopy?() }))
      if presentation.editable, let crop = file.onCrop { items.append(("Crop image…", crop)) }
    }
    if let link = file.bookmark, let restore = file.restoreLink {
      items.append(("Show as link", { restore(link.url, link.title) }))
      items.append(("Show full URL", { restore(link.url, link.url.absoluteString) }))
      if let title = link.metadata?.title, !title.isEmpty {
        items.append(("Use page title", { restore(link.url, title) }))
      }
    }
    items.append((file.kindRaw == "sealed" ? "Unlock private text…" : "Preview", { file.onPreview?() }))
    items.append(("Save a copy…", { file.onSaveCopy?() }))
    if presentation.editable { items.append(("Delete", { [weak self] in
      if self?.presentation.editable == true { file.onDeleteAttachment?() }
    })) }
    return items
  }
  #if os(macOS)
    override func menu(for event: NSEvent) -> NSMenu? {
      let menu = NSMenu()
      for (name, action) in actions {
        let item = NSMenuItem(title: name, action: #selector(invoke(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = action
        menu.addItem(item)
      }
      return menu
    }
    @objc private func invoke(_ item: NSMenuItem) { (item.representedObject as? () -> Void)?() }
  #endif
  private func fetchBytes() async -> Data? {
    if let asyncLoader = attachment.loadDataAsync {
      return await asyncLoader()
    }
    return attachment.loadData?()
  }

  private func loadMedia() async {
    unavailable = false
    #if HARU_BENCH
    MediaLoadProbe.event?(attachment.title, "loadMedia.\(attachment.kindRaw)")
    #endif
    switch attachment.kindRaw {
    case "image":
      if image != nil { return }
      if let hit = HaruMediaPresentationCache.shared.cachedImage(for: attachment.imageCacheKey) {
        image = hit
        #if HARU_BENCH
        MediaLoadProbe.prepared?(attachment.title)
        #endif
        return
      }
      let thumb = await HaruMediaPresentationCache.shared.loadImage(key: attachment.imageCacheKey) {
        await self.fetchBytes()
      }
      if !Task.isCancelled {
        image = thumb
        #if HARU_BENCH
        if thumb != nil { MediaLoadProbe.prepared?(attachment.title) }
        #endif
        if thumb == nil { unavailable = true }
      }
    case "pdf":
      if pdfThumb != nil { return }
      if let hit = HaruMediaPresentationCache.shared.cachedPDF(for: attachment.pdfCacheKey) {
        pdfThumb = hit.0
        pdfPages = hit.1
        return
      }
      let result = await HaruMediaPresentationCache.shared.loadPDF(key: attachment.pdfCacheKey) {
        await self.fetchBytes()
      }
      if !Task.isCancelled {
        pdfThumb = result.0
        pdfPages = result.1
        if result.0 == nil && result.1 == nil { unavailable = true }
      }
    case "audio":
      guard loadedBytes == nil else { return }
      guard let bytes = await fetchBytes() else {
        unavailable = true
        #if HARU_BENCH
        MediaLoadProbe.event?(attachment.title, "audio.noBytes")
        #endif
        return
      }
      #if HARU_BENCH
      MediaLoadProbe.event?(attachment.title, "audio.bytes.\(bytes.count)")
      #endif
      loadedBytes = bytes
      unavailable = !audio.prepare(bytes)
      #if HARU_BENCH
      MediaLoadProbe.event?(attachment.title, unavailable ? "audio.decodeFailed" : "audio.prepared")
      if !unavailable { MediaLoadProbe.prepared?(attachment.title) }
      #endif
    default:
      break
    }
  }

  private func formatTime(_ t: TimeInterval) -> String {
    let total = max(0, Int(t.rounded()))
    return String(format: "%d:%02d", total / 60, total % 60)
  }
}

#if os(iOS)
extension InlineMediaView: UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate {
  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    touch.view === self
  }
  func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
    UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      UIMenu(children: (self?.actions ?? []).map { name, action in
        UIAction(title: name, attributes: ["Delete", "Remove"].contains(name) ? .destructive : []) { _ in action() }
      })
    }
  }
}
#endif

private final class ResizeGrip: PlatformView {
  weak var card: InlineMediaView?
  var side: CGFloat = 1
  private let bar = CALayer()
  override init(frame: CGRect) {
    super.init(frame: frame)
    bar.backgroundColor = PlatformColor.systemBlue.cgColor
    bar.cornerRadius = 3.5
    bar.frame = CGRect(x: 3.5, y: 6, width: 7, height: 38)
    #if os(macOS)
      wantsLayer = true
      layer?.addSublayer(bar)
      setAccessibilityElement(true)
      setAccessibilityRole(.slider)
      setAccessibilityLabel("Resize media")
    #else
      layer.addSublayer(bar)
      addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(pan(_:))))
      isAccessibilityElement = true
      accessibilityTraits = .adjustable
      accessibilityLabel = "Resize media"
    #endif
  }
  required init?(coder: NSCoder) { nil }
  #if os(macOS)
    private var start: CGFloat?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func mouseDown(with event: NSEvent) { start = event.locationInWindow.x }
    override func mouseDragged(with event: NSEvent) {
      if let start { card?.resize(side, translation: event.locationInWindow.x - start) }
    }
    override func mouseUp(with event: NSEvent) { start = nil; card?.finishResize(cancel: false) }
    override func accessibilityPerformIncrement() -> Bool { card?.adjust(0.1); return true }
    override func accessibilityPerformDecrement() -> Bool { card?.adjust(-0.1); return true }
  #else
    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
      switch gesture.state {
      case .changed: card?.resize(side, translation: gesture.translation(in: window).x)
      case .ended: card?.finishResize(cancel: false)
      case .failed, .cancelled: card?.finishResize(cancel: true)
      default: break
      }
    }
    override func accessibilityIncrement() { card?.adjust(0.1) }
    override func accessibilityDecrement() { card?.adjust(-0.1) }
  #endif
}

struct InlineAttachmentCard: View {
  let attachment: HaruEmbedAttachment
  @State private var resizeStart: CGFloat?
  // The provider owns the container, which in turn retains this hosted card.
  private let container: @MainActor () -> MediaPreviewContainer?
  @State private var image: CGImage?
  @State private var readingPDF: Bool
  @State private var pdfThumb: CGImage?
  @State private var pdfPages: Int?
  @State private var unavailable = false
  @State private var loadedBytes: Data?
  @ObservedObject private var presentation: AttachmentPresentation
  private var selected: Bool { presentation.selected }
  @State private var originalFraction: Double?
  @State private var hovering = false
  @StateObject private var audio = InlineAudioPlayer()

  init(attachment: HaruEmbedAttachment, container: MediaPreviewContainer? = nil,
    presentation: AttachmentPresentation? = nil) {
    self.presentation = presentation ?? AttachmentPresentation()
    _readingPDF = State(initialValue: attachment.expanded)
    self.container = { [weak container] in container }
    self.attachment = attachment
    if attachment.kindRaw == "image" {
      _image = State(initialValue: HaruMediaPresentationCache.shared.cachedImage(for: attachment.imageCacheKey))
    } else if attachment.kindRaw == "pdf",
      let cached = HaruMediaPresentationCache.shared.cachedPDF(for: attachment.pdfCacheKey)
    {
      _pdfThumb = State(initialValue: cached.0)
      _pdfPages = State(initialValue: cached.1)
    }
  }

  var body: some View {
    if attachment.kindRaw == "entity", let ref = EntityRef.fromEmbedID(attachment.embedID) {
      EntityEmbedCard(attachment: attachment, ref: ref, selected: selected)
    } else {
      Group {
        if unavailable {
          missingCard
        } else {
          switch attachment.kindRaw {
          case "image":
            scalableMedia { imageCard }
          case "bookmark":
            BookmarkCard(attachment: attachment)
          case "pdf":
            #if os(macOS)
            VStack(spacing: 4) {
              HStack {
                pdfCard
                if attachment.onReflow != nil {
                  Button(readingPDF ? "Close" : "Read") {
                    readingPDF.toggle()
                    attachment.expanded = readingPDF
                    attachment.onReflow?()
                  }
                  #if HARU_BENCH
                  .background(EmbedButtonMarker(name: readingPDF ? "Close" : "Read"))
                  #endif
                }
              }
              if readingPDF {
                if let loadedBytes { InlinePDFReader(data: loadedBytes) }
                else { ProgressView().frame(maxHeight: .infinity) }
              }
            }.task(id: readingPDF) {
              guard readingPDF else { loadedBytes = nil; return }
              let data = await fetchBytes()
              if !Task.isCancelled { loadedBytes = data; unavailable = data == nil }
            }
            #else
            pdfCard
            #endif
          case "video":
            scalableMedia { InlineVideo(attachment: attachment).id(attachment.mediaKey) }
          case "audio":
            audioCard
          default:
            fileCard
          }
        }
      }
      .overlay {
        if selected && !["image", "video"].contains(attachment.kindRaw) {
          RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2).allowsHitTesting(false)
        }
      }
      .onHover { hovering = $0 && presentation.permitsHover }
      #if os(macOS)
      .onReceive(NotificationCenter.default.publisher(for: InteractionContext.interrupted)) { note in
        if note.object as? NSWindow === presentation.host?.window { hovering = false; cancelResize() }
      }
      #endif
      .onDisappear {
        #if HARU_BENCH
        MediaLoadProbe.event?(attachment.title, "card.disappear")
        #endif
        cancelResize()
        audio.pause()
      }
      .onAppear {
        #if HARU_BENCH
        MediaLoadProbe.event?(attachment.title, "card.appear")
        #endif
      }
      .haruContextMenu {
        if attachment.kindRaw == "image" {
          HaruButton("Copy image", systemImage: "doc.on.doc") { attachment.onCopy?() }
          if presentation.editable, attachment.onCrop != nil {
            HaruButton("Crop image…", systemImage: "crop") { if presentation.editable { attachment.onCrop?() } }
          }
        }
        if let link = attachment.bookmark, let restore = attachment.restoreLink {
          HaruButton("Show as link", systemImage: "link") { restore(link.url, link.title) }
          HaruButton("Show full URL", systemImage: "globe") { restore(link.url, link.url.absoluteString) }
          if let title = link.metadata?.title, !title.isEmpty {
            HaruButton("Use page title", systemImage: "textformat") { restore(link.url, title) }
          }
        }
        if attachment.kindRaw == "sealed" {
          HaruButton("Unlock private text…", systemImage: "lock.open") { attachment.onPreview?() }
        } else {
          HaruButton("Preview", systemImage: "eye") { attachment.onPreview?() }
        }
        HaruButton("Save a copy…", systemImage: "square.and.arrow.down") { attachment.onSaveCopy?() }
        if presentation.editable {
          Divider()
          HaruButton("Delete", systemImage: "trash", role: .destructive) {
            if presentation.editable { attachment.onDeleteAttachment?() }
          }
        }
      }
      .task(id: attachment.mediaKey) {
        if attachment.kindRaw != "video" { await loadMedia() }
      }
    }
  }

  private var missingCard: some View {
    HStack(spacing: 10) {
      Image(systemName: "icloud.and.arrow.down")
        .foregroundStyle(.secondary)
      VStack(alignment: .leading, spacing: 2) {
        Text(attachment.title).font(.subheadline.weight(.medium)).lineLimit(1)
        Text("Attachment unavailable · waiting for sync")
          .font(.caption).foregroundStyle(.secondary)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
    .overlay(
      RoundedRectangle(cornerRadius: 10)
        .stroke(selected ? HaruColors.accent : HaruColors.secondaryTone(opacity: 0.25), lineWidth: selected ? 2 : 0.5)
    )
    .contentShape(Rectangle())
    .onTapGesture {
      #if os(macOS)
      if presentation.editor != nil { presentation.select(); return }
      #endif
      attachment.onSelect?()
    }
  }

  private func scalableMedia<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
    content()
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .clipShape(.rect(cornerRadius: 10))
      .padding(6)
      .overlay {
        RoundedRectangle(cornerRadius: 14)
          .strokeBorder(selected || resizeStart != nil ? Color.accentColor : .clear, lineWidth: 2)
          .allowsHitTesting(false)
      }
      .overlay {
        if presentation.editable && attachment.onResize != nil && container() != nil && (hovering || resizeStart != nil) {
          HStack(spacing: 0) {
            resizeHandle(-1)
            Spacer(minLength: 0)
            resizeHandle(1)
          }.padding(.horizontal, -9)
        }
      }
      .padding(.horizontal, container() == nil ? 6 : 0)
      .padding(.vertical, container() == nil ? 4 : 0)
  }

  private func cancelResize() {
    guard let initial = originalFraction else { return }
    originalFraction = nil
    resizeStart = nil
    attachment.resizing = false
    attachment.displayFraction = initial
    container()?.placeCard()
    attachment.onReflow?()
    #if os(macOS)
    if let host = presentation.host { presentation.capture?.releasePress(host) }
    #endif
  }

  private func resizeHandle(_ side: CGFloat) -> some View {
    Capsule().fill(Color.accentColor)
      .overlay(Capsule().stroke(.white.opacity(0.8), lineWidth: 1))
      .frame(width: 7, height: 38)
      .frame(width: 20, height: 52)
      .contentShape(Rectangle())
      #if os(macOS)
      .background { HorizontalResizeCursor() }
      #endif
      .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .onChanged { value in
          guard presentation.editable, let viewport = container() else { cancelResize(); return }
          let available = viewport.metrics.available
          if resizeStart == nil {
            #if os(macOS)
            guard let host = presentation.host, let window = host.window, window.interaction.permits(.beginDrag, host) else { return }
            presentation.capture = window.interaction
            window.interaction.capture(host) { cancelResize() }
            #endif
            originalFraction = attachment.displayFraction
            resizeStart = viewport.metrics.width
            attachment.resizing = true
            attachment.onResizeBegin?()
            #if os(macOS)
            presentation.select()
            #else
            attachment.onSelect?()
            #endif
          }
          let width = min(available, max(136, (resizeStart ?? available) + side * 2 * value.translation.width))
          guard width != viewport.metrics.width else { return }
          attachment.displayFraction = width / available
          viewport.placeCard()
          attachment.onReflow?()
        }
        .onEnded { _ in
          guard presentation.editable, let initial = originalFraction else { cancelResize(); return }
          originalFraction = nil
          attachment.resizing = false
          resizeStart = nil
          #if os(macOS)
          if let host = presentation.host { presentation.capture?.releasePress(host) }
          #endif
          if attachment.displayFraction != initial { attachment.onResize?(attachment.displayFraction) }
        })
      .accessibilityLabel("Resize media")
      .accessibilityAdjustableAction { direction in
        guard presentation.editable else { return }
        attachment.onResizeBegin?()
        attachment.displayFraction = min(1, max(0.1, attachment.displayFraction + (direction == .increment ? 0.1 : -0.1)))
        container()?.placeCard()
        attachment.onResize?(attachment.displayFraction)
        attachment.onReflow?()
      }
  }

  private var isBoard: Bool {
    #if TASKS && os(macOS)
    attachment.title.hasSuffix(".haru.png")
    #else
    false
    #endif
  }

  private var imageCard: some View {
    ZStack(alignment: .topTrailing) {
      Group {
        if let image {
          MediaPreviewImage(image: image)

            .accessibilityLabel(attachment.title)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
          RoundedRectangle(cornerRadius: 10)
            .fill(.quaternary.opacity(0.45))
            .overlay(ProgressView().controlSize(.small))
            .onAppear { HaruEditorTrace.count("media.placeholderShown") }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
      .overlay { if isBoard { RoundedRectangle(cornerRadius: 10).stroke(.quaternary).allowsHitTesting(false) } }
      .contentShape(Rectangle())
      #if os(macOS)
      .overlay {
        NativeImagePointerOverlay(attachment: attachment, image: image, presentation: presentation)
      }
      #else
      .background(ImageOriginProbe(attachment: attachment))
      .onTapGesture(count: 2) { attachment.onPreview?() }
      .onTapGesture(count: 1) { attachment.onSelect?() }
      #endif

      if !isBoard && hovering && resizeStart == nil {
        HStack(spacing: 2) {
          overlayButton("doc.on.doc", help: "Copy image") { attachment.onCopy?() }
          if presentation.editable, attachment.onCrop != nil {
            overlayButton("crop", help: "Crop image") { if presentation.editable { attachment.onCrop?() } }
          }
          overlayButton("arrow.up.left.and.arrow.down.right", help: "Fullscreen") {
            attachment.onPreview?()
          }
          overlayButton("arrow.down.circle", help: "Download") {
            attachment.onSaveCopy?()
          }
        }
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(HaruColors.blackOverlay(opacity: 0.72), in: Capsule())
        .overlay(Capsule().stroke(HaruColors.onDarkSurfaceBorder, lineWidth: 0.5))
        .shadow(color: HaruColors.blackOverlay(opacity: 0.25), radius: 6, y: 2)
        .padding(12)
        .transition(.opacity.animation(.easeInOut(duration: 0.12)))
      }

    }
  }

  private func overlayButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(HaruColors.onDarkSurfaceIcon)
        .frame(width: 26, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .haruTooltip(help)
    .accessibilityLabel(help)
  }

  private var pdfCard: some View {
    Button {
      attachment.onPreview?()
    } label: {
      HStack(spacing: 12) {
        Group {
          if let pdfThumb {
            Image(decorative: pdfThumb, scale: 1)
              .resizable()
              .scaledToFill()
              .frame(width: 44, height: 56)
              .clipShape(RoundedRectangle(cornerRadius: 5))
          } else {
            RoundedRectangle(cornerRadius: 5)
              .fill(HaruColors.statusOverdue.opacity(0.12))
              .frame(width: 44, height: 56)
              .overlay(Image(systemName: "doc.richtext").foregroundStyle(HaruColors.validationError))
          }
        }
        VStack(alignment: .leading, spacing: 3) {
          Text(attachment.title).font(.subheadline.weight(.semibold)).lineLimit(1)
          let detail = [
            "PDF",
            pdfPages.map { $0 == 1 ? "1 page" : "\($0) pages" },
            attachment.subtitle.isEmpty ? nil : attachment.subtitle,
          ].compactMap { $0 }.joined(separator: " · ")
          Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
        Image(systemName: "eye").foregroundStyle(.secondary)
      }
      .padding(.horizontal, 12).padding(.vertical, 10)
      .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator, lineWidth: 0.5))
    }
    .buttonStyle(.plain)
    .haruTooltip(String(localized: "Preview attachment"))
  }

  private var audioCard: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Button {
          audio.toggle(data: loadedBytes)
        } label: {
          Image(systemName: audio.playing ? "pause.circle.fill" : "play.circle.fill")
            .font(.title2)
            .foregroundStyle(.tint)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(audio.playing ? "Pause audio" : "Play audio")
        .haruTooltip(audio.playing ? "Pause" : "Play")
        VStack(alignment: .leading, spacing: 2) {
          Text(attachment.title).font(.subheadline.weight(.medium)).lineLimit(1)
          let label = audio.duration > 0
            ? "\(formatTime(audio.currentTime)) / \(formatTime(audio.duration))"
            : (attachment.subtitle.isEmpty ? "Audio" : attachment.subtitle)
          Text(label).font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
        Spacer(minLength: 0)
        Button {
          attachment.onPreview?()
        } label: {
          Image(systemName: "eye").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Preview attachment"))
      }
      if audio.duration > 0 {
        Slider(value: Binding(get: { audio.currentTime }, set: { audio.seek($0) }), in: 0...audio.duration)
          .controlSize(.small).accessibilityLabel("Playback position")
      }
      if let transcript = attachment.transcript, !transcript.isEmpty {
        Text(transcript)
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(2)
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 10)
    .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator, lineWidth: 0.5))
  }

  private var fileCard: some View {
    Button {
      attachment.onPreview?()
    } label: {
      HStack(spacing: 10) {
        Image(systemName: attachment.kindRaw == "sealed" ? "lock.doc.fill" : "doc.fill")
          .font(.title3)
          .foregroundStyle(attachment.kindRaw == "sealed" ? HaruColors.statusWaiting : HaruColors.accent)
        VStack(alignment: .leading, spacing: 2) {
          Text(attachment.title).font(.subheadline.weight(.medium)).lineLimit(1)
          let detail = attachment.kindRaw == "sealed"
            ? "Encrypted private text"
            : (attachment.subtitle.isEmpty ? "File" : attachment.subtitle)
          Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
        Image(systemName: attachment.kindRaw == "sealed" ? "lock.open" : "eye")
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 12).padding(.vertical, 10)
      .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).stroke(.separator, lineWidth: 0.5))
    }
    .buttonStyle(.plain)
    .haruTooltip(String(localized: "Preview attachment"))
  }

  private func fetchBytes() async -> Data? {
    if let asyncLoader = attachment.loadDataAsync {
      return await asyncLoader()
    }
    return attachment.loadData?()
  }

  private func loadMedia() async {
    unavailable = false
    #if HARU_BENCH
    MediaLoadProbe.event?(attachment.title, "loadMedia.\(attachment.kindRaw)")
    #endif
    switch attachment.kindRaw {
    case "image":
      if image != nil { return }
      if let hit = HaruMediaPresentationCache.shared.cachedImage(for: attachment.imageCacheKey) {
        image = hit
        #if HARU_BENCH
        MediaLoadProbe.prepared?(attachment.title)
        #endif
        return
      }
      let thumb = await HaruMediaPresentationCache.shared.loadImage(key: attachment.imageCacheKey) {
        await fetchBytes()
      }
      if !Task.isCancelled {
        image = thumb
        #if HARU_BENCH
        if thumb != nil { MediaLoadProbe.prepared?(attachment.title) }
        #endif
        if thumb == nil { unavailable = true }
      }
    case "pdf":
      if pdfThumb != nil { return }
      if let hit = HaruMediaPresentationCache.shared.cachedPDF(for: attachment.pdfCacheKey) {
        pdfThumb = hit.0
        pdfPages = hit.1
        return
      }
      let result = await HaruMediaPresentationCache.shared.loadPDF(key: attachment.pdfCacheKey) {
        await fetchBytes()
      }
      if !Task.isCancelled {
        pdfThumb = result.0
        pdfPages = result.1
        if result.0 == nil && result.1 == nil { unavailable = true }
      }
    case "audio":
      guard loadedBytes == nil else { return }
      guard let bytes = await fetchBytes() else {
        unavailable = true
        #if HARU_BENCH
        MediaLoadProbe.event?(attachment.title, "audio.noBytes")
        #endif
        return
      }
      #if HARU_BENCH
      MediaLoadProbe.event?(attachment.title, "audio.bytes.\(bytes.count)")
      #endif
      loadedBytes = bytes
      unavailable = !audio.prepare(bytes)
      #if HARU_BENCH
      MediaLoadProbe.event?(attachment.title, unavailable ? "audio.decodeFailed" : "audio.prepared")
      if !unavailable { MediaLoadProbe.prepared?(attachment.title) }
      #endif
    default:
      break
    }
  }

  private func formatTime(_ t: TimeInterval) -> String {
    let total = max(0, Int(t.rounded()))
    return String(format: "%d:%02d", total / 60, total % 60)
  }
}

#if os(macOS)
// Reference AppKit's player directly so AVKit is linked even in standalone
// editor hosts that otherwise only import the SwiftUI overlay.
private struct InlinePlayer: NSViewRepresentable {
  let player: AVPlayer

  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.controlsStyle = .inline
    view.player = player
    return view
  }

  func updateNSView(_ view: AVPlayerView, context: Context) {
    if view.player !== player { view.player = player }
  }
}
#else
private struct InlinePlayer: View {
  let player: AVPlayer
  var body: some View { VideoPlayer(player: player) }
}
#endif

// TextKit may replace the view provider while the same attachment stays
// visible. Share in-flight preparation and keep the staged file with its player.
@MainActor
final class InlineVideoSession: ObservableObject {
  @Published private(set) var player: AVPlayer?
  @Published private(set) var unavailable = false
  private var folder: URL?
  private var loading: Task<Void, Never>?
  private var eviction: Task<Void, Never>?
  private var hosts = Set<UUID>()
  let key: MediaCacheKey

  init(key: MediaCacheKey) { self.key = key }

  deinit {
    loading?.cancel()
    if let folder { try? FileManager.default.removeItem(at: folder) }
  }

  func attach(_ host: UUID, to attachment: HaruEmbedAttachment) {
    hosts.insert(host)
    eviction?.cancel()
    eviction = nil
    guard player == nil, loading == nil else { return }
    unavailable = false
    let asyncLoader = attachment.loadDataAsync
    let loader = attachment.loadData
    let title = attachment.title
    loading = Task { [weak self] in
      defer { if !Task.isCancelled { self?.loading = nil } }
      let bytes: Data?
      if let asyncLoader { bytes = await asyncLoader() } else { bytes = loader?() }
      guard !Task.isCancelled, self != nil else { return }
      guard let bytes else { self?.unavailable = true; return }
      do {
        let dir = try MediaStaging.make()
        defer { if self?.folder != dir { try? FileManager.default.removeItem(at: dir) } }
        let file = dir.appending(path: "video").appendingPathExtension((title as NSString).pathExtension.lowercased())
        try await Task.detached(priority: .utility) { try bytes.write(to: file) }.value
        try Task.checkCancellation()
        let asset = AVURLAsset(url: file)
        let playable = try await asset.load(.isPlayable)
        guard let self, !Task.isCancelled else { return }
        guard playable else { unavailable = true; return }
        folder = dir
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        #if HARU_BENCH
        MediaLoadProbe.prepared?(title)
        #endif
      } catch { if !Task.isCancelled { self?.unavailable = true } }
    }
  }

  func detach(_ host: UUID) {
    guard hosts.remove(host) != nil, hosts.isEmpty else { return }
    eviction = Task { [weak self] in
      // Moving the hosting view between TextKit providers can fire
      // onDisappear and onAppear during the same edit. Let reattachment
      // cancel the pause as well as the more expensive teardown.
      try? await Task.sleep(for: .milliseconds(40))
      guard !Task.isCancelled, self?.hosts.isEmpty == true else { return }
      self?.player?.pause()
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled, let self, hosts.isEmpty else { return }
      loading?.cancel()
      loading = nil
      player = nil
      if let folder { try? FileManager.default.removeItem(at: folder) }
      folder = nil
    }
  }
}

private struct InlineVideo: View {
  let attachment: HaruEmbedAttachment
  @ObservedObject private var session: InlineVideoSession
  @State private var host = UUID()

  init(attachment: HaruEmbedAttachment) {
    self.attachment = attachment
    let key = MediaCacheKey(scope: attachment.cacheScope, assetKey: attachment.mediaKey, pixelSize: 0)
    if let existing = attachment.videoSession, existing.key == key {
      session = existing
    } else {
      let fresh = InlineVideoSession(key: key)
      attachment.videoSession = fresh
      session = fresh
    }
  }

  var body: some View {
    Group {
      if let player = session.player {
        InlinePlayer(player: player)
          .overlay(alignment: .topTrailing) {
            Button { player.pause(); attachment.onPreview?() } label: {
              Image(systemName: "arrow.up.left.and.arrow.down.right")
                .padding(7).background(.black.opacity(0.65), in: Circle()).foregroundStyle(.white)
            }.buttonStyle(.plain).accessibilityLabel("Expand video").padding(8)
          }
      } else if session.unavailable {
        Button("Open video") { attachment.onPreview?() }
      } else {
        ProgressView()
      }
    }
    .accessibilityLabel(attachment.title)
    .onAppear { session.attach(host, to: attachment) }
    .onDisappear { session.detach(host) }
  }
}

#if os(iOS)
private struct ImageOriginProbe: UIViewRepresentable {
  let attachment: HaruEmbedAttachment
  func makeUIView(context: Context) -> UIView { UIView() }
  func updateUIView(_ view: UIView, context: Context) {
    attachment.previewOrigin = { [weak view] in
      guard let view, let window = view.window else { return nil }
      return view.convert(view.bounds, to: window)
    }
  }
}
#endif

// A standard Internet location remains useful when exported outside Haru.
import LinkPresentation
import WebKit

struct WebBookmark {
  let url: URL
  let label: String
  var metadata: LPLinkMetadata?
  var thumbnail: CGImage?
  var detail: String?

  @MainActor mutating func loadPreview() async throws {
    #if TASKS
    if let github = GitHubReference(url.absoluteString) {
      let issue = try await github.check()
      let info = LPLinkMetadata()
      info.title = issue.title
      metadata = info
      detail = github.label + " · " + issue.status
      return
    }
    #endif
    let provider = LPMetadataProvider()
    provider.timeout = 10
    // LinkPresentation sometimes labels a YouTube video with its channel.
    // Use the canonical video ID only, leaving tracking parameters behind.
    let reader = readerURL
    async let video = Self.videoInfo(for: reader)
    let info = try await provider.startFetchingMetadata(for: url)
    if let video = await video {
      info.title = video.title
      detail = video.author_name + " · YouTube"
    }
    metadata = info
    guard let item = info.imageProvider ?? info.iconProvider else { return }
    thumbnail = await withCheckedContinuation { continuation in
      item.loadDataRepresentation(forTypeIdentifier: "public.image") { data, _ in
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else {
          continuation.resume(returning: nil)
          return
        }
        let options: [CFString: Any] = [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 192,
        ]
        continuation.resume(returning: CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary))
      }
    }
  }

  private struct VideoInfo: Decodable, Sendable {
    let title: String
    let author_name: String
  }

  private static func videoInfo(for reader: URL) async -> VideoInfo? {
    guard reader.host == "www.youtube-nocookie.com", reader.path.hasPrefix("/embed/") else { return nil }
    let id = reader.lastPathComponent
    guard validVideoID(id),
      let endpoint = URL(string: "https://www.youtube.com/oembed?format=json&url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D\(id)")
    else { return nil }
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    guard let (bytes, response) = try? await session.data(for: URLRequest(url: endpoint, timeoutInterval: 4)),
      (response as? HTTPURLResponse)?.statusCode == 200,
      let result = try? JSONDecoder().decode(VideoInfo.self, from: bytes), !result.title.isEmpty
    else { return nil }
    return result
  }

  private static func validVideoID(_ id: String) -> Bool {
    id.count == 11 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
  }

  static func url(_ text: String) -> URL? {
    let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard raw.utf8.count <= 8192, !raw.contains(where: { $0.isWhitespace }),
      let url = URL(string: raw), ["https", "http"].contains(url.scheme?.lowercased()),
      url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
    return url
  }

  var data: Data? {
    try? PropertyListSerialization.data(fromPropertyList: ["URL": url.absoluteString, "HaruLabel": label],
      format: .binary, options: 0)
  }

  static func read(_ data: Data) -> Self? {
    guard data.count <= 65536,
      let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
      let raw = dict["URL"] as? String, let url = url(raw) else { return nil }
    return Self(url: url, label: dict["HaruLabel"] as? String ?? "")
  }

  var title: String {
    if !label.isEmpty && label != url.absoluteString { return label }
    let parts = url.path.split(separator: "/")
    let host = url.host?.lowercased() ?? ""
    if host == "github.com", parts.count >= 2 {
      let repo = parts.prefix(2).joined(separator: "/")
      if parts.count >= 4, ["issues", "pull"].contains(parts[2]), let number = Int(parts[3]) {
        return "\(repo) · \(parts[2] == "pull" ? "PR" : "Issue") #\(number)"
      }
      return repo
    }
    if host.hasSuffix(".slack.com"), parts.first == "archives" {
      return parts.count > 2 ? "Slack message · \(host)" : "Slack channel · \(host)"
    }
    return url.absoluteString
  }

  var readerURL: URL {
    let parts = url.path.split(separator: "/")
    let id: String?
    switch url.host?.lowercased() {
    case "youtu.be": id = parts.first.map(String.init)
    case "youtube.com", "www.youtube.com", "m.youtube.com":
      if parts.first == "watch" {
        id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "v" }?.value
      } else if parts.count >= 2, ["shorts", "embed", "live"].contains(parts[0]) {
        id = String(parts[1])
      } else { id = nil }
    default: id = nil
    }
    guard let id, Self.validVideoID(id),
      let player = URL(string: "https://www.youtube-nocookie.com/embed/\(id)") else { return url }
    return player
  }
}

#if os(macOS)
private struct InlinePDFReader: NSViewRepresentable {
  let data: Data
  func makeNSView(context: Context) -> PDFView {
    let reader = PDFView()
    reader.displayMode = .singlePageContinuous
    reader.document = PDFDocument(data: data)
    reader.autoScales = true
    return reader
  }
  func updateNSView(_ view: PDFView, context: Context) {}
}

private struct BookmarkReader: NSViewRepresentable {
  let url: URL
  func makeNSView(context: Context) -> WKWebView {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    let web = WKWebView(frame: .zero, configuration: config)
    var request = URLRequest(url: url)
    if url.host == "www.youtube-nocookie.com", let id = Bundle.main.bundleIdentifier {
      request.setValue("https://\(id.lowercased())/", forHTTPHeaderField: "Referer")
    }
    web.load(request)
    return web
  }
  func updateNSView(_ view: WKWebView, context: Context) {}
  static func dismantleNSView(_ web: WKWebView, coordinator: ()) {
    web.stopLoading()
    web.pauseAllMediaPlayback()
  }
}
#endif

private struct BookmarkCard: View {
  let attachment: HaruEmbedAttachment
  @State private var bookmark: WebBookmark?
  @State private var fetching = false
  @State private var failed = false
  @State private var expanded: Bool
  @Environment(\.openURL) private var openURL

  init(attachment: HaruEmbedAttachment) {
    self.attachment = attachment
    _bookmark = State(initialValue: attachment.bookmark)
    _expanded = State(initialValue: attachment.expanded)
  }

  var body: some View {
    VStack(spacing: 8) {
      if let link = bookmark {
        HStack(spacing: 10) {
          if let thumbnail = link.thumbnail, !expanded {
            Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
              .frame(width: 72, height: 62).clipShape(RoundedRectangle(cornerRadius: 6))
          }
          Button { openURL(link.url) } label: {
            VStack(alignment: .leading, spacing: 3) {
              Text(link.metadata?.title ?? link.title).font(.headline).lineLimit(2)
              Text(link.detail ?? link.url.host ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }.frame(maxWidth: .infinity, alignment: .leading)
          }.buttonStyle(.plain)
          if fetching { ProgressView().controlSize(.small) }
          if link.metadata == nil && !fetching {
            Button(failed ? "Retry preview" : "Load preview") {
              fetching = true
              Task {
                defer { fetching = false }
                do {
                  var result = link
                  try await result.loadPreview()
                  bookmark = result
                  attachment.bookmark = result
                } catch { failed = true }
              }
            }
            #if HARU_BENCH && os(macOS)
            .background(EmbedButtonMarker(name: "Load preview"))
            #endif
          }
          #if os(macOS)
          if attachment.onReflow != nil {
            Button(expanded ? "Close" : "Embed") {
              expanded.toggle()
              attachment.expanded = expanded
              attachment.onReflow?()
            }
            #if HARU_BENCH
            .background(EmbedButtonMarker(name: expanded ? "Close" : "Embed"))
            #endif
          }
          #endif
        }
        #if os(macOS)
        if expanded { BookmarkReader(url: link.readerURL) }
        #endif
      } else {
        Text(attachment.title).foregroundStyle(.secondary)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
    .task(id: attachment.mediaKey) {
      guard bookmark == nil else { return }
      let bytes: Data?
      if let load = attachment.loadDataAsync { bytes = await load() } else { bytes = attachment.loadData?() }
      guard !Task.isCancelled, let bytes, let link = WebBookmark.read(bytes) else { return }
      attachment.bookmark = link
      bookmark = link
    }
  }
}

#if HARU_BENCH && os(macOS)
// Expose geometry only. Tests still dispatch native mouse events through the window.
private struct EmbedButtonMarker: NSViewRepresentable {
  let name: String
  final class Marker: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  func makeNSView(context: Context) -> Marker { Marker() }
  func updateNSView(_ view: Marker, context: Context) {
    view.identifier = NSUserInterfaceItemIdentifier("EmbedTest." + name)
  }
}
#endif
