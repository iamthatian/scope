import AppKit

/// Give Core Animation two fixed layouts. A moving split constraint would
/// remeasure the editor, text selection and inspector on every display tick.
/// The host's frame is laid out once and visibility only moves its layer.
final class TaskSidebarHost: NSView, HoverBarrier {
  private struct ActiveSlide {
    let from: CGFloat
    let to: CGFloat
    let startTime: CFTimeInterval
    let duration: CFTimeInterval

    func value(at now: CFTimeInterval) -> CGFloat {
      let elapsed = now - startTime
      let progress = CALayer.sidebarSlideProgress(at: elapsed / max(0.001, duration))
      return from + (to - from) * progress
    }
  }

  let host: NSView
  private(set) var shown: Bool?
  var blocksHover: Bool { shown == true }
  private var revision = 0
  private var lastOffset: CGFloat = 0
  private var activeSlide: ActiveSlide?
  static let slideKey = "taskSidebarSlide"

  var isAnimatingSlide: Bool {
    guard let activeSlide else { return false }
    return CACurrentMediaTime() < activeSlide.startTime + activeSlide.duration
  }

  func visualTranslation(at now: CFTimeInterval = CACurrentMediaTime()) -> CGFloat {
    if let activeSlide { return activeSlide.value(at: now) }
    return shown == true ? 0 : lastOffset
  }

  func cancelSlide() {
    revision += 1
    activeSlide = nil
    host.layer?.removeAnimation(forKey: Self.slideKey)
    if let shown { host.isHidden = !shown }
  }

  init(_ host: NSView) {
    self.host = host
    super.init(frame: .zero)
    host.wantsLayer = true
    host.autoresizingMask = [.width, .height]
    host.frame = bounds
    addSubview(host)
  }

  required init?(coder: NSCoder) { fatalError("Programmatic sidebar") }

  override func viewWillMove(toWindow next: NSWindow?) {
    if let window, window !== next {
      WindowPointerRouter.detachBarrier(self, from: window)
    }
    super.viewWillMove(toWindow: next)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window {
      WindowPointerRouter.attachBarrier(self, to: window)
    }
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    shown == true ? super.hitTest(point) : nil
  }

  func setVisible(_ visible: Bool, offset: CGFloat, reduceMotion: Bool) {
    lastOffset = offset
    guard shown != visible else { return }
    let animate = shown != nil && window?.isVisible == true && !reduceMotion
    shown = visible
    if let window { WindowPointerRouter.refresh(in: window) }
    revision += 1
    let current = revision
    guard animate, let layer = host.layer else {
      activeSlide = nil
      host.layer?.removeAnimation(forKey: Self.slideKey)
      host.isHidden = !visible
      return
    }
    let now = CACurrentMediaTime()
    let start: CGFloat
    if layer.animation(forKey: Self.slideKey) != nil {
      start = layer.presentation()?.transform.m41 ?? activeSlide?.value(at: now) ?? 0
    } else {
      start = visible ? offset : 0
    }
    let target: CGFloat = visible ? 0 : offset
    host.isHidden = false
    let slide = CALayer.sidebarTranslation(from: start, to: target)
    // Use the same time base for the first sample and the committed animation.
    // A deferred transaction can otherwise shift the start after motion begins.
    slide.beginTime = layer.convertTime(now, from: nil)
    // Hold the closing position until AppKit releases the hosted controls.
    slide.fillMode = .forwards
    slide.isRemovedOnCompletion = visible
    activeSlide = ActiveSlide(from: start, to: target, startTime: now, duration: slide.duration)
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self] in
      MainActor.assumeIsolated {
        guard let self, self.revision == current else { return }
        self.activeSlide = nil
        if !visible {
          self.host.isHidden = true
          self.host.layer?.removeAnimation(forKey: Self.slideKey)
        }
      }
    }
    layer.add(slide, forKey: Self.slideKey)
    CATransaction.commit()
  }
}
