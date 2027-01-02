#if os(macOS)
import AppKit

/// AppKit counterpart of HaruSwitchStyle.compact. NSButton owns click,
/// keyboard and accessibility tracking. The entire labelled row toggles.
final class HaruNativeSwitch: NSButton {
  private let track = CALayer()
  private let knob = CALayer()
  private let mark = CATextLayer()
  private var tracking: NSTrackingArea?
  private var hovered = false
  private let accent: NSColor

  init(label: String, accent: NSColor) {
    self.accent = accent
    super.init(frame: .zero)
    setButtonType(.toggle)
    isBordered = false
    setAccessibilityRole(.checkBox)
    setAccessibilityLabel(label)
    title = label
    font = .systemFont(ofSize: HaruTypography.compactControlSize)
    alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .left
    wantsLayer = true
    track.cornerRadius = 8
    track.borderWidth = HaruMetrics.borderWidth
    knob.cornerRadius = 6
    mark.alignmentMode = .center
    mark.fontSize = 9
    mark.foregroundColor = HaruColors.canvasInk.cgColor
    knob.addSublayer(mark)
    track.addSublayer(knob)
    layer?.addSublayer(track)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }
  override func mouseEntered(with event: NSEvent) { hovered = true; refresh(animated: false) }
  override func mouseExited(with event: NSEvent) { hovered = false; refresh(animated: false) }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refresh(animated: false)
  }
  override func layout() {
    super.layout()
    refresh(animated: false)
  }

  override var intrinsicContentSize: NSSize {
    let base = super.intrinsicContentSize
    return NSSize(width: ceil(base.width) + 38, height: max(28, ceil(base.height)))
  }

  override func draw(_ dirtyRect: NSRect) {
    let text = bounds.divided(atDistance: 38, from: userInterfaceLayoutDirection == .rightToLeft ? .minXEdge : .maxXEdge).remainder
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    style.lineBreakMode = .byTruncatingTail
    let attrs: [NSAttributedString.Key: Any] = [.font: font!, .foregroundColor: HaruColors.textPrimary, .paragraphStyle: style]
    let height = ceil((title as NSString).size(withAttributes: attrs).height)
    (title as NSString).draw(in: CGRect(x: text.minX, y: round(text.midY - height / 2), width: text.width, height: height),
      withAttributes: attrs)
  }

  func refresh(animated: Bool) {
    let on = state == .on
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    let start = knob.presentation()?.position ?? knob.position
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    track.frame = CGRect(x: rtl ? 0 : bounds.width - 29, y: round(bounds.midY - 8), width: 29, height: 16)
    knob.frame = CGRect(x: on != rtl ? 15 : 2, y: 2, width: 12, height: 12)
    mark.frame = knob.bounds
    mark.contentsScale = window?.backingScaleFactor ?? 2
    mark.isHidden = !contrast && !NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor
    mark.string = on ? "✓" : "−"
    effectiveAppearance.performAsCurrentDrawingAppearance {
      track.backgroundColor = (on ? accent : HaruColors.surfacePressed).cgColor
      track.borderColor = (contrast ? HaruColors.textSecondary : hovered ? accent : HaruColors.borderStrong).cgColor
      knob.backgroundColor = HaruColors.onDarkSurface.cgColor
    }
    if animated && start != knob.position && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let motion = CABasicAnimation(keyPath: "position")
      motion.fromValue = start
      motion.duration = 0.12
      knob.add(motion, forKey: "slide")
    }
    CATransaction.commit()
  }
}

final class HaruNativePropertyChip: NSButton {
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    style(animated: false)
  }

  func style(animated: Bool) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      guard let layer else { return }
      let selected = state == .on
      let color = selected ? HaruColors.surfaceSelected : NSColor.clear
      if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let fade = CABasicAnimation(keyPath: "backgroundColor")
        fade.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        fade.duration = 0.11
        layer.add(fade, forKey: "selection")
      }
      layer.backgroundColor = color.cgColor
      layer.borderColor = selected ? NSColor.clear.cgColor : HaruColors.borderSubtle.cgColor
      attributedTitle = NSAttributedString(string: title, attributes: [
        .font: font ?? NSFont.systemFont(ofSize: HaruTypography.compactControlSize),
        .foregroundColor: selected ? HaruColors.textPrimary : HaruColors.textSecondary
      ])
    }
  }
}
#endif
