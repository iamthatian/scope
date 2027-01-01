#if TASKS || JOURNAL || NOTES
import SwiftUI

// A document grows with its contents. The timeline has a virtual extent and
// mounts only the visible slice, so its backing layer stays viewport-sized.
@MainActor
final class ScheduleScrollProxy {
  var move: ((CGPoint) -> Void)?
}

struct TimelineExtent {
  let size: CGSize
  let slice: CGRect
  let proxy: ScheduleScrollProxy
  let dragging: Bool
  var zoom: ((CGFloat, Bool) -> Void)? = nil
  let changed: (CGPoint) -> Void
}

struct TaskViewport<Content: View> {
  var timeline: TimelineExtent? = nil
  #if os(macOS)
  var documentOrigin: CGFloat? = nil
  #endif
  @ViewBuilder var content: () -> Content
}

#if os(macOS)
import AppKit
@MainActor final class TaskViewportPosition {
  var offset = CGPoint.zero
}
extension EnvironmentValues {
  @Entry var taskViewportPosition: TaskViewportPosition? = nil
}
extension CALayer {
  static func sidebarTranslation(from start: CGFloat, to end: CGFloat) -> CABasicAnimation {
    let slide = CABasicAnimation(keyPath: "transform.translation.x")
    slide.fromValue = start
    slide.toValue = end
    slide.duration = 0.18
    slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.72, 0.22, 1)
    return slide
  }

  func slideFromPreviousOrigin(_ delta: CGFloat) {
    let start = delta + (presentation()?.transform.m41 ?? 0)
    add(Self.sidebarTranslation(from: start, to: 0), forKey: "documentSlide")
  }
}

private final class FlippedDocument: NSView {
  override var isFlipped: Bool { true }
}

extension TaskViewport: NSViewControllerRepresentable {
  func makeNSViewController(context: Context) -> TaskViewportController { TaskViewportController() }
  func updateNSViewController(_ controller: TaskViewportController, context: Context) {
    controller.position = context.environment.taskViewportPosition
    controller.update(content(), environment: context.environment, timeline: timeline)
    if let documentOrigin {
      controller.moveDocument(to: documentOrigin, reduceMotion: context.environment.accessibilityReduceMotion)
    }
  }
}
typealias TaskViewportBase = NSViewController
#else
import UIKit
extension TaskViewport: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> TaskViewportController { TaskViewportController() }
  func updateUIViewController(_ controller: TaskViewportController, context: Context) {
    controller.update(content(), environment: context.environment, timeline: timeline)
  }
}
typealias TaskViewportBase = UIViewController
#endif

final class TaskViewportController: TaskViewportBase {
  private var timeline: TimelineExtent?
  private var measuredWidth: CGFloat?
  private var height: CGFloat = 1
  private var pending: CGPoint?
  private var initialOffset: CGPoint?
  #if os(macOS)
  weak var position: TaskViewportPosition? {
    didSet { if oldValue !== position { initialOffset = position?.offset } }
  }
  #endif

  #if os(macOS)
  private lazy var pinch = NSMagnificationGestureRecognizer(target: self, action: #selector(scaleTimeline))
  #else
  private lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(scaleTimeline))
  #endif

  @objc private func scaleTimeline() {
    guard let timeline, let zoom = timeline.zoom else { return }
    #if os(macOS)
    let scale = 1 + pinch.magnification
    #else
    let scale = pinch.scale
    #endif
    switch pinch.state {
    case .began, .changed, .ended:
      zoom(timeline.dragging ? 1 : max(0.001, scale), pinch.state == .ended)
    case .cancelled, .failed: zoom(1, true)
    default: break
    }
  }

  #if os(macOS)
  let scroll = NSScrollView()
  private let document = FlippedDocument()
  private var documentOrigin: CGFloat?

  // Keep the text at its final wrapping width. Only its backing layer moves.
  func moveDocument(to origin: CGFloat, reduceMotion: Bool) {
    defer { documentOrigin = origin }
    guard let previous = documentOrigin, abs(previous - origin) > 1,
      !reduceMotion, !scroll.inLiveResize, scroll.window?.isVisible == true,
      NSApp.currentEvent?.type != .leftMouseDragged, let layer = document.layer else { return }
    layer.slideFromPreviousOrigin(previous - origin)
  }

  private let host = NSHostingController(rootView: AnyView(EmptyView()))

  override func loadView() {
    view = scroll
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.automaticallyAdjustsContentInsets = false
    scroll.documentView = document
    host.sizingOptions = []
    host.safeAreaRegions = []
    addChild(host)
    document.addSubview(host.view)
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
      name: NSView.boundsDidChangeNotification, object: scroll.contentView)
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    layoutDocument()
  }

  @objc private func scrolled() { report(scroll.contentView.bounds.origin) }
  private var viewport: CGSize { scroll.contentView.bounds.size }
  private func move(_ point: CGPoint) {
    scroll.contentView.scroll(to: point)
    scroll.reflectScrolledClipView(scroll.contentView)
  }
  #else
  let scroll = UIScrollView()
  private let host = UIHostingController(rootView: AnyView(EmptyView()))

  override func loadView() {
    view = scroll
    scroll.contentInsetAdjustmentBehavior = .never
    scroll.keyboardDismissMode = .interactive
    scroll.showsHorizontalScrollIndicator = false
    scroll.delegate = self
    host.safeAreaRegions = []
    host.view.backgroundColor = .clear
    addChild(host)
    scroll.addSubview(host.view)
    host.didMove(toParent: self)
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    layoutDocument()
  }

  private var viewport: CGSize { scroll.bounds.size }
  private func move(_ point: CGPoint) { scroll.setContentOffset(point, animated: false) }
  #endif

  func update(_ content: some View, environment: EnvironmentValues, timeline extent: TimelineExtent?) {
    _ = view
    let wasTimeline = timeline != nil
    if timeline == nil, let extent { initialOffset = extent.slice.origin }
    timeline = extent
    if extent?.zoom != nil {
      if pinch.view == nil { scroll.addGestureRecognizer(pinch) }
      if pinch.isEnabled == extent?.dragging { pinch.isEnabled.toggle() }
    } else if pinch.view != nil {
      scroll.removeGestureRecognizer(pinch)
    }
    if let extent {
      extent.proxy.move = { [weak self] in self?.move($0) }
      #if os(iOS)
      scroll.isScrollEnabled = !extent.dragging
      scroll.bounces = false
      #else
      scroll.horizontalScrollElasticity = .none
      scroll.verticalScrollElasticity = .none
      #endif
      host.rootView = AnyView(content.environment(\.self, environment))
    } else {
      host.rootView = AnyView(content.frame(maxWidth: .infinity, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [weak self] value in
          guard let self, height != ceil(value) else { return }
          height = ceil(value)
          layoutDocument()
        }
        .environment(\.self, environment))
      if wasTimeline { measuredWidth = nil }
    }
    layoutDocument()
  }

  private func layoutDocument() {
    let visible = viewport
    guard visible.width > 0, visible.height > 0 else { return }
    if timeline == nil, measuredWidth != visible.width {
      measuredWidth = visible.width
      height = ceil(host.sizeThatFits(in: CGSize(width: visible.width, height: 1)).height)
    }
    let size = timeline?.size ?? CGSize(width: visible.width, height: max(height, visible.height))
    #if os(macOS)
    if document.frame.size != size { document.setFrameSize(size) }
    #else
    if scroll.contentSize != size { scroll.contentSize = size }
    #endif
    let frame = timeline?.slice ?? CGRect(x: 0, y: 0, width: visible.width, height: height)
    if host.view.frame != frame { host.view.frame = frame }
    if let point = initialOffset {
      initialOffset = nil
      move(point)
    }
  }

  // Clip-view notifications also fire during layout. Coalesce those before
  // writing the live offset back to the schedule.
  private func report(_ point: CGPoint) {
    #if os(macOS)
    if initialOffset == nil { position?.offset = point }
    #endif
    guard timeline != nil else { return }
    let queued = pending != nil
    pending = point
    guard !queued else { return }
    DispatchQueue.main.async { [weak self] in
      guard let self, let point = pending else { return }
      pending = nil
      timeline?.changed(point)
    }
  }
}
#if os(iOS)
extension TaskViewportController: UIScrollViewDelegate {
  func scrollViewDidScroll(_ scrollView: UIScrollView) { report(scrollView.contentOffset) }
}
#endif
#endif
