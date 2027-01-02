#if TASKS
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Keep the lift in window coordinates. Native drag images are composited by
// the system and can retain the source width and opacity across containers.
@MainActor final class DragCard: ObservableObject {
  static let shared = DragCard()
  weak var canvas: MarkerView?
  private(set) var sourceSize = CGSize.zero
  #if os(macOS)
  private final class Face: NSView {
    private let imageView = NSImageView()
    private let radius: CGFloat
    var image: NSImage? { imageView.image }

    init(image: NSImage, radius: CGFloat, background: CGColor, shadow: Bool) {
      self.radius = radius
      super.init(frame: .zero)
      wantsLayer = true
      layer?.backgroundColor = background
      layer?.cornerRadius = radius
      layer?.cornerCurve = .continuous
      layer?.shadowColor = NSColor.black.cgColor
      layer?.shadowOpacity = shadow ? 0.18 : 0
      layer?.shadowRadius = 4
      imageView.image = image
      imageView.imageScaling = .scaleAxesIndependently
      imageView.wantsLayer = true
      imageView.layer?.cornerRadius = radius
      imageView.layer?.cornerCurve = .continuous
      imageView.layer?.masksToBounds = true
      addSubview(imageView)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
      super.layout()
      imageView.frame = bounds
      layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: radius,
        cornerHeight: radius, transform: nil)
    }
  }
  private var faceBackground: CGColor?
  private var content: Face?
  #else
  private final class Face: UIView {
    private let imageView = UIImageView()
    private let radius: CGFloat
    var image: UIImage? { imageView.image }

    init(image: UIImage, radius: CGFloat, background: UIColor) {
      self.radius = radius
      super.init(frame: .zero)
      isUserInteractionEnabled = false
      layer.cornerRadius = radius
      layer.cornerCurve = .continuous
      layer.shadowColor = UIColor.black.cgColor
      layer.shadowOpacity = 0.18
      layer.shadowRadius = 4
      layer.shadowOffset = CGSize(width: 0, height: 2)
      imageView.image = image
      imageView.contentMode = .scaleToFill
      imageView.backgroundColor = background
      imageView.layer.cornerRadius = radius
      imageView.layer.cornerCurve = .continuous
      imageView.layer.masksToBounds = true
      imageView.isUserInteractionEnabled = false
      addSubview(imageView)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
    override func layoutSubviews() {
      super.layoutSubviews()
      imageView.frame = bounds
      layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: radius).cgPath
    }
  }
  private var faceBackground: UIColor = .systemBackground
  private var content: Face?
  #endif
  private var grab = CGPoint(x: 0.5, y: 0.5)
  var cornerRadius: CGFloat = 6
  private(set) var frame: CGRect? {
    didSet { updateInlineContent() }
  }
  var inHours = false {
    didSet {
      if inHours {
        #if os(macOS)
        hideOverflow()
        #endif
        if frame != nil { frame = nil }
      }
    }
  }

  private var sessionToken: UInt64?
  private var sourceFrame: CGRect?
  private var sourceIDs = Set<String>()
  #if os(macOS)
  private(set) var overflow: NSPanel?
  private var pendingLanding: CGRect?

  func prepareLanding(screen: CGRect) -> Bool {
    guard isLifting, !screen.isEmpty, let canvas, let window = canvas.window else { return false }
    pendingLanding = canvas.convert(window.convertFromScreen(screen), from: nil)
    return true
  }
  #endif
  private var flight: UUID?
  var isLifting: Bool { content != nil && !settling }
  var settling: Bool { flight != nil }

  func begin(source: MarkerView, canvas: MarkerView) {
    let size = source.bounds.size
    guard size.width > 0, size.height > 0 else { return }
    Regions.shared.leave()
    reset()
    self.canvas = canvas
    grab = CGPoint(x: 0.5, y: 0.5)
    sourceSize = size
    cornerRadius = 6
    inHours = false
    #if os(macOS)
    let appearance = source.effectiveAppearance
    guard let image = NativeDragPreview.snapshot(of: source, padding: 0,
      cornerRadius: cornerRadius, shadow: false, appearance: appearance) else { return }
    var background = CGColor(gray: 1, alpha: 1)
    appearance.performAsCurrentDrawingAppearance {
      background = NSColor.windowBackgroundColor.cgColor
    }
    faceBackground = background
    let content = Face(image: image, radius: cornerRadius, background: background, shadow: true)
    #else
    let image = UIGraphicsImageRenderer(size: size).image { ctx in
      source.layer.render(in: ctx.cgContext)
    }
    let content = Face(image: image, radius: cornerRadius, background: faceBackground)
    #endif
    content.isHidden = true
    canvas.addSubview(content)
    self.content = content
  }

  private func place(_ view: Face, at rect: CGRect) {
    #if os(macOS)
    // Translate at the layer level while the size is stable. Only a container
    // width change needs a full frame update (and new image scaling).
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if abs(view.frame.width - rect.width) < 0.01,
      abs(view.frame.height - rect.height) < 0.01 {
      view.setFrameOrigin(rect.origin)
    } else {
      view.frame = rect
      view.layoutSubtreeIfNeeded()
    }
    CATransaction.commit()
    #else
    if abs(view.frame.width - rect.width) < 0.01,
      abs(view.frame.height - rect.height) < 0.01 {
      view.center = CGPoint(x: rect.midX, y: rect.midY)
    } else {
      view.frame = rect
      view.layoutIfNeeded()
    }
    #endif
  }

  private func updateInlineContent() {
    guard let content else { return }
    #if os(macOS)
    if overflow != nil {
      content.isHidden = true
      return
    }
    #endif
    content.isHidden = frame == nil
    if let frame, !settling { place(content, at: frame) }
  }

  // Capture before the first layout pass can collapse the native source.
  func capture(_ rect: CGRect, in host: MarkerView, at pointer: CGPoint) {
    guard isLifting, let canvas, host.window === canvas.window else { return }
    sessionToken = DragSessionCoordinator.shared.session
    let source = host.convert(rect, to: canvas)
    guard !source.isEmpty else { return }
    let point = host.convert(pointer, to: canvas)
    grab.x = min(1, max(0, (point.x - source.minX) / source.width))
    grab.y = min(1, max(0, (point.y - source.minY) / source.height))
    sourceFrame = source
    sourceIDs = Regions.shared.dragIDs
  }

  // A destination outside this surface can finish the coordinator first.
  // Only release the card captured by this native session.
  func endSession(_ token: UInt64, committed: Bool) {
    guard sessionToken == token, isLifting else { return }
    #if os(macOS)
    if committed, let pendingLanding { settle(at: pendingLanding, ids: sourceIDs) }
    #endif
    end(committed: committed)
  }

  func end(committed: Bool) {
    if !committed, !settling, let sourceFrame, frame != nil {
      LandingVisibility.shared.returning = sourceIDs
      settle(at: sourceFrame, ids: sourceIDs)
    }
    finish()
  }

  // The native session ends before the floating row reaches its slot.
  func settle(at target: CGRect, ids: Set<String>) {
    guard frame != nil, !inHours, !target.isEmpty else { return }
    #if os(macOS)
    guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    #else
    guard !UIAccessibility.isReduceMotionEnabled else { return }
    #endif
    let token = UUID()
    flight = token
    LandingVisibility.shared.ids = ids
    #if os(macOS)
    if let overflow, let destination = screenFrame(for: target) {
      frame = target
      NSAnimationContext.runAnimationGroup { context in
        context.duration = DragDropTuning.settlementDuration
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        overflow.animator().setFrame(destination, display: true)
      } completionHandler: {
        Task { @MainActor in
          if self.flight == token { self.reset() }
        }
      }
      return
    }
    #endif
    frame = target
    #if os(macOS)
    NSAnimationContext.runAnimationGroup { context in
      context.duration = DragDropTuning.settlementDuration
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      content?.animator().frame = target
    } completionHandler: {
      Task { @MainActor in if self.flight == token { self.reset() } }
    }
    #else
    UIView.animate(withDuration: DragDropTuning.settlementDuration, delay: 0, options: .curveEaseOut) {
      self.content?.frame = target
    } completion: { _ in
      if self.flight == token { self.reset() }
    }
    #endif
  }

  func finish() {
    if !settling { reset() }
  }

  func reset() {
    flight = nil
    sessionToken = nil
    sourceFrame = nil
    sourceIDs = []
    #if os(macOS)
    pendingLanding = nil
    hideOverflow()
    #endif
    LandingVisibility.shared.clear()
    frame = nil
    content?.removeFromSuperview()
    content = nil
    inHours = false
  }

  #if os(macOS)
  // The canvas is clipped by its window. Use a mouse-transparent
  // panel just large enough for the card and shadow when crossing that edge.
  private func screenFrame(for rect: CGRect) -> CGRect? {
    guard let canvas, let window = canvas.window else { return nil }
    return window.convertToScreen(canvas.convert(rect.insetBy(dx: -12, dy: -12), to: nil))
  }

  private func hideOverflow() {
    overflow?.orderOut(nil)
    overflow = nil
  }

  private func showOverflow(_ rect: CGRect) {
    guard let screen = screenFrame(for: rect), let content, let image = content.image else { return }
    if let overflow {
      overflow.setFrame(screen, display: true)
      return
    }
    let panel = NSPanel(contentRect: screen, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.ignoresMouseEvents = true
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .floating
    panel.isExcludedFromWindowsMenu = true
    panel.hidesOnDeactivate = false
    let host = NSView(frame: CGRect(origin: .zero, size: screen.size))
    let background = faceBackground ?? NSColor.windowBackgroundColor.cgColor
    let face = Face(image: image, radius: cornerRadius, background: background, shadow: true)
    face.frame = host.bounds.insetBy(dx: 12, dy: 12)
    face.autoresizingMask = [.width, .height]
    host.addSubview(face)
    panel.contentView = host
    panel.setFrame(screen, display: true)
    overflow = panel
    panel.orderFront(nil)
  }

  func move(screen: CGPoint) {
    guard let window = canvas?.window else { return }
    move(windowPoint: window.convertPoint(fromScreen: screen))
  }
  #endif

  func move(windowPoint: CGPoint) {
    guard !settling, content != nil, !inHours, let canvas, canvas.window != nil else { return }
    let point = canvas.convert(windowPoint, from: nil)
    let container = Regions.shared.current?.bounds.width ?? sourceSize.width
    let width = sourceSize.width > container ? max(1, container - 12) : sourceSize.width
    let height = sourceSize.height
    guard width > 0, height > 0 else { return }
    let next = CGRect(x: point.x - width * grab.x, y: point.y - height * grab.y,
                      width: width, height: height)
    #if os(macOS)
    if canvas.bounds.contains(next) { hideOverflow() }
    else { showOverflow(next) }
    #endif
    if next != frame {
      frame = next
    } else {
      updateInlineContent()
    }
  }
}

// Displace only the visuals. The native targets keep their original frames
// so crossing a row boundary cannot change the hit result under the pointer.
@MainActor final class SavedMove: ObservableObject {
  @Published private(set) var source: String?
  @Published private(set) var target: String?
  private var positions = [String: Int]()
  var widths: [String: CGFloat] = [:]

  func displacement(_ id: String) -> CGFloat {
    guard let source, let width = widths[source] else { return 0 }
    return CGFloat(shift(id)) * (width + 4)
  }

  func begin(_ id: String, order: [String]) {
    Regions.shared.savedMove?.end()
    positions = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
    guard positions[id] != nil else { return }
    Regions.shared.savedMove = self
    source = id
  }

  func hover(_ id: String, over: Bool) {
    guard source != nil else { return }
    if over { target = id }
    else if target == id { target = nil }
  }

  func end() {
    guard Regions.shared.savedMove === self else { return }
    Regions.shared.savedMove = nil
    source = nil
    target = nil
    positions.removeAll()
    Regions.shared.leave()
  }

  func shift(_ id: String) -> Int {
    guard let source, let target, let source = positions[source],
      let target = positions[target], let index = positions[id] else { return 0 }
    if source < index && index <= target { return -1 }
    if target <= index && index < source { return 1 }
    return 0
  }
}

// Only invalidate rows at release and completion, never for pointer updates.
@MainActor final class LandingVisibility: ObservableObject {
  static let shared = LandingVisibility()
  @Published var ids: Set<String> = []
  @Published var returning: Set<String> = []
  func clear() {
    if !ids.isEmpty { ids = [] }
    if !returning.isEmpty { returning = [] }
  }
}

#endif
