import ImageIO
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

struct ImageViewerRequest: Identifiable {
  let id = UUID()
  let recordID: String?
  let rowID: UUID
  let key: String
  let name: String
  let data: Data
}

enum ImageTransform {
  /// Decodes full-resolution orientation-corrected CGImage (EXIF orientation applied).
  static func fullImage(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    let w = props?[kCGImagePropertyPixelWidth] as? Int ?? 4096
    let h = props?[kCGImagePropertyPixelHeight] as? Int ?? 4096
    let maxDim = max(w, h)
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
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
  let onDownload: () -> Void
  let onClose: () -> Void
  @State private var image: CGImage?
  @State private var initialZoom: CGFloat?
  @State private var zoom: CGFloat = 1.0
  @State private var copied = false

  var body: some View {
    ZStack {
      HaruColors.mediaBackdrop.ignoresSafeArea()
        .onTapGesture { onClose() }

      if let image {
        GeometryReader { geo in
          let fit = min((geo.size.width - 48) / CGFloat(image.width),
                        (geo.size.height - 112) / CGFloat(image.height))
          let scale = max(0.001, fit * zoom)
          ScrollView([.horizontal, .vertical]) {
            Image(decorative: image, scale: 1)
              .resizable()
              .frame(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
              .background {
                Canvas { context, size in
                  for y in 0...Int(size.height / 10) {
                    for x in stride(from: y % 2, through: Int(size.width / 10), by: 2) {
                      context.fill(Path(CGRect(x: x * 10, y: y * 10, width: 10, height: 10)),
                        with: .color(.white.opacity(0.07)))
                    }
                  }
                }
              }
              .clipped()
              .onTapGesture(count: 2) { zoom = zoom == 1 ? 2 : 1 }
              .padding(24)
          }
          .defaultScrollAnchor(.center)
          .simultaneousGesture(MagnifyGesture()
            .onChanged { value in zoom = min(4, max(0.25, (initialZoom ?? zoom) * value.magnification))
              if initialZoom == nil { initialZoom = zoom / value.magnification }
            }.onEnded { _ in initialZoom = nil })
        }
      } else {
        ProgressView().controlSize(.large).tint(HaruColors.onDarkSurface)
      }

      // Top bar
      VStack {
        HStack(spacing: 10) {
          Text(request.name)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(HaruColors.onDarkSurfaceMuted)
            .lineLimit(1)
          Spacer()
          HStack(spacing: 2) {
            barButton("minus.magnifyingglass", help: "Zoom out") {
              zoom = max(0.5, zoom - 0.25)
            }
            Text("\(Int((zoom * 100).rounded()))%")
              .font(.caption.monospacedDigit())
              .foregroundStyle(HaruColors.onDarkSurfaceMuted)
              .frame(width: 44)
            barButton("plus.magnifyingglass", help: "Zoom in") {
              zoom = min(4.0, zoom + 0.25)
            }
          }
          .padding(.horizontal, 6).padding(.vertical, 3)
          .background(HaruColors.darkSurfaceControl, in: Capsule())

          HStack(spacing: 2) {
            barButton("doc.on.doc", help: "Copy image") {
              onCopy()
              withAnimation(.easeInOut(duration: 0.15)) { copied = true }
              Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(1300))
                withAnimation(.easeInOut(duration: 0.2)) { copied = false }
              }
            }
            if let onCrop {
              barButton("crop", help: "Crop image") { onCrop() }
            }
            barButton("arrow.down.circle", help: "Download") { onDownload() }
            barButton("xmark", help: "Close") { onClose() }
              .keyboardShortcut(.escape, modifiers: [])
          }
          .padding(.horizontal, 6).padding(.vertical, 3)
          .background(HaruColors.darkSurfaceControl, in: Capsule())
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        Spacer()
      }

      if copied {
        VStack {
          Spacer()
          HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(HaruColors.onDarkSurfaceSecondary)
            Text("Copied").font(.callout.weight(.medium))
              .foregroundStyle(HaruColors.onDarkSurface)
          }
          .padding(.horizontal, 14).padding(.vertical, 8)
          .background(HaruColors.mediaToastSurface, in: Capsule())
          .overlay(Capsule().stroke(HaruColors.onDarkSurfaceSecondary.opacity(0.2), lineWidth: 0.5))
          .padding(.bottom, 24)
        }
        .transition(.opacity.combined(with: .scale(scale: 0.94)))
      }
    }
    #if os(macOS)
      .frame(minWidth: 760, idealWidth: 920, minHeight: 540, idealHeight: 680)
    #endif
    .task(id: request.id) {
      let data = request.data
      let decoded = await Task.detached(priority: .userInitiated) {
        ImageTransform.fullImage(data)
      }.value
      if !Task.isCancelled { image = decoded }
    }
  }

  private func barButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(HaruColors.onDarkSurfaceSecondary)
        .frame(width: 28, height: 26)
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
  @State private var dragStart: CGRect?
  @State private var aspect: CropAspect = .free

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Crop Image").font(.headline)
        Spacer()
        HaruSegmentedControl(
          segments: CropAspect.allCases.map { .init($0, title: $0.rawValue) },
          selection: $aspect,
          expand: true
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Aspect")
        .labelsHidden()
        .frame(maxWidth: 240)
        .onChange(of: aspect) { applyAspect() }
        HaruButton("Reset") {
          aspect = .free
          normRect = CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        .buttonStyle(.bordered)
      }
      .padding(.horizontal, 18).padding(.vertical, 12)

      ZStack {
        HaruColors.mediaBackdrop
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
                .fill(HaruColors.mediaCropBackdrop)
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
                  .fill(HaruColors.onDarkSurface.opacity(0.001))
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
                .stroke(HaruColors.mediaGuide, lineWidth: 0.75)
                Rectangle()
                  .stroke(HaruColors.onDarkSurface, lineWidth: 1.5)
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
        } else {
          ProgressView().controlSize(.large).tint(HaruColors.onDarkSurface)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      HStack {
        if let image {
          let w = Int((normRect.width * CGFloat(image.width)).rounded())
          let h = Int((normRect.height * CGFloat(image.height)).rounded())
          Text("\(w) × \(h) px").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        Spacer()
        if saving { ProgressView().controlSize(.small) }
        HaruButton("Cancel") { onCancel() }.keyboardShortcut(.escape, modifiers: []).disabled(saving)
        HaruButton("Apply Crop") {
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
        .buttonStyle(.borderedProminent)
        .disabled(image == nil || saving || normRect == CGRect(x: 0, y: 0, width: 1, height: 1))
      }
      .padding(.horizontal, 18).padding(.vertical, 12)
    }
    #if os(macOS)
      .frame(minWidth: 680, idealWidth: 780, minHeight: 520, idealHeight: 600)
    #endif
    .task(id: request.id) {
      let data = request.data
      let decoded = await Task.detached(priority: .userInitiated) {
        ImageTransform.fullImage(data)
      }.value
      if !Task.isCancelled { image = decoded }
    }
  }

  private func cornerHandle(at point: CGPoint, fitted: CGSize, left: Bool?, top: Bool?) -> some View {
    Circle()
      .fill(HaruColors.onDarkSurface)
      .frame(width: 14, height: 14)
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
/// Present above the entire originating window, including nested editors and inspectors.
private final class ViewerPanel: NSPanel {
  override var canBecomeKey: Bool { true }
}

private struct MediaOverlay<Overlay: View>: NSViewRepresentable {
  let overlay: Overlay
  final class Anchor: NSView {
    var host: NSHostingView<AnyView>?
    private var panel: ViewerPanel?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      closeViewer()
      guard let window, let host else { return }
      let panel = ViewerPanel(contentRect: window.contentLayoutRect, styleMask: [.borderless],
                              backing: .buffered, defer: false)
      panel.isReleasedWhenClosed = false
      panel.hidesOnDeactivate = false
      panel.hasShadow = false
      panel.contentView = host
      self.panel = panel
      fitParent()
      window.addChildWindow(panel, ordered: .above)
      panel.makeKeyAndOrderFront(nil)
      NotificationCenter.default.addObserver(self, selector: #selector(fitParent),
        name: NSWindow.didResizeNotification, object: window)
    }

    @objc private func fitParent() {
      guard let window else { return }
      panel?.setFrame(window.convertToScreen(window.contentLayoutRect), display: true)
    }

    func closeViewer() {
      guard let panel else { return }
      NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
      let parent = panel.parent
      parent?.removeChildWindow(panel)
      panel.orderOut(nil)
      panel.contentView = nil
      self.panel = nil
      if parent?.childWindows?.contains(where: { $0 is ViewerPanel }) != true {
        parent?.makeKey()
      }
    }
  }
  func makeNSView(context: Context) -> Anchor {
    let anchor = Anchor()
    let host = NSHostingView(rootView: AnyView(overlay.haruTooltipHost()))
    host.sizingOptions = []
    anchor.host = host
    return anchor
  }
  func updateNSView(_ view: Anchor, context: Context) {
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
    _ request: Binding<ImageViewerRequest?>, @ViewBuilder content: @escaping (ImageViewerRequest) -> Content
  ) -> some View {
    #if os(macOS)
      background {
        if let image = request.wrappedValue {
          MediaOverlay(overlay: content(image).background(HaruColors.mediaBackdrop)
            .onExitCommand { request.wrappedValue = nil }).frame(width: 0, height: 0)
        }
      }
    #else
      fullScreenCover(item: request, content: content)
    #endif
  }
}
