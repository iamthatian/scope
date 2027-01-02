import ImageIO
import Foundation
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

@MainActor
struct ViewerActions {
  var copy: (() -> Void)?
  var crop: (() -> Void)?
  var link: (() -> Void)?
  var download: (() -> Void)?
  var previous: (() -> Void)?
  var next: (() -> Void)?
  var apply: ((Data, Int, Int) -> Void)?
  var close: () -> Void
}

final class ViewerHost: PlatformView {
  let request: ImageViewerRequest
  private let actions: ViewerActions
  private var cropping: Bool { actions.apply != nil }
  private var image: CGImage?
  private let photo = CALayer()
  private let cropMask = CAShapeLayer()
  private let outline = CAShapeLayer()
  private let grid = CAShapeLayer()
  private var buttons = [MediaButton]()
  private var zoomButton: MediaButton?
  private var saveButton: MediaButton?
  private var loading: Task<Void, Never>?
  private var confirmation: Task<Void, Never>?
  private var zoom: CGFloat = 1
  private var pan = CGPoint.zero
  private var start = CGPoint.zero
  private var initialPan = CGPoint.zero
  private var initialBox = CGRect.zero
  private var handle: (Int, Int)?
  private var fitted = CGRect.zero
  private var box = CGRect(x: 0, y: 0, width: 1, height: 1)
  private var aspect = CropAspect.free
  private var saving = false
  private var closing = false
  #if os(macOS)
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var backing: CALayer { layer! }
    private var reducedMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    private let status = NSTextField(labelWithString: "")
  #else
    private var backing: CALayer { layer }
    private var reducedMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    private let status = UILabel()
  #endif

  init(_ request: ImageViewerRequest, actions: ViewerActions) {
    self.request = request
    self.actions = actions
    super.init(frame: .zero)
    #if os(macOS)
      wantsLayer = true
      let paper = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
          ? NSColor(white: 0.105, alpha: 1) : NSColor(white: 0.975, alpha: 1)
      }
      backing.backgroundColor = paper.cgColor
      status.stringValue = String(localized: "Loading…")
      status.alignment = .center
    #else
      backgroundColor = .systemBackground
      accessibilityViewIsModal = true
      status.text = String(localized: "Loading…")
      status.textAlignment = .center
      let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
      let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
      double.numberOfTapsRequired = 2
      tap.require(toFail: double)
      let pan = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
      let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
      for gesture in [tap, double, pan, pinch] as [UIGestureRecognizer] {
        gesture.delegate = self
        addGestureRecognizer(gesture)
      }
    #endif
    backing.masksToBounds = true
    photo.minificationFilter = .trilinear
    photo.contentsGravity = .resizeAspect
    backing.addSublayer(photo)
    if cropping {
      cropMask.fillRule = .evenOdd
      cropMask.fillColor = PlatformColor.black.withAlphaComponent(0.58).cgColor
      grid.strokeColor = PlatformColor.white.withAlphaComponent(0.55).cgColor
      grid.fillColor = nil
      outline.fillColor = PlatformColor.white.cgColor
      outline.strokeColor = PlatformColor.white.cgColor
      [cropMask, grid, outline].forEach(backing.addSublayer)
    }
    addSubview(status)
    configureControls()
    let data = request.data
    loading = Task { [weak self] in
      let image = await Task.detached(priority: .userInitiated) { ImageTransform.fullImage(data) }.value
      guard let self, !Task.isCancelled else { return }
      guard let image else {
        #if os(macOS)
          self.status.stringValue = String(localized: "This image could not be read.")
        #else
          self.status.text = String(localized: "This image could not be read.")
        #endif
        return
      }
      self.status.isHidden = true
      self.image = image
      #if os(macOS)
        if [.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo) {
          let checks = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { _ in
            NSColor.labelColor.withAlphaComponent(0.055).setFill()
            NSRect(x: 0, y: 0, width: 5, height: 5).fill()
            NSRect(x: 5, y: 5, width: 5, height: 5).fill()
            return true
          }
          self.photo.backgroundColor = NSColor(patternImage: checks).cgColor
        }
      #endif
      self.photo.contents = image
      self.arrange()
      if !self.cropping { self.animate(opening: true) }
    }
  }
  required init?(coder: NSCoder) { nil }
  deinit { loading?.cancel(); confirmation?.cancel() }

  func confirm(_ text: String) {
    confirmation?.cancel()
    #if os(macOS)
      status.stringValue = text
      status.backgroundColor = .windowBackgroundColor
      status.drawsBackground = true
    #else
      status.text = text
      status.backgroundColor = .secondarySystemBackground
      UIAccessibility.post(notification: .announcement, argument: text)
    #endif
    status.isHidden = false
    confirmation = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(2)) } catch { return }
      self?.status.isHidden = true
    }
    arrange()
  }

  private func animate(opening: Bool) {
    guard !reducedMotion, image != nil, !photo.frame.isEmpty else {
      if !opening { actions.close() }
      return
    }
    let end = photo.frame
    let origin = request.origin ?? end.insetBy(dx: end.width * 0.02, dy: end.height * 0.02)
    let scale = max(0.001, min(origin.width / end.width, origin.height / end.height))
    let transform = CATransform3DScale(CATransform3DMakeTranslation(origin.midX - end.midX, origin.midY - end.midY, 0),
      scale, scale, 1)
    let animation = CABasicAnimation(keyPath: "transform")
    animation.fromValue = opening ? transform : CATransform3DIdentity
    animation.toValue = opening ? CATransform3DIdentity : transform
    animation.duration = opening ? 0.28 : 0.21
    animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    animation.fillMode = .forwards
    animation.isRemovedOnCompletion = opening
    CATransaction.begin()
    if !opening { CATransaction.setCompletionBlock { [weak self] in self?.actions.close() } }
    photo.add(animation, forKey: "lightbox")
    CATransaction.commit()
  }

  func dismiss() {
    guard !saving, !closing else { return }
    closing = true
    if cropping { actions.close() } else { animate(opening: false) }
  }

  @discardableResult private func add(_ label: String, _ icon: String? = nil,
    action: (() -> Void)?) -> MediaButton {
    let button = MediaButton()
    button.show(label, symbol: icon)
    button.performAction = action
    button.isEnabled = action != nil
    buttons.append(button)
    addSubview(button)
    return button
  }
  private func configureControls() {
    if cropping {
      let options = add("Crop options", "aspectratio") { [weak self] in self?.showOptions() }
      let names = CropAspect.allCases.map(\.rawValue) + ["Reset"]
      #if os(iOS)
        options.showsMenuAsPrimaryAction = true
        options.menu = UIMenu(children: names.enumerated().map { index, name in
          UIAction(title: name) { [weak self] _ in self?.choose(index) }
        })
      #else
        options.menu = menu(names)
      #endif
      add(String(localized: "Cancel")) { [weak self] in self?.dismiss() }
      saveButton = add(String(localized: "Save")) { [weak self] in self?.save() }
      saveButton?.isEnabled = false
      return
    }
    #if os(macOS)
      zoomButton = add("100%") { [weak self] in self?.showOptions() }
      zoomButton?.menu = menu(["Zoom in", "Zoom out", "50%", "75%", "100%", "125%", "150%", "200%", "400%"])
    #else
      add("Zoom out", "minus.magnifyingglass") { [weak self] in self?.adjust(-0.25) }
      zoomButton = add("100%") { [weak self] in self?.setZoom(1) }
      add("Zoom in", "plus.magnifyingglass") { [weak self] in self?.adjust(0.25) }
    #endif
    if let crop = actions.crop { add("Crop image", "crop", action: crop) }
    add("Copy image", "doc.on.doc", action: actions.copy)
    add("Copy image link", "link", action: actions.link)
    add("Download", "arrow.down.circle", action: actions.download)
    if actions.previous != nil || actions.next != nil {
      add("Previous image", "chevron.left", action: actions.previous)
      add("Next image", "chevron.right", action: actions.next)
    }
    add("Close", "xmark") { [weak self] in self?.dismiss() }
  }
  #if os(macOS)
    private func menu(_ titles: [String]) -> NSMenu {
      let menu = NSMenu()
      for (index, title) in titles.enumerated() {
        let item = NSMenuItem(title: title, action: #selector(chosen(_:)), keyEquivalent: "")
        item.tag = index
        item.target = self
        menu.addItem(item)
      }
      return menu
    }
    @objc private func chosen(_ item: NSMenuItem) { choose(item.tag) }
  #endif
  private func showOptions() {
    #if os(macOS)
      guard let button = buttons.first else { return }
      button.menu?.popUp(positioning: nil, at: CGPoint(x: 0, y: button.bounds.height), in: button)
    #endif
  }
  private func choose(_ index: Int) {
    if !cropping {
      if index < 2 { adjust(index == 0 ? 0.25 : -0.25) }
      else { setZoom([0.5, 0.75, 1, 1.25, 1.5, 2, 4][index - 2]) }
      return
    }
    if index == CropAspect.allCases.count {
      aspect = .free
      box = CGRect(x: 0, y: 0, width: 1, height: 1)
    } else {
      aspect = CropAspect.allCases[index]
      if let ratio = aspect.ratio, fitted.width > 0 {
        let r = ratio * fitted.height / fitted.width
        let width = min(box.width, r)
        let height = width / r
        box = CGRect(x: min(1 - width, max(0, box.midX - width / 2)),
          y: min(1 - height, max(0, box.midY - height / 2)), width: width, height: height)
      }
    }
    arrange()
  }
  private func save() {
    guard !saving, let image, saveButton?.isEnabled == true else { return }
    saving = true
    buttons.forEach { $0.isEnabled = false }
    let rect = box
    Task { [weak self] in
      let result = await Task.detached(priority: .userInitiated) { ImageTransform.crop(image, normalized: rect) }.value
      guard let self, self.window != nil else { return }
      self.saving = false
      self.buttons.forEach { $0.isEnabled = true }
      if let (data, width, height) = result { self.actions.apply?(data, width, height) }
    }
  }
  private func setZoom(_ scale: CGFloat) { zoom = min(4, max(0.25, scale)); arrange() }
  private func adjust(_ delta: CGFloat) { setZoom(zoom + delta) }

  private var cropRect: CGRect {
    CGRect(x: fitted.minX + box.minX * fitted.width, y: fitted.minY + box.minY * fitted.height,
      width: box.width * fitted.width, height: box.height * fitted.height)
  }

  private func arrange() {
    guard !bounds.isEmpty else { return }
    #if os(macOS)
      let top: CGFloat = 8
      let leading: CGFloat = cropping ? 12 : 88
      let size: CGFloat = 36
      let leftCount = 1
    #else
      let top = safeAreaInsets.top + 8
      let leading = safeAreaInsets.left + 8
      let size: CGFloat = 44
      let leftCount = cropping ? 1 : 3
    #endif
    let width = bounds.width
    let step = min(size, max(25, (width - 16) / CGFloat(buttons.count - leftCount)))
    let wraps = !cropping && width < leading + CGFloat(buttons.count) * size + 50
    var left = leading
    var right = width - 8
    for (index, button) in buttons.enumerated().reversed() where index >= leftCount {
      let w = cropping ? 78 : step
      right -= w
      button.frame = CGRect(x: right, y: top, width: w, height: size)
    }
    for button in buttons.prefix(leftCount) {
      let w = button === zoomButton ? 64 : size
      button.frame = CGRect(x: left, y: top + (wraps ? size : 0), width: w, height: size)
      left += w
    }
    let messageWidth = min(210, max(1, width - 20))
    status.frame = CGRect(x: (width - messageWidth) / 2, y: image == nil ? bounds.midY - 20 : bounds.maxY - 74,
      width: messageWidth, height: 34)
    guard let image else { return }
    let height = bounds.height
    let topInset = top + size * (wraps ? 2 : 1)
    let w = CGFloat(image.width), h = CGFloat(image.height)
    #if os(macOS)
      let fit = cropping ? min((width - 48) / w, (height - topInset - 48) / h)
        : min(1, width * 0.88 / w, min(height * 0.76, height - 116) / h)
    #else
      let fit = min((width - 48) / w, (height - topInset - safeAreaInsets.bottom - 48) / h)
    #endif
    let scale = max(0.001, fit) * zoom
    let overflowX = max(0, (w * scale - width) / 2)
    let overflowY = max(0, (h * scale - height) / 2)
    pan.x = min(overflowX, max(-overflowX, pan.x))
    pan.y = min(overflowY, max(-overflowY, pan.y))
    let centerY = cropping || wraps ? (height + topInset) / 2 : bounds.midY
    fitted = CGRect(x: bounds.midX - w * scale / 2 + pan.x, y: centerY - h * scale / 2 + pan.y,
      width: w * scale, height: h * scale)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    photo.frame = fitted
    if cropping { drawCrop() }
    CATransaction.commit()
    zoomButton?.show("\(Int((zoom * 100).rounded()))%")
  }

  private func drawCrop() {
    let rect = cropRect
    let shade = CGMutablePath()
    shade.addRect(fitted)
    shade.addRect(rect)
    cropMask.path = shade
    let lines = CGMutablePath()
    lines.addRect(rect)
    for i in 1...2 {
      let x = rect.minX + rect.width * CGFloat(i) / 3
      let y = rect.minY + rect.height * CGFloat(i) / 3
      lines.move(to: CGPoint(x: x, y: rect.minY)); lines.addLine(to: CGPoint(x: x, y: rect.maxY))
      lines.move(to: CGPoint(x: rect.minX, y: y)); lines.addLine(to: CGPoint(x: rect.maxX, y: y))
    }
    grid.path = lines
    let points = CGMutablePath()
    for x in [rect.minX, rect.midX, rect.maxX] {
      for y in [rect.minY, rect.midY, rect.maxY] where x != rect.midX || y != rect.midY {
        points.addEllipse(in: CGRect(x: x - 5, y: y - 5, width: 10, height: 10))
      }
    }
    outline.path = points
    saveButton?.isEnabled = !saving && box != CGRect(x: 0, y: 0, width: 1, height: 1)
  }

  private func begin(_ point: CGPoint) {
    start = point
    initialPan = pan
    initialBox = box
    let rect = cropRect
    func edge(_ value: CGFloat, _ min: CGFloat, _ max: CGFloat) -> Int {
      abs(value - min) < 16 ? -1 : abs(value - max) < 16 ? 1 : 0
    }
    handle = rect.insetBy(dx: -16, dy: -16).contains(point)
      ? (edge(point.x, rect.minX, rect.maxX), edge(point.y, rect.minY, rect.maxY)) : nil
  }

  private func drag(_ point: CGPoint) {
    guard !saving, !fitted.isEmpty else { return }
    let dx = point.x - start.x, dy = point.y - start.y
    if !cropping {
      pan = CGPoint(x: initialPan.x + dx, y: initialPan.y + dy)
    } else if let (x, y) = handle {
      let a = initialBox
      let u = dx / fitted.width, v = dy / fitted.height
      if x == 0 && y == 0 {
        box.origin = CGPoint(x: min(1 - a.width, max(0, a.minX + u)), y: min(1 - a.height, max(0, a.minY + v)))
      } else {
        let maxW = x < 0 ? a.maxX : 1 - a.minX
        let maxH = y < 0 ? a.maxY : 1 - a.minY
        var w = min(maxW, max(0.08, a.width + CGFloat(x) * u))
        var h = min(maxH, max(0.08, a.height + CGFloat(y) * v))
        if let ratio = aspect.ratio {
          let r = ratio * fitted.height / fitted.width
          w = min(maxW, maxH * r, x == 0 ? h * r : w)
          h = w / r
        }
        box = CGRect(x: x < 0 ? a.maxX - w : a.minX, y: y < 0 ? a.maxY - h : a.minY, width: w, height: h)
      }
    }
    arrange()
  }
  #if os(macOS)
    override func layout() { super.layout(); arrange() }
    override func mouseDown(with event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      if !cropping {
        if !fitted.contains(point) { dismiss(); return }
        if event.clickCount == 2 { setZoom(zoom == 1 ? 2 : 1) }
      }
      begin(point)
    }
    override func mouseDragged(with event: NSEvent) { drag(convert(event.locationInWindow, from: nil)) }
    override func magnify(with event: NSEvent) {
      if !cropping { setZoom(zoom * (1 + event.magnification)) }
    }
    override func keyDown(with event: NSEvent) { if !handleKey(event) { super.keyDown(with: event) } }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { handleKey(event) || super.performKeyEquivalent(with: event) }
    private func handleKey(_ event: NSEvent) -> Bool {
      guard event.type == .keyDown else { return false }
      if cropping {
        if event.keyCode == 36 { save(); return true }
        return false
      }
      guard window?.interaction.permits(.keyboardCommand, self) == true else { return false }
      let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
      guard (flags.isEmpty && [53, 123, 124].contains(event.keyCode)) ||
        (flags.subtracting(.shift) == .command && [8, 24, 27, 29].contains(event.keyCode)) else { return false }
      if window?.interaction.consumeEscape(event) == true { return true }
      switch event.keyCode {
      case 53: dismiss()
      case 123: actions.previous?()
      case 124: actions.next?()
      case 8: actions.copy?()
      case 24: adjust(0.25)
      case 27: adjust(-0.25)
      case 29: setZoom(1)
      default: break
      }
      return true
    }
  #else
    override func layoutSubviews() { super.layoutSubviews(); arrange() }
    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
      if !cropping && !fitted.contains(gesture.location(in: self)) { dismiss() }
    }
    @objc private func doubleTapped(_ gesture: UITapGestureRecognizer) {
      if !cropping { setZoom(zoom == 1 ? 2 : 1) }
    }
    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
      if !cropping { setZoom(zoom * gesture.scale); gesture.scale = 1 }
    }
    @objc private func dragged(_ gesture: UIPanGestureRecognizer) {
      let point = gesture.location(in: self)
      if gesture.state == .began { begin(point) }
      else { drag(point) }
    }
    override func accessibilityPerformEscape() -> Bool { dismiss(); return true }
    override var canBecomeFirstResponder: Bool { true }
    override var keyCommands: [UIKeyCommand]? {
      func command(_ input: String, _ flags: UIKeyModifierFlags = []) -> UIKeyCommand {
        let command = UIKeyCommand(input: input, modifierFlags: flags, action: #selector(keyPressed(_:)))
        command.wantsPriorityOverSystemBehavior = true
        return command
      }
      var result = [command(UIKeyCommand.inputEscape)]
      if cropping { result.append(command("\r")) }
      else {
        result.append(command("c", .command))
        result.append(command("=", .command))
        result.append(command("-", .command))
        result.append(command("0", .command))
        if actions.previous != nil { result.append(command(UIKeyCommand.inputLeftArrow)) }
        if actions.next != nil { result.append(command(UIKeyCommand.inputRightArrow)) }
      }
      return result
    }
    @objc private func keyPressed(_ command: UIKeyCommand) {
      switch command.input {
      case UIKeyCommand.inputEscape: dismiss()
      case UIKeyCommand.inputLeftArrow: actions.previous?()
      case UIKeyCommand.inputRightArrow: actions.next?()
      case "\r": save()
      case "c": actions.copy?()
      case "=": adjust(0.25)
      case "-": adjust(-0.25)
      case "0": setZoom(1)
      default: break
      }
    }
  #endif
}

#if os(iOS)
extension ViewerHost: UIGestureRecognizerDelegate {
  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    touch.view === self
  }
  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
    gestureRecognizer is UIPinchGestureRecognizer || otherGestureRecognizer is UIPinchGestureRecognizer
  }
}
#else
final class ViewerPanel: NSPanel {
  var cancel: (() -> Void)?
  override var canBecomeKey: Bool { true }
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == 53, !interaction.nativeTracking {
      if event.isARepeat { return }
      if (firstResponder as? NSTextView)?.hasMarkedText() == true { super.sendEvent(event); return }
      cancel?()
      return
    }
    super.sendEvent(event)
  }
}
#endif

@MainActor final class ImagePresentation: NSObject {
  private var content: PlatformView?
  func confirm(_ text: String) { (content as? ViewerHost)?.confirm(text) }

  #if os(macOS)
    private var panel: ViewerPanel?
    private var token: PresentationToken?
    private weak var parent: NSWindow?

    func show(_ request: ImageViewerRequest, actions: ViewerActions, in window: NSWindow) {
      close()
      guard let root = window.contentView else { return }
      let view: NSView
      #if TASKS
        if let board = request.board, let apply = actions.apply {
          view = PencilSheet(board: board, save: { apply($0, 1280, 720) }, cancel: actions.close)
        } else { view = ViewerHost(request, actions: actions) }
      #else
        view = ViewerHost(request, actions: actions)
      #endif
      parent = window
      content = view
      token = window.interaction.begin(view)
      if actions.apply == nil {
        view.frame = root.bounds
        view.autoresizingMask = [.width, .height]
        root.addSubview(view, positioned: .above, relativeTo: nil)
      } else {
        let panel = ViewerPanel(contentRect: window.contentLayoutRect, styleMask: [.borderless],
          backing: .buffered, defer: false)
        panel.cancel = { [weak view] in
          if let viewer = view as? ViewerHost { viewer.dismiss() } else { actions.close() }
        }
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.hasShadow = false
        panel.contentView = view
        self.panel = panel
        fitParent()
        window.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view)
        NotificationCenter.default.addObserver(self, selector: #selector(fitParent),
          name: NSWindow.didResizeNotification, object: window)
      }
      if let token { window.interaction.didPresent(token) }
    }
    @objc private func fitParent() {
      guard let parent else { return }
      panel?.setFrame(parent.convertToScreen(parent.contentLayoutRect), display: true)
    }
  #else
    private weak var previousFocus: UIView?
    private func focused(in view: UIView) -> UIView? {
      if view.isFirstResponder { return view }
      for child in view.subviews {
        if let current = focused(in: child) { return current }
      }
      return nil
    }
    func show(_ request: ImageViewerRequest, actions: ViewerActions, in window: UIWindow) {
      close()
      let view = ViewerHost(request, actions: actions)
      view.frame = window.bounds
      view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      previousFocus = focused(in: window)
      window.addSubview(view)
      view.becomeFirstResponder()
      content = view
      UIAccessibility.post(notification: .screenChanged, argument: view)
    }
  #endif

  func close() {
    guard let content else { return }
    #if os(macOS)
      if let token { parent?.interaction.beginDismissal(token) }
      if let panel {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResizeNotification, object: nil)
        parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        panel.contentView = nil
        self.panel = nil
        parent?.makeKey()
      } else { content.removeFromSuperview() }
      if let token { parent?.interaction.didDismiss(token) }
      token = nil
      parent = nil
    #else
      let restore = content.isFirstResponder
      content.removeFromSuperview()
      if restore && previousFocus?.window != nil { previousFocus?.becomeFirstResponder() }
      previousFocus = nil
      UIAccessibility.post(notification: .screenChanged, argument: nil)
    #endif
    self.content = nil
  }
}
