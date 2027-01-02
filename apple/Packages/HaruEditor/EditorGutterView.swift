import AppKit

/// One native control surface for insertion and structural movement. The gutter
/// has a fixed 24 point footprint and never participates in TextKit layout.
final class EditorGutterView: NSView {
  enum Mode: Equatable {
    case insert
    case move
  }

  static let size = NSSize(width: 24, height: 24)
  var mode: Mode = .move { didSet { if mode != oldValue { animateModeChange() } } }
  var onInsert: (() -> Void)?
  var onActivate: ((NSEvent, NSPoint) -> Void)?
  private var tracking: NSTrackingArea?
  private var pressed = false
  private var pressLocation: NSPoint?

  override var isOpaque: Bool { false }
  override var acceptsFirstResponder: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.cornerRadius = 4
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let next = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
    addTrackingArea(next)
    tracking = next
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let color = pressed ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
    color.setFill()
    if mode == .insert {
      color.setStroke()
      let path = NSBezierPath()
      path.lineWidth = 1.5
      path.move(to: NSPoint(x: bounds.midX - 4, y: bounds.midY))
      path.line(to: NSPoint(x: bounds.midX + 4, y: bounds.midY))
      path.move(to: NSPoint(x: bounds.midX, y: bounds.midY - 4))
      path.line(to: NSPoint(x: bounds.midX, y: bounds.midY + 4))
      path.stroke()
    } else {
      let dot: CGFloat = 2.2
      for row in 0..<3 {
        for column in 0..<2 {
          let x = bounds.midX - 2.1 + CGFloat(column) * 4.2 - dot / 2
          let y = bounds.midY - 4.2 + CGFloat(row) * 4.2 - dot / 2
          NSBezierPath(ovalIn: NSRect(x: x, y: y, width: dot, height: dot)).fill()
        }
      }
    }
  }

  override func mouseDown(with event: NSEvent) {
    pressLocation = event.locationInWindow
    pressed = true
    needsDisplay = true
  }

  override func mouseDragged(with event: NSEvent) {
    guard mode == .move, let start = pressLocation, pressed, !isHidden,
      hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 3 else { return }
    cancelPress()
    onActivate?(event, start)
  }

  override func mouseUp(with event: NSEvent) {
    defer { cancelPress() }
    guard pressed, mode == .insert, !isHidden,
      bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
    onInsert?()
  }

  override func accessibilityPerformPress() -> Bool {
    guard mode == .insert, !isHidden, let onInsert else { return false }
    onInsert()
    return true
  }

  func cancelPress() {
    pressLocation = nil
    pressed = false
    needsDisplay = true
  }

  private func animateModeChange() {
    window?.invalidateCursorRects(for: self)
    cancelPress()
    guard !isHidden, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    let fade = CATransition()
    fade.type = .fade
    fade.duration = 0.12
    layer?.add(fade, forKey: "gutterIcon")
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: mode == .move ? .openHand : .pointingHand)
  }

  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityLabel() -> String? { mode == .insert ? "Insert block" : "Move block" }
  override func accessibilityRole() -> NSAccessibility.Role? { .button }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
}
