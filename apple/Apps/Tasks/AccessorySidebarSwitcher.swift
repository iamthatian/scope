import AppKit

/// Native three-segment accessory switcher with a Core Animation selection capsule.
final class AccessorySidebarSwitcher: NSView {
  private typealias Metrics = HaruMetrics.AccessorySidebar
  private static let indicatorKey = "accessorySidebarIndicator"

  var onSelect: ((SidebarPage) -> Void)?
  private let indicator = CALayer()
  private var buttons = [SidebarPage: BoardButton]()
  private var selected: SidebarPage = .properties
  private var logicalProgress: CGFloat = 0
  private var restricted = false

  override init(frame frameRect: NSRect = .zero) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.masksToBounds = false
    indicator.cornerRadius = Metrics.segmentHeight / 2
    indicator.cornerCurve = .continuous
    indicator.shadowOpacity = 0.12
    indicator.shadowRadius = 1
    indicator.shadowOffset = CGSize(width: 0, height: -0.5)
    layer?.addSublayer(indicator)
    setAccessibilityElement(true)
    setAccessibilityRole(.radioGroup)
    setAccessibilityLabel(String(localized: "Sidebar sections"))
    for page in SidebarPage.allCases {
      let button = BoardButton("", symbol: page.icon) { [weak self] in
        guard let self, !self.restricted || page == .properties else { return }
        self.onSelect?(page)
      }
      button.isBordered = false
      button.showsHoverBackground = false
      button.focusRingType = .none
      button.alignment = .center
      button.imagePosition = .imageOnly
      button.imageScaling = .scaleNone
      button.symbolConfiguration = .init(pointSize: 14, weight: .medium)
      button.setAccessibilityRole(.radioButton)
      button.setAccessibilityLabel(page.title)
      button.setAccessibilityValue(page == selected ? 1 : 0)
      button.haruTip = .init(title: page.title)
      addSubview(button)
      buttons[page] = button
    }
    updateColors()
  }
  required init?(coder: NSCoder) { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    needsLayout = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
    needsDisplay = true
  }

  func setSelection(_ page: SidebarPage, progress: CGFloat? = nil, animated: Bool) {
    selected = page
    logicalProgress = progress ?? CGFloat(page.rawValue)
    updateButtons()
    placeIndicator(animated: animated)
  }

  func setProgress(_ logical: CGFloat, animated: Bool = false) {
    logicalProgress = logical
    placeIndicator(animated: animated)
  }

  func setRestricted(_ value: Bool) {
    guard restricted != value else { return }
    restricted = value
    updateButtons()
  }

  private func updateButtons() {
    for (page, button) in buttons {
      let active = page == selected
      let enabled = !restricted || page == .properties
      button.isEnabled = enabled
      button.setAccessibilityEnabled(enabled)
      button.setAccessibilitySelected(active)
      button.setAccessibilityValue(active ? 1 : 0)
      button.contentTintColor = active ? HaruColors.textPrimary : HaruColors.textSecondary
    }
  }

  private func updateColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      indicator.backgroundColor = HaruColors.segmentSelection.cgColor
      indicator.shadowColor = NSColor.black.cgColor
    }
    updateButtons()
  }

  private func visualPosition(_ logical: CGFloat) -> CGFloat {
    userInterfaceLayoutDirection == .rightToLeft
      ? CGFloat(SidebarPage.allCases.count - 1) - logical : logical
  }

  private func indicatorFrame(for logical: CGFloat) -> CGRect {
    CGRect(
      x: Metrics.switcherInset + visualPosition(logical) * Metrics.segmentWidth,
      y: Metrics.switcherInset,
      width: Metrics.segmentWidth,
      height: Metrics.segmentHeight)
  }

  private func placeIndicator(animated: Bool, preserveAnimation: Bool = false) {
    guard bounds.width > 0 else { return }
    let target = indicatorFrame(for: logicalProgress)
    if preserveAnimation, indicator.animation(forKey: Self.indicatorKey) != nil, indicator.frame == target {
      return
    }
    let start = indicator.presentation()?.frame ?? indicator.frame
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    indicator.frame = target
    indicator.removeAnimation(forKey: Self.indicatorKey)
    if animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, abs(start.minX - target.minX) > 0.5 {
      let slide = CABasicAnimation(keyPath: "position.x")
      slide.fromValue = start.midX
      slide.toValue = target.midX
      slide.duration = 0.18
      slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.72, 0.22, 1)
      indicator.add(slide, forKey: Self.indicatorKey)
    }
    CATransaction.commit()
  }

  override func layout() {
    super.layout()
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    for (index, page) in SidebarPage.allCases.enumerated() {
      let visual = rtl ? SidebarPage.allCases.count - 1 - index : index
      buttons[page]?.frame = CGRect(
        x: Metrics.switcherInset + CGFloat(visual) * Metrics.segmentWidth,
        y: Metrics.switcherInset,
        width: Metrics.segmentWidth,
        height: Metrics.segmentHeight)
    }
    placeIndicator(animated: false, preserveAnimation: true)
    AccessorySidebarProbe.record("switcher", self)
  }

  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      HaruColors.primaryTone(opacity: 0.075).setFill()
      NSBezierPath(
        roundedRect: bounds,
        xRadius: bounds.height / 2,
        yRadius: bounds.height / 2).fill()
    }
  }
}
