import ImageIO
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

private extension Color {
  static var viewerPaper: Color {
    #if os(macOS)
      Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          ? NSColor(white: 0.105, alpha: 1) : NSColor(white: 0.975, alpha: 1)
      })
    #else
      Color(uiColor: .systemBackground)
    #endif
  }
}

struct ImageViewerRequest: Identifiable {
  let id = UUID()
  let recordID: String?
  let rowID: UUID
  let key: String
  let name: String
  let data: Data
  var origin: CGRect? = nil
  #if TASKS && os(macOS)
  var board: SketchBoard? = nil
  #endif
}

enum ImageTransform {
  static func isSVG(_ data: Data) -> Bool {
    String(decoding: data.prefix(8192), as: UTF8.self).contains("<svg")
  }

  static func svgSize(_ data: Data) -> CGSize? {
    #if os(macOS)
      let size = NSImage(data: data)?.size
    #else
      let size = UIImage(data: data)?.size
    #endif
    guard let size, size.width.isFinite, size.height.isFinite,
      size.width > 0, size.height > 0 else { return nil }
    return size
  }

  // ImageIO can return a source with no decodable frames for SVG. Render the
  // native vector representation onto opaque white before previewing or cropping.
  static func svg(_ data: Data, pixels: Int) -> CGImage? {
    guard let size = svgSize(data) else { return nil }
    let longest = max(size.width, size.height)
    let target = pixels > 0 ? CGFloat(pixels) : min(4096, max(2048, longest))
    let rect = CGRect(x: 0, y: 0, width: max(1, (size.width / longest * target).rounded()),
                      height: max(1, (size.height / longest * target).rounded()))
    #if os(macOS)
      guard let vector = NSImage(data: data),
        let context = CGContext(data: nil, width: Int(rect.width), height: Int(rect.height),
          bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
      context.setFillColor(gray: 1, alpha: 1)
      context.fill(rect)
      NSGraphicsContext.saveGraphicsState()
      defer { NSGraphicsContext.restoreGraphicsState() }
      NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
      vector.draw(in: rect)
      return context.makeImage()
    #else
      guard let vector = UIImage(data: data) else { return nil }
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      format.opaque = true
      return UIGraphicsImageRenderer(size: rect.size, format: format).image { renderer in
        renderer.cgContext.setFillColor(gray: 1, alpha: 1)
        renderer.fill(rect)
        vector.draw(in: rect)
      }.cgImage
    #endif
  }

  /// Decodes full-resolution orientation-corrected CGImage (EXIF orientation applied).
  static func fullImage(_ data: Data) -> CGImage? {
    if isSVG(data) { return svg(data, pixels: 0) }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 4096
    let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 4096
    let maxDim = max(w, h)
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: maxDim,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
  }

  /// Crops a CGImage using a normalized rect in [0, 1] x [0, 1] and encodes PNG data.
  static func crop(_ image: CGImage, normalized rect: CGRect) -> (Data, Int, Int)? {
    let px = CGRect(
      x: (rect.minX * CGFloat(image.width)).rounded(),
      y: (rect.minY * CGFloat(image.height)).rounded(),
      width: max(1, (rect.width * CGFloat(image.width)).rounded()),
      height: max(1, (rect.height * CGFloat(image.height)).rounded())
    ).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    guard !px.isEmpty, let cropped = image.cropping(to: px) else { return nil }
    let out = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(
        out as CFMutableData, UTType.png.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(dest, cropped, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return (out as Data, cropped.width, cropped.height)
  }
}

struct ImageLightboxView: View {
  let request: ImageViewerRequest
  let onCopy: () -> Void
  let onCrop: (() -> Void)?
  let onLink: () -> Void
  let onDownload: () -> Void
  let onPrevious: (() -> Void)?
  let onNext: (() -> Void)?
  let onClose: () -> Void
  var panelID: UUID? = nil
  @State private var image: CGImage?
  @State private var pan = CGSize.zero
  @GestureState private var drag = CGSize.zero
  private func bounded(_ offset: CGSize, size: CGSize, viewport: CGSize) -> CGSize {
    let x = max(0, (size.width * zoom - viewport.width) / 2)
    let y = max(0, (size.height * zoom - viewport.height) / 2)
    return CGSize(width: min(x, max(-x, offset.width)), height: min(y, max(-y, offset.height)))
  }
  @State private var initialZoom: CGFloat?
  @State private var zoom: CGFloat = 1.0
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var failed = false
  @State private var expanded = false
  @State private var closing = false

  private func dismiss() {
    guard !closing else { return }
    closing = true
    guard expanded, !reduceMotion, image != nil else { onClose(); return }
    withAnimation(.easeInOut(duration: 0.21), completionCriteria: .removed) {
      expanded = false
    } completion: { onClose() }
  }

  var body: some View {
    ZStack {
      Color.viewerPaper.ignoresSafeArea()
        .opacity(expanded || failed ? 1 : 0)
        .onTapGesture { dismiss() }

      if let image {
        GeometryReader { geo in
          #if os(macOS)
          let fit = min(1, geo.size.width * 0.88 / CGFloat(image.width),
                        min(geo.size.height * 0.76, geo.size.height - 116) / CGFloat(image.height))
          #else
          let fit = min((geo.size.width - 48) / CGFloat(image.width),
                        (geo.size.height - 112) / CGFloat(image.height))
          #endif
          let size = CGSize(width: CGFloat(image.width) * max(0.001, fit),
                            height: CGFloat(image.height) * max(0.001, fit))
          let source = request.origin
          let ratio = source.map { min($0.width / size.width, $0.height / size.height) } ?? 0.96
          let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
          let offset = bounded(CGSize(width: pan.width + drag.width, height: pan.height + drag.height),
                               size: size, viewport: geo.size)
          let open = expanded || reduceMotion
          // Interpolate one texture with a fixed layout through the entire transition.
          ZStack {
            #if os(macOS)
            if image.alphaInfo == .first || image.alphaInfo == .last ||
              image.alphaInfo == .premultipliedFirst || image.alphaInfo == .premultipliedLast {
              Canvas { context, bounds in
                var checks = Path()
                for y in stride(from: 0, to: Int(bounds.height) + 1, by: 5) {
                  for x in stride(from: (y / 5) % 2 * 5, to: Int(bounds.width) + 1, by: 10) {
                    checks.addRect(CGRect(x: x, y: y, width: 5, height: 5))
                  }
                }
                context.fill(checks, with: .color(.primary.opacity(0.055)))
              }.clipped()
            }
            #endif
            MediaPreviewImage(image: image).allowsHitTesting(false)
          }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { zoom = zoom == 1 ? 2 : 1 }
            .scaleEffect(open ? zoom : ratio)
            .position(x: open ? center.x + offset.width : (source?.midX ?? center.x),
                      y: open ? center.y + offset.height : (source?.midY ?? center.y))
            .opacity(expanded || source != nil ? 1 : 0)
            .gesture(DragGesture().updating($drag) { value, state, _ in state = value.translation }
              .onEnded { value in
                pan = bounded(CGSize(width: pan.width + value.translation.width,
                                     height: pan.height + value.translation.height), size: size, viewport: geo.size)
              })
            .onChange(of: zoom) { pan = bounded(pan, size: size, viewport: geo.size) }
            .task {
              await Task.yield()
              guard !closing, !Task.isCancelled else { return }
              withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) { expanded = true }
            }
          .simultaneousGesture(MagnifyGesture()
            .onChanged { value in zoom = min(4, max(0.25, (initialZoom ?? zoom) * value.magnification))
              if initialZoom == nil { initialZoom = zoom / value.magnification }
            }.onEnded { _ in initialZoom = nil })
        }
      } else if failed {
        Text("This image could not be read.").foregroundStyle(Color.primary)
      } else {
        ProgressView().controlSize(.large).tint(Color.primary)
      }

      VStack {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 10) {
            zoomControls
            Spacer()
            imageActions
          }
          VStack(spacing: 8) { imageActions; zoomControls }
        }
        #if os(macOS)
        .padding(.leading, 88).padding(.trailing, 10).padding(.top, 8)
        #else
        .padding(.horizontal, 12).padding(.vertical, 10)
        #endif
        Spacer()
      }
      .opacity(expanded || failed ? 1 : 0)
    }
    #if os(macOS)
    .onReceive(NotificationCenter.default.publisher(for: ViewerHost.key)) { notification in
      guard notification.object as? UUID == (panelID ?? request.id),
        let code = notification.userInfo?["key"] as? UInt16 else { return }
      switch code {
      case 53: dismiss()
      case 123: onPrevious?()
      case 124: onNext?()
      case 8: onCopy()
      case 24: zoom = min(4, zoom + 0.25)
      case 27: zoom = max(0.25, zoom - 0.25)
      case 29: zoom = 1
      default: break
      }
    }
    #endif
    .task(id: request.id) {
      let data = request.data
      let decoded = await Task.detached(priority: .userInitiated) {
        ImageTransform.fullImage(data)
      }.value
      guard !Task.isCancelled else { return }
      failed = decoded == nil
      image = decoded
    }
  }

  private var zoomControls: some View {
    #if os(macOS)
    Menu {
      Button("Zoom in") { zoom = min(4, zoom + 0.25) }
      Button("Zoom out") { zoom = max(0.25, zoom - 0.25) }
      Divider()
      ForEach([50, 75, 100, 125, 150, 200, 400], id: \.self) { level in
        Button("\(level)%") { zoom = CGFloat(level) / 100 }
      }
    } label: {
      Text("\(Int((zoom * 100).rounded()))%").font(.system(size: 13, weight: .medium).monospacedDigit())
        .frame(width: 74, height: 38).contentShape(Capsule())
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    .frame(width: 74, height: 38)
    .foregroundStyle(Color.primary.opacity(0.82))
    .background(Color.viewerPaper.opacity(0.96), in: Capsule())
    .overlay(Capsule().stroke(Color.primary.opacity(0.09), lineWidth: 0.75).padding(0.5).allowsHitTesting(false))
    .accessibilityLabel("Zoom")
    #else
    HStack(spacing: 2) {
      barButton("minus.magnifyingglass", help: "Zoom out") { zoom = max(0.25, zoom - 0.25) }
      Button { zoom = 1 } label: {
        Text("\(Int((zoom * 100).rounded()))%")
          .font(.caption.monospacedDigit())
          .foregroundStyle(Color.secondary)
          .frame(width: 44)
      }.buttonStyle(.plain).haruTooltip("Reset zoom")
      barButton("plus.magnifyingglass", help: "Zoom in") { zoom = min(4, zoom + 0.25) }
    }
    .padding(.horizontal, 6).padding(.vertical, 3)
    .background(Material.regular, in: Capsule())
    #endif
  }

  private var imageActions: some View {
    HStack(spacing: 2) {
      if let onCrop {
        barButton("crop", help: "Crop image", action: onCrop)
        Divider().frame(height: 16)
      }
      barButton("doc.on.doc", help: "Copy image", action: onCopy)
        .keyboardShortcut("c", modifiers: .command)
      barButton("link", help: "Copy image link", action: onLink)
      barButton("arrow.down.circle", help: "Download", action: onDownload)
      if onPrevious != nil || onNext != nil {
        Divider().frame(height: 16)
        barButton("chevron.left", help: "Previous image") { onPrevious?() }
          .keyboardShortcut(.leftArrow, modifiers: []).disabled(onPrevious == nil)
        barButton("chevron.right", help: "Next image") { onNext?() }
          .keyboardShortcut(.rightArrow, modifiers: []).disabled(onNext == nil)
      }
      Divider().frame(height: 16)
      barButton("xmark", help: "Close", action: dismiss)
        .keyboardShortcut(.escape, modifiers: [])
    }
    .padding(.horizontal, 6).padding(.vertical, 3)
    #if os(macOS)
    .background(Color.viewerPaper.opacity(0.96), in: Capsule())
    .overlay(Capsule().stroke(Color.primary.opacity(0.09), lineWidth: 0.75).padding(0.5).allowsHitTesting(false))
    #else
    .background(Material.regular, in: Capsule())
    #endif
  }

  private func barButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Color.primary.opacity(0.72))
        #if os(macOS)
        .frame(width: 32, height: 32)
        #else
        .frame(width: 44, height: 44)
        #endif
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .haruTooltip(help)
    .accessibilityLabel(help)
  }
}

private enum CropAspect: String, CaseIterable, Identifiable {
  case free = "Free"
  case square = "1:1"
  case fourThree = "4:3"
  case sixteenNine = "16:9"
  var id: String { rawValue }
  var ratio: CGFloat? {
    switch self {
    case .free: nil
    case .square: 1
    case .fourThree: 4.0 / 3.0
    case .sixteenNine: 16.0 / 9.0
    }
  }
}

struct ImageCropSheet: View {
  let request: ImageViewerRequest
  let onApply: (Data, Int, Int) -> Void
  let onCancel: () -> Void
  @State private var image: CGImage?
  @State private var normRect = CGRect(x: 0, y: 0, width: 1, height: 1)
  @State private var saving = false
  @State private var decodeFailed = false
  @State private var dragStart: CGRect?
  @State private var aspect: CropAspect = .free

  var body: some View {
    #if TASKS && os(macOS)
    if let board = request.board {
      PencilSheet(board: board, save: { onApply($0, 1280, 720) }, cancel: onCancel)
        .onReceive(NotificationCenter.default.publisher(for: ViewerPanel.escape)) { note in
          if note.object as? UUID == request.id { onCancel() }
        }
    } else { crop }
    #else
    crop
    #endif
  }

  private var crop: some View {
    VStack(spacing: 0) {
      HStack {
        Menu {
          Picker("Aspect", selection: $aspect) {
            ForEach(CropAspect.allCases) { Text($0.rawValue).tag($0) }
          }.pickerStyle(.inline)
          Button("Reset") {
            aspect = .free
            normRect = CGRect(x: 0, y: 0, width: 1, height: 1)
          }
        } label: { Image(systemName: "aspectratio") }
        .fixedSize().accessibilityLabel("Crop options")
        .onChange(of: aspect) { applyAspect() }
        Spacer()
        if saving { ProgressView().controlSize(.small) }
        HaruButton("Cancel") { onCancel() }.keyboardShortcut(.escape, modifiers: []).disabled(saving)
          #if os(macOS)
          .onReceive(NotificationCenter.default.publisher(for: ViewerPanel.escape)) { notification in
            if !saving, notification.object as? UUID == request.id { onCancel() }
          }
          #endif
        HaruButton("Save") {
          guard let image else { return }
          saving = true
          let rect = normRect
          Task {
            let result = await Task.detached(priority: .userInitiated) {
              ImageTransform.crop(image, normalized: rect)
            }.value
            saving = false
            if let (png, width, height) = result { onApply(png, width, height) }
          }
        }
        .buttonStyle(.bordered).keyboardShortcut(.defaultAction)
        .disabled(image == nil || saving || normRect == CGRect(x: 0, y: 0, width: 1, height: 1))
      }
      .padding(14)
      ZStack {
        Color.viewerPaper
        if let image {
          GeometryReader { geo in
            let fitted = fittedFrame(
              imageSize: CGSize(width: image.width, height: image.height),
              in: CGSize(width: max(1, geo.size.width - 48), height: max(1, geo.size.height - 48)))
            let origin = CGPoint(
              x: (geo.size.width - fitted.width) / 2,
              y: (geo.size.height - fitted.height) / 2)
            let box = CGRect(
              x: origin.x + normRect.minX * fitted.width,
              y: origin.y + normRect.minY * fitted.height,
              width: normRect.width * fitted.width,
              height: normRect.height * fitted.height)

            ZStack(alignment: .topLeading) {
              Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: fitted.width, height: fitted.height)
                .position(x: geo.size.width / 2, y: geo.size.height / 2)

              // Dimmed mask outside crop box
              Rectangle()
                .fill(Color.viewerPaper.opacity(0.65))
                .mask(
                  Rectangle()
                    .overlay(
                      Rectangle()
                        .frame(width: box.width, height: box.height)
                        .position(x: box.midX, y: box.midY)
                        .blendMode(.destinationOut)
                    )
                )
                .allowsHitTesting(false)

              // Interior move gesture + border + rule-of-thirds grid
              ZStack {
                Rectangle()
                  .fill(Color.primary.opacity(0.001))
                // Rule of thirds
                Path { path in
                  let w = box.width, h = box.height
                  path.move(to: CGPoint(x: w / 3, y: 0))
                  path.addLine(to: CGPoint(x: w / 3, y: h))
                  path.move(to: CGPoint(x: 2 * w / 3, y: 0))
                  path.addLine(to: CGPoint(x: 2 * w / 3, y: h))
                  path.move(to: CGPoint(x: 0, y: h / 3))
                  path.addLine(to: CGPoint(x: w, y: h / 3))
                  path.move(to: CGPoint(x: 0, y: 2 * h / 3))
                  path.addLine(to: CGPoint(x: w, y: 2 * h / 3))
                }
                .stroke(Color.primary.opacity(0.3), lineWidth: 0.75)
                Rectangle()
                  .stroke(Color.primary, lineWidth: 0.75)
              }
              .frame(width: box.width, height: box.height)
              .position(x: box.midX, y: box.midY)
              .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                  .onChanged { value in
                    let base = dragStart ?? normRect
                    if dragStart == nil { dragStart = base }
                    let dx = value.translation.width / fitted.width
                    let dy = value.translation.height / fitted.height
                    let nx = max(0, min(1 - base.width, base.minX + dx))
                    let ny = max(0, min(1 - base.height, base.minY + dy))
                    normRect = CGRect(x: nx, y: ny, width: base.width, height: base.height)
                  }
                  .onEnded { _ in dragStart = nil }
              )

              if aspect == .free {
                cornerHandle(at: CGPoint(x: box.midX, y: box.minY), fitted: fitted, left: nil, top: true)
                cornerHandle(at: CGPoint(x: box.midX, y: box.maxY), fitted: fitted, left: nil, top: false)
                cornerHandle(at: CGPoint(x: box.minX, y: box.midY), fitted: fitted, left: true, top: nil)
                cornerHandle(at: CGPoint(x: box.maxX, y: box.midY), fitted: fitted, left: false, top: nil)
              }
              cornerHandle(at: CGPoint(x: box.minX, y: box.minY), fitted: fitted, left: true, top: true)
              cornerHandle(at: CGPoint(x: box.maxX, y: box.minY), fitted: fitted, left: false, top: true)
              cornerHandle(at: CGPoint(x: box.minX, y: box.maxY), fitted: fitted, left: true, top: false)
              cornerHandle(at: CGPoint(x: box.maxX, y: box.maxY), fitted: fitted, left: false, top: false)
            }
          }
        } else if decodeFailed {
          Text("This image could not be read.")
        } else {
          ProgressView().controlSize(.large).tint(Color.primary)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

    }
    .background(Color.viewerPaper.ignoresSafeArea())
    .task(id: request.id) {
      let data = request.data
      let decoded = await Task.detached(priority: .userInitiated) {
        ImageTransform.fullImage(data)
      }.value
      if !Task.isCancelled { image = decoded; decodeFailed = decoded == nil }
    }
  }

  private func cornerHandle(at point: CGPoint, fitted: CGSize, left: Bool?, top: Bool?) -> some View {
    Circle()
      .fill(Color.primary)
      .frame(width: 10, height: 10)
      .shadow(color: HaruColors.blackOverlay(opacity: 0.4), radius: 2)
      .frame(width: 28, height: 28)
      .contentShape(Rectangle())
      .gesture(
        DragGesture(minimumDistance: 1, coordinateSpace: .global)
          .onChanged { value in
            let base = dragStart ?? normRect
            if dragStart == nil { dragStart = base }
            let dx = value.translation.width / fitted.width
            let dy = value.translation.height / fitted.height
            let minSide: CGFloat = 0.08
            var minX = base.minX
            var maxX = base.maxX
            var minY = base.minY
            var maxY = base.maxY
            if left == true {
              minX = max(0, min(maxX - minSide, base.minX + dx))
            } else if left == false {
              maxX = min(1, max(minX + minSide, base.maxX + dx))
            }
            if top == true {
              minY = max(0, min(maxY - minSide, base.minY + dy))
            } else if top == false {
              maxY = min(1, max(minY + minSide, base.maxY + dy))
            }
            if let ratio = aspect.ratio, let image {
              let imgRatio = CGFloat(image.width) / max(1, CGFloat(image.height))
              let normRatio = ratio / imgRatio
              let w = maxX - minX
              let targetH = w / normRatio
              if top == true {
                minY = max(0, maxY - targetH)
              } else {
                maxY = min(1, minY + targetH)
              }
              let finalH = maxY - minY
              let finalW = finalH * normRatio
              if left == true { minX = maxX - finalW } else { maxX = minX + finalW }
            }
            normRect = CGRect(
              x: max(0, minX), y: max(0, minY),
              width: max(minSide, min(1 - max(0, minX), maxX - minX)),
              height: max(minSide, min(1 - max(0, minY), maxY - minY)))
          }
          .onEnded { _ in dragStart = nil }
      )
      .position(point)
  }

  private func applyAspect() {
    guard let ratio = aspect.ratio, let image else { return }
    let imgRatio = CGFloat(image.width) / max(1, CGFloat(image.height))
    let normRatio = ratio / imgRatio
    var w = normRect.width
    var h = w / normRatio
    if h > 1 {
      h = 1
      w = h * normRatio
    }
    if w > 1 {
      w = 1
      h = w / normRatio
    }
    let cx = normRect.midX
    let cy = normRect.midY
    let x = max(0, min(1 - w, cx - w / 2))
    let y = max(0, min(1 - h, cy - h / 2))
    normRect = CGRect(x: x, y: y, width: w, height: h)
  }

  private func fittedFrame(imageSize: CGSize, in bounds: CGSize) -> CGSize {
    guard imageSize.width > 0, imageSize.height > 0 else { return bounds }
    let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
    return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
  }
}

#if os(macOS)
// A full-size content view reaches under the transparent title bar while
// AppKit keeps its standard window buttons above the viewer.
final class ViewerHost: NSHostingView<AnyView> {
  static let key = Notification.Name("HaruViewerKey")
  var requestID: UUID?
  override var acceptsFirstResponder: Bool { true }
  override func keyDown(with event: NSEvent) {
    if !handle(event) { super.keyDown(with: event) }
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    handle(event) || super.performKeyEquivalent(with: event)
  }
  private func handle(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, let requestID,
      window?.interaction.permits(.keyboardCommand, self) == true else { return false }
    let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
    guard (modifiers.isEmpty && [53, 123, 124].contains(event.keyCode)) ||
      (modifiers.subtracting(.shift) == .command && [8, 24, 27, 29].contains(event.keyCode)) else { return false }
    if window?.interaction.consumeEscape(event) == true { return true }
    NotificationCenter.default.post(name: Self.key, object: requestID, userInfo: ["key": event.keyCode])
    return true
  }
}

// Cropping and drawing have their own editing controls and keyboard focus.
final class ViewerPanel: NSPanel {
  static let escape = Notification.Name("HaruViewerEscape")
  var requestID: UUID?
  override var canBecomeKey: Bool { true }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == 53, !interaction.nativeTracking, let requestID {
      if event.isARepeat { return }
      if (firstResponder as? NSTextView)?.hasMarkedText() == true { super.sendEvent(event); return }
      NotificationCenter.default.post(name: Self.escape, object: requestID)
      return
    }
    super.sendEvent(event)
  }
}

private struct MediaOverlay<Overlay: View>: NSViewRepresentable {
  let requestID: UUID
  let fullWindow: Bool
  let overlay: Overlay
  final class Anchor: NSView {
    var host: NSHostingView<AnyView>?
    private var token: PresentationToken?
    var requestID: UUID? { didSet {
      panel?.requestID = requestID
      (host as? ViewerHost)?.requestID = requestID
    } }
    private var panel: ViewerPanel?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      closeViewer()
      guard let window, let host else { return }
      if let viewer = host as? ViewerHost, let content = window.contentView {
        token = window.interaction.begin(viewer)
        viewer.requestID = requestID
        viewer.safeAreaRegions = []
        viewer.frame = content.bounds
        viewer.autoresizingMask = [.width, .height]
        content.addSubview(viewer, positioned: .above, relativeTo: nil)
        if let token { window.interaction.didPresent(token) }
        return
      }
      let panel = ViewerPanel(contentRect: window.contentLayoutRect, styleMask: [.borderless],
                              backing: .buffered, defer: false)
      panel.requestID = requestID
      panel.isReleasedWhenClosed = false
      panel.hidesOnDeactivate = false
      panel.hasShadow = false
      panel.isOpaque = false
      panel.backgroundColor = .clear
      token = window.interaction.begin(host)
      panel.contentView = host
      self.panel = panel
      fitParent()
      window.addChildWindow(panel, ordered: .above)
      panel.makeKeyAndOrderFront(nil)
      if let token { window.interaction.didPresent(token) }
      NotificationCenter.default.addObserver(self, selector: #selector(fitParent),
        name: NSWindow.didResizeNotification, object: window)
    }

    @objc private func fitParent() {
      guard let window else { return }
      panel?.setFrame(window.convertToScreen(window.contentLayoutRect), display: true)
    }

    func closeViewer() {
      if let viewer = host as? ViewerHost, let parent = viewer.window {
        if let token { parent.interaction.beginDismissal(token) }
        viewer.removeFromSuperview()
        if let token { parent.interaction.didDismiss(token) }
        token = nil
      }
      guard let panel else { return }
      NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
      let parent = panel.parent
      if let token { parent?.interaction.beginDismissal(token) }
      parent?.removeChildWindow(panel)
      panel.orderOut(nil)
      panel.contentView = nil
      self.panel = nil
      if parent?.childWindows?.contains(where: { $0 is ViewerPanel }) != true {
        parent?.makeKey()
      }
      if let token { parent?.interaction.didDismiss(token) }
      token = nil
    }
  }
  func makeNSView(context: Context) -> Anchor {
    let anchor = Anchor()
    let root = AnyView(overlay.haruTooltipHost())
    let host = fullWindow ? ViewerHost(rootView: root) : NSHostingView(rootView: root)
    host.sizingOptions = []
    anchor.requestID = requestID
    anchor.host = host
    return anchor
  }
  func updateNSView(_ view: Anchor, context: Context) {
    view.requestID = requestID
    view.host?.rootView = AnyView(overlay.haruTooltipHost())
  }
  static func dismantleNSView(_ view: Anchor, coordinator: ()) {
    view.closeViewer()
    view.host = nil
  }
}
#endif

extension View {
  @ViewBuilder func imagePresentation<Content: View>(
    _ request: Binding<ImageViewerRequest?>, fullWindow: Bool = false, @ViewBuilder content: @escaping (ImageViewerRequest) -> Content
  ) -> some View {
    #if os(macOS)
      background {
        if let image = request.wrappedValue {
          MediaOverlay(requestID: image.id, fullWindow: fullWindow, overlay: content(image)).frame(width: 0, height: 0)
        }
      }
    #else
      fullScreenCover(item: request) { image in
        content(image).presentationBackground(.clear)
      }.transaction(value: request.wrappedValue?.id) { transaction in
        transaction.disablesAnimations = true
      }
    #endif
  }
}
