#if TASKS
import SwiftUI

struct SchedulePointer {
  let startLocation: CGPoint
  let location: CGPoint
  var cancelled = false
  var dy: CGFloat { location.y - startLocation.y }
}

/// Timeline coordinates stay relative to the clip even when a mark moves.
/// Hourly grips use window coordinates so resizing never feeds back into dy.
struct ScheduleTracking {
  enum Mode { case body, horizontal, vertical }
  var mode: Mode = .body
  var enabled = true
  var insertionTint: Color? = nil
  var tap: ((CGPoint) -> Void)?
  var open: (() -> Void)?
  let drag: (SchedulePointer, Bool) -> Void
}

#if os(macOS)
import AppKit
extension ScheduleTracking: NSViewRepresentable {
  final class Surface: NSView {
    var model: ScheduleTracking? { didSet { refreshHint() } }
    fileprivate(set) var indicator: Hint?
    final class Hint: NSImageView {
      override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    fileprivate func installIndicator() {
      let hint = Hint(frame: .zero)
      hint.image = NSImage(systemSymbolName: "plus.circle.fill", accessibilityDescription: nil)
      hint.imageScaling = .scaleProportionallyUpOrDown
      hint.setAccessibilityElement(false)
      hint.isHidden = true
      addSubview(hint)
      indicator = hint
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
        .mouseEnteredAndExited, .mouseMoved], owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseMoved(with event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      let hit = window?.contentView?.hitTest(event.locationInWindow)
      indicate(hit === self ? point : nil)
    }
    override func mouseExited(with event: NSEvent) { indicate(nil) }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); indicate(nil) }
    private var start: CGPoint?
    private var dragging = false
    override var isFlipped: Bool { true }
    override func resetCursorRects() {
      super.resetCursorRects()
      guard window?.interaction.permits(.cursor, self) == true, let mode = model?.mode, mode != .body else { return }
      addCursorRect(bounds, cursor: mode == .vertical ? .resizeUpDown : .resizeLeftRight)
    }
    private func position(_ event: NSEvent) -> CGPoint {
      let point = event.locationInWindow
      guard model?.mode != .vertical, let clip = enclosingScrollView?.contentView else {
        return CGPoint(x: point.x, y: -point.y)
      }
      let p = clip.convert(point, from: nil)
      return CGPoint(x: p.x - clip.bounds.minX, y: p.y - clip.bounds.minY)
    }
    override func mouseDown(with event: NSEvent) {
      indicate(nil)
      guard let policy = window?.interaction, policy.permits(.activate, self) else { return }
      policy.capture(self) { [weak self] in
        guard let self, let start = self.start else { return }
        self.start = nil
        if self.dragging, let model = self.model, model.enabled {
          model.drag(.init(startLocation: start, location: start, cancelled: true), true)
        }
        self.dragging = false
      }
      start = position(event)
      dragging = false
    }
    override func mouseDragged(with event: NSEvent) {
      guard let start, let model else { return }
      let p = position(event)
      let threshold: CGFloat = model.mode == .body ? 4 : 2
      guard dragging || hypot(p.x - start.x, p.y - start.y) >= threshold else { return }
      dragging = true
      if model.enabled { model.drag(.init(startLocation: start, location: p), false) }
    }
    override func mouseUp(with event: NSEvent) {
      guard let start, let model else { return }
      self.start = nil
      window?.interaction.releasePress(self)
      if dragging {
        if model.enabled { model.drag(.init(startLocation: start, location: position(event)), true) }
      } else if event.clickCount == 2, let open = model.open { open() }
      else { model.tap?(convert(event.locationInWindow, from: nil)) }
    }
  }
  func makeNSView(context: Context) -> Surface { Surface() }
  func updateNSView(_ view: Surface, context: Context) { view.model = self }
}
#else
import UIKit
extension ScheduleTracking: UIViewRepresentable {
  final class Surface: UIView {
    var model: ScheduleTracking? { didSet { refreshHint() } }
    fileprivate(set) var indicator: Hint?
    typealias Hint = UIImageView
    fileprivate func installIndicator() {
      let hint = UIImageView(image: UIImage(systemName: "plus.circle.fill"))
      hint.isUserInteractionEnabled = false
      hint.isAccessibilityElement = false
      hint.isHidden = true
      addSubview(hint)
      indicator = hint
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover)))
    }
    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      indicate(gesture.state == .began || gesture.state == .changed ? gesture.location(in: self) : nil)
    }
    override func didMoveToWindow() { super.didMoveToWindow(); indicate(nil) }
    private var start: CGPoint?
    func install(_ value: ScheduleTracking) {
      if value.tap != nil {
        let single = UITapGestureRecognizer(target: self, action: #selector(selectPoint))
        addGestureRecognizer(single)
        if value.open != nil {
          let double = UITapGestureRecognizer(target: self, action: #selector(openPoint))
          double.numberOfTapsRequired = 2
          addGestureRecognizer(double)
          single.require(toFail: double)
        }
      }
      if value.mode == .body {
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(track))
        hold.minimumPressDuration = 0.32
        addGestureRecognizer(hold)
      } else {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(track))
        pan.maximumNumberOfTouches = 1
        addGestureRecognizer(pan)
      }
    }
    @objc private func selectPoint(_ tap: UITapGestureRecognizer) { model?.tap?(tap.location(in: self)) }
    @objc private func openPoint() { model?.open?() }
    @objc private func track(_ gesture: UIGestureRecognizer) {
      guard let model, model.enabled else { return }
      var ancestor = superview
      while let view = ancestor, !(view is UIScrollView) { ancestor = view.superview }
      let reference = model.mode == .vertical ? window : ancestor
      var p = gesture.location(in: reference)
      if let reference { p.x -= reference.bounds.minX; p.y -= reference.bounds.minY }
      if gesture.state == .began {
        indicate(nil)
        let delta = (gesture as? UIPanGestureRecognizer)?.translation(in: reference) ?? .zero
        start = CGPoint(x: p.x - delta.x, y: p.y - delta.y)
      }
      guard let start else { return }
      let cancel = gesture.state == .cancelled || gesture.state == .failed
      let ended = cancel || gesture.state == .ended
      if ended { self.start = nil }
      model.drag(.init(startLocation: start, location: p, cancelled: cancel), ended)
    }
  }
  func makeUIView(context: Context) -> Surface {
    let view = Surface()
    view.install(self)
    return view
  }
  func updateUIView(_ view: Surface, context: Context) {
    view.model = self
    for recognizer in view.gestureRecognizers ?? [] where !(recognizer is UITapGestureRecognizer) {
      if recognizer.isEnabled != enabled { recognizer.isEnabled = enabled }
    }
  }
}
#endif

extension ScheduleTracking.Surface {
    fileprivate func refreshHint() {
        guard let tint = model?.insertionTint, model?.enabled == true else {
          indicator?.isHidden = true
          return
        }
        if indicator == nil { installIndicator() }
        #if os(macOS)
        indicator?.contentTintColor = NSColor(tint)
        #else
        indicator?.tintColor = UIColor(tint)
        #endif
    }

    func indicate(_ location: CGPoint?) {
      guard let indicator else { return }
      guard let location, bounds.contains(location), model?.insertionTint != nil, model?.enabled == true else {
        indicator.isHidden = true
        return
      }
      indicator.frame = CGRect(x: location.x - 8, y: location.y - 8, width: 16, height: 16)
      indicator.isHidden = false
    }
}
#endif
