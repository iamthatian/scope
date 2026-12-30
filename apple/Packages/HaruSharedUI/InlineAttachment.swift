import AVKit
import AVFoundation
import ImageIO
import PDFKit
import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

#if os(macOS)
  private final class HaruImagePointerView: NSView {
    var onSelect: (() -> Void)?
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
      if event.clickCount >= 2 {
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
      }
      onMove?(hostPoint(for: event), false)
    }

    override func mouseUp(with event: NSEvent) {
      if dragging {
        onMove?(hostPoint(for: event), true)
      }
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

    func makeNSView(context: Context) -> HaruImagePointerView {
      let view = HaruImagePointerView()
      configure(view)
      return view
    }

    func updateNSView(_ nsView: HaruImagePointerView, context: Context) {
      configure(nsView)
    }

    private func configure(_ view: HaruImagePointerView) {
      view.mediaHost = attachment.mediaHost
      view.onSelect = { attachment.onSelect?() }
      view.onPreview = { attachment.onPreview?() }
      view.onMove = { point, finished in
        attachment.onMove?(image, point, finished)
      }
    }
  }

  private final class HaruAttachmentHostView<Content: View>: NSHostingView<Content> {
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
final class HaruAttachmentViewProvider: NSTextAttachmentViewProvider {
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

  override init(
    textAttachment: NSTextAttachment,
    parentView: PlatformView?,
    textLayoutManager: NSTextLayoutManager?,
    location: any NSTextLocation
  ) {
    super.init(
      textAttachment: textAttachment,
      parentView: parentView,
      textLayoutManager: textLayoutManager,
      location: location)
    tracksTextAttachmentViewBounds = true
  }

  override func loadView() {
    HaruEditorTrace.count("attachment.loadView")
    guard let embed = textAttachment as? HaruEmbedAttachment else {
      super.loadView()
      return
    }
    let card = InlineAttachmentCard(attachment: embed)
    #if os(macOS)
      let hosting = HaruAttachmentHostView(rootView: card.focusEffectDisabled())
      hosting.identifier = NSUserInterfaceItemIdentifier("HaruAttachmentHost")
      hosting.autoresizingMask = [.width, .height]
      embed.mediaHost = hosting
      view = hosting
    #else
      let controller = UIHostingController(rootView: card)
      controller.view.backgroundColor = .clear
      controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      host = controller
      view = controller.view
    #endif
  }

  override func attachmentBounds(
    for attributes: [NSAttributedString.Key: Any],
    location: any NSTextLocation,
    textContainer: NSTextContainer?,
    proposedLineFragment: CGRect,
    position: CGPoint
  ) -> CGRect {
    guard let embed = textAttachment as? HaruEmbedAttachment else {
      return super.attachmentBounds(
        for: attributes, location: location, textContainer: textContainer,
        proposedLineFragment: proposedLineFragment, position: position)
    }
    let available = max(1, proposedLineFragment.width - 4)
    switch embed.kindRaw {
    case "image", "video":
      let width = embed.mediaWidth(available)
      let ratio = embed.kindRaw == "video" ? 16.0 / 9 : max(0.1, embed.aspectRatio ?? 1.5)
      return CGRect(x: 0, y: 0, width: available, height: ceil(width / ratio) + 6)
    case "audio":
      let width = min(available, 380)
      let height: CGFloat = (embed.transcript?.isEmpty == false) ? 114 : 82
      return CGRect(x: 0, y: 0, width: width, height: height)
    case "pdf":
      return CGRect(x: 0, y: 0, width: min(available, 380), height: 78)
    case "entity":
      let font = (attributes[.font] as? EditorFont) ?? EditorFont.systemFont(ofSize: 16)
      embed.fontSize = font.pointSize
      let title: String
      if let ref = EntityRef.fromEmbedID(embed.embedID) {
        title = EntityEmbedStore.shared.snapshot(for: ref).title
      } else {
        title = embed.title
      }
      let textWidth = ceil((title as NSString).size(withAttributes: [.font: font]).width)
      let iconAndPadding = ceil(font.pointSize * 1.35) + 12
      let maxWidth = max(120, proposedLineFragment.width - 4)
      let width = min(maxWidth, max(48, textWidth + iconAndPadding))
      let height = ceil(font.ascender - font.descender)
      return CGRect(x: 0, y: font.descender, width: width, height: height)
    default:
      return CGRect(x: 0, y: 0, width: min(available, 360), height: 60)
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
    min(available, max(136, available * displayFraction))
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
  @State private var liveWidth: CGFloat?
  @State private var image: CGImage?
  @State private var pdfThumb: CGImage?
  @State private var pdfPages: Int?
  @State private var unavailable = false
  @State private var loadedBytes: Data?
  @State private var selected = false
  @State private var hovering = false
  @State private var copiedToast = false
  @StateObject private var audio = InlineAudioPlayer()

  init(attachment: HaruEmbedAttachment) {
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
      EntityEmbedCard(attachment: attachment, ref: ref)
    } else {
      Group {
        if unavailable {
          missingCard
        } else {
          switch attachment.kindRaw {
          case "image":
            scalableMedia { imageCard }
          case "pdf":
            pdfCard
          case "video":
            scalableMedia { InlineVideo(attachment: attachment) }
          case "audio":
            audioCard
          default:
            fileCard
          }
        }
      }
      .onHover { hovering = $0 }
      .onDisappear { audio.pause() }
      .onAppear {
        selected = attachment.isSelected
        attachment.onSelectionChanged = { isSel in
          if Thread.isMainThread {
            selected = isSel
          } else {
            DispatchQueue.main.async { selected = isSel }
          }
        }
      }
      .haruContextMenu {
        if attachment.kindRaw == "image" {
          HaruButton("Copy image", systemImage: "doc.on.doc") { copyAsset() }
          if attachment.onCrop != nil {
            HaruButton("Crop image…", systemImage: "crop") { attachment.onCrop?() }
          }
        }
        if attachment.kindRaw == "sealed" {
          HaruButton("Unlock private text…", systemImage: "lock.open") { attachment.onPreview?() }
        } else {
          HaruButton("Preview", systemImage: "eye") { attachment.onPreview?() }
        }
        HaruButton("Save a copy…", systemImage: "square.and.arrow.down") { attachment.onSaveCopy?() }
        Divider()
        HaruButton("Delete", systemImage: "trash", role: .destructive) {
          attachment.onDeleteAttachment?()
        }
      }
      .task(id: attachment.mediaKey) {
        if attachment.kindRaw != "video" { await loadMedia() }
      }
    }
  }

  private func copyAsset() {
    if let onCopy = attachment.onCopy {
      onCopy()
      showCopiedToast()
      return
    }
    guard let bytes = loadedBytes else { return }
    #if os(macOS)
      if let img = NSImage(data: bytes) {
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects([img])
        showCopiedToast()
      }
    #else
      if let img = UIImage(data: bytes) {
        UIPasteboard.general.image = img
        showCopiedToast()
      }
    #endif
  }

  private func showCopiedToast() {
    withAnimation(.easeInOut(duration: 0.15)) { copiedToast = true }
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1300))
      withAnimation(.easeInOut(duration: 0.2)) { copiedToast = false }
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
    .onTapGesture { attachment.onSelect?() }
  }

  private func scalableMedia<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
    GeometryReader { geometry in
      let available = max(1, geometry.size.width)
      let width = min(available, liveWidth ?? attachment.mediaWidth(available))
      content()
        .frame(width: width, height: max(1, geometry.size.height - 6))
        .clipShape(.rect(cornerRadius: 10))
        .overlay {
          RoundedRectangle(cornerRadius: 10)
            .strokeBorder(selected || resizeStart != nil ? Color.accentColor : .clear, lineWidth: 2)
            .allowsHitTesting(false)
        }
        .overlay {
          if attachment.onResize != nil && (hovering || selected || resizeStart != nil) {
            HStack(spacing: 0) {
              resizeHandle(-1, available: available)
              Spacer()
              resizeHandle(1, available: available)
            }
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }.coordinateSpace(name: "mediaHost")
  }

  private func resizeHandle(_ side: CGFloat, available: CGFloat) -> some View {
    Capsule().fill(.black.opacity(0.55))
      .overlay(Capsule().stroke(.white.opacity(0.8), lineWidth: 1))
      .frame(width: 5, height: 36)
      .frame(width: 20, height: 52)
      .contentShape(Rectangle())
      #if os(macOS)
      .onHover { inside in
        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
      }
      #endif
      .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
        .onChanged { value in
          if resizeStart == nil {
            resizeStart = attachment.mediaWidth(available)
            attachment.resizing = true
            attachment.onSelect?()
          }
          let width = min(available, max(136, (resizeStart ?? available) + side * 2 * value.translation.width))
          guard width != liveWidth else { return }
          liveWidth = width
          attachment.displayFraction = width / available
          attachment.onReflow?()
        }
        .onEnded { _ in
          attachment.onResize?(attachment.displayFraction)
          attachment.resizing = false
          resizeStart = nil
          liveWidth = nil
        })
      .accessibilityLabel("Resize media")
      .accessibilityAdjustableAction { direction in
        attachment.displayFraction = min(1, max(0.1, attachment.displayFraction + (direction == .increment ? 0.1 : -0.1)))
        attachment.onResize?(attachment.displayFraction)
        attachment.onReflow?()
      }
  }

  private var imageCard: some View {
    ZStack(alignment: .topTrailing) {
      Group {
        if let image {
          Image(decorative: image, scale: 1)
            .resizable()
            .scaledToFit()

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
      .contentShape(Rectangle())
      #if os(macOS)
      .overlay {
        NativeImagePointerOverlay(attachment: attachment, image: image)
      }
      #else
      .onTapGesture(count: 2) { attachment.onPreview?() }
      .onTapGesture(count: 1) { attachment.onSelect?() }
      #endif

      if hovering || selected {
        HStack(spacing: 2) {
          overlayButton("doc.on.doc", help: "Copy image") { copyAsset() }
          if attachment.onCrop != nil {
            overlayButton("crop", help: "Crop image") { attachment.onCrop?() }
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

      if copiedToast {
        HStack(spacing: 5) {
          Image(systemName: "checkmark.circle.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(HaruColors.onDarkSurfaceSecondary)
          Text("Copied")
            .font(.caption.weight(.medium))
            .foregroundStyle(HaruColors.onDarkSurface)
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(HaruColors.blackOverlay(opacity: 0.78), in: Capsule())
        .overlay(Capsule().stroke(HaruColors.onDarkSurfaceBorder, lineWidth: 0.5))
        .shadow(color: HaruColors.blackOverlay(opacity: 0.25), radius: 6, y: 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .padding(.bottom, 14)
        .allowsHitTesting(false)
        .transition(.opacity.combined(with: .scale(scale: 0.94)))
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
    switch attachment.kindRaw {
    case "image":
      if image != nil { return }
      if let hit = HaruMediaPresentationCache.shared.cachedImage(for: attachment.imageCacheKey) {
        image = hit
        return
      }
      let thumb = await HaruMediaPresentationCache.shared.loadImage(key: attachment.imageCacheKey) {
        await fetchBytes()
      }
      if !Task.isCancelled {
        image = thumb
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
      guard let bytes = await fetchBytes() else { unavailable = true; return }
      loadedBytes = bytes
      unavailable = !audio.prepare(bytes)
    default:
      break
    }
  }

  private func formatTime(_ t: TimeInterval) -> String {
    let total = max(0, Int(t.rounded()))
    return String(format: "%d:%02d", total / 60, total % 60)
  }
}

private struct InlineVideo: View {
  let attachment: HaruEmbedAttachment
  @State private var player: AVPlayer?
  @State private var folder: URL?
  @State private var unavailable = false

  var body: some View {
    Group {
      if let player {
        VideoPlayer(player: player)
          .overlay(alignment: .topTrailing) {
            Button { player.pause(); attachment.onPreview?() } label: {
              Image(systemName: "arrow.up.left.and.arrow.down.right")
                .padding(7).background(.black.opacity(0.65), in: Circle()).foregroundStyle(.white)
            }.buttonStyle(.plain).accessibilityLabel("Expand video").padding(8)
          }
      } else if unavailable {
        Button("Open video") { attachment.onPreview?() }
      } else {
        ProgressView()
      }
    }
    .accessibilityLabel(attachment.title)
    .task(id: attachment.mediaKey) {
      clean()
      unavailable = false
      let bytes: Data?
      if let asyncLoader = attachment.loadDataAsync {
        bytes = await asyncLoader()
      } else {
        bytes = attachment.loadData?()
      }
      guard let bytes else { unavailable = true; return }
      let ext = (attachment.title as NSString).pathExtension.lowercased()
      do {
        let dir = try MediaStaging.make()
        let file = dir.appending(path: "video").appendingPathExtension(ext)
        defer { if folder != dir { try? FileManager.default.removeItem(at: dir) } }
        try await Task.detached(priority: .utility) { try bytes.write(to: file) }.value
        let asset = AVURLAsset(url: file)
        guard try await asset.load(.isPlayable) else { unavailable = true; return }
        try Task.checkCancellation()
        folder = dir
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
      } catch { if !Task.isCancelled { unavailable = true } }
    }
    .onDisappear { clean() }
  }

  private func clean() {
    player?.pause()
    player = nil
    if let folder { try? FileManager.default.removeItem(at: folder) }
    folder = nil
  }
}
