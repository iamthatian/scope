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

  private final class HaruAttachmentHostView<Content: View>: NSHostingView<Content> {
    weak var presentation: AttachmentPresentation?

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if let presentation, newWindow !== window {
        presentation.capture?.releasePress(self)
        presentation.owner?.unbind(presentation)
      }
      super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let presentation, window != nil { presentation.owner?.bind(presentation) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func scrollWheel(with event: NSEvent) {
      let consume = HaruDocumentScrollCoordinator.shared.shouldEmbeddedViewConsume(
        event,
        view: self,
        policy: .image,
        canScrollHorizontally: false
      )
      if consume {
        super.scrollWheel(with: event)
      } else {
        HaruDocumentScrollCoordinator.shared.forwardToDocument(event, from: self)
      }
    }
  }
#endif

@MainActor
final class HaruAttachmentViewProvider: NativeAttachmentViewProvider {
  private static var registered = false
  static func register() {
    guard !registered else { return }
    registered = true
    HaruEmbedAttachment.makeViewProvider = { embed, parent, location, container in
      HaruAttachmentViewProvider(
        textAttachment: embed,
        parentView: parent as? PlatformView,
        textLayoutManager: container?.textLayoutManager,
        location: location)
    }
  }

  #if os(iOS)
    private var host: UIHostingController<InlineAttachmentCard>?
  #endif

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
    let card = InlineAttachmentCard(attachment: embed, container: container, presentation: binding)
    #if os(macOS)
      let hosting = HaruAttachmentHostView(rootView: card.focusEffectDisabled())
      hosting.identifier = NSUserInterfaceItemIdentifier("HaruAttachmentHost")
      if media || embed.kindRaw == "bookmark" || embed.kindRaw == "pdf" { hosting.sizingOptions = [] }
      embed.mediaHost = hosting
      hosting.presentation = binding
      binding.host = hosting
      embed.attachmentPresentation = binding
      if let editor {
        binding.bind(to: editor.attachmentMembership, editor: editor, attachment: embed, offset: occurrence)
      }
      let content: NSView = hosting
    #else
      let controller = UIHostingController(rootView: card)
      controller.view.backgroundColor = .clear
      host = controller
      let content: UIView = controller.view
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
