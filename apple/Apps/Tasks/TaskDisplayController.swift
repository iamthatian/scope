import AppKit

/// One layer moves between native radio buttons. The layer's model position
/// is always the accepted selection, even while its presentation is in flight.
private final class LayoutSelector: NSView {
  override var acceptsFirstResponder: Bool { true }
  private let indicator = CALayer()
  private var buttons: [TaskLayout: BoardButton] = [:]
  private var layouts: [TaskLayout] = []
  private var selected: TaskLayout?
  var select: ((TaskLayout) -> Void)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = HaruMetrics.cornerRadius + 2
    layer?.cornerCurve = .continuous
    layer?.borderWidth = HaruMetrics.borderWidth
    indicator.cornerRadius = HaruMetrics.cornerRadius
    indicator.cornerCurve = .continuous
    indicator.borderWidth = HaruMetrics.borderWidth
    indicator.shadowOpacity = 0.08
    indicator.shadowOffset = CGSize(width: 0, height: -1)
    indicator.shadowRadius = 2
    layer?.addSublayer(indicator)
    setAccessibilityElement(true)
    setAccessibilityRole(.radioGroup)
    setAccessibilityLabel(String(localized: "Layout"))
    updateColors()
  }
  required init?(coder: NSCoder) { fatalError() }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateColors()
  }

  private func updateColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      layer?.backgroundColor = HaruColors.surfaceInput.cgColor
      layer?.borderColor = HaruColors.menuBorder.cgColor
      indicator.backgroundColor = HaruColors.menuSelection.cgColor
      indicator.borderColor = (contrast ? HaruColors.menuBorderStrong : HaruColors.menuBorder).cgColor
    }
  }

  func apply(_ configuration: TaskDisplayConfiguration, animated: Bool) {
    updateColors()
    let options = configuration.layouts
    for (layout, button) in buttons where !options.contains(layout) {
      button.removeFromSuperview()
      buttons[layout] = nil
    }
    let inset = HaruMetrics.Menu.padding / 2
    let width = (bounds.width - inset * 2) / CGFloat(max(1, options.count))
    for (i, layout) in options.enumerated() {
      let button = buttons[layout] ?? BoardButton("", symbol: layout.icon) { [weak self] in self?.select?(layout) }
      if buttons[layout] == nil {
        buttons[layout] = button
        button.wantsLayer = true
        // The sliding indicator supplies the whole selected background.
        button.focusRingType = .none
        button.setAccessibilityRole(.radioButton)
        button.alignment = .center
        addSubview(button)
      }
      let name = NSLocalizedString(layout.rawValue, comment: "")
      button.setAccessibilityLabel(name)
      button.haruTip = .init(title: name)
      let index = userInterfaceLayoutDirection == .rightToLeft ? options.count - i - 1 : i
      button.frame = CGRect(x: inset + width * CGFloat(index), y: inset, width: width, height: bounds.height - 2 * inset)
      let active = layout == configuration.layout
      button.state = active ? .on : .off
      button.setAccessibilityValue(active ? 1 : 0)
      button.showsHoverBackground = !active
      let color = active ? HaruColors.accent : HaruColors.menuSecondaryText
      button.symbolConfiguration = .init(pointSize: HaruMetrics.iconSize - 1, weight: active ? .semibold : .medium)
      if animated && selected != configuration.layout && (active || layout == selected), let layer = button.layer {
        let fade = CATransition()
        fade.duration = HaruMotion.interactive(reduceMotion: false).duration
        layer.add(fade, forKey: "tint")
      }
      button.contentTintColor = color
    }
    layouts = options
    selected = configuration.layout
    guard let target = buttons[configuration.layout]?.frame else { return }
    let start = indicator.presentation()?.position ?? indicator.position
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    indicator.frame = target
    indicator.removeAnimation(forKey: "slide")
    if animated && start != indicator.position {
      let motion = HaruMotion.interactive(reduceMotion: false)
      let slide = CABasicAnimation(keyPath: "position")
      slide.fromValue = start
      slide.duration = motion.duration
      slide.timingFunction = motion.timingFunction
      indicator.add(slide, forKey: "slide")
    }
    CATransaction.commit()
  }

  override func keyDown(with event: NSEvent) {
    guard [123, 124].contains(event.keyCode), let selected, let index = layouts.firstIndex(of: selected)
    else { super.keyDown(with: event); return }
    let forward = (event.keyCode == 124) != (userInterfaceLayoutDirection == .rightToLeft)
    let next = layouts[(index + (forward ? 1 : -1) + layouts.count) % layouts.count]
    select?(next)
    window?.makeFirstResponder(buttons[next])
  }
}

final class TaskDisplayController: NSViewController {
  private let selector = LayoutSelector()
  private let scroll = NSScrollView()
  private var configuration: TaskDisplayConfiguration?
  // At most three measured stacks per session. Only the current stack is
  // attached to the clip view or participates in focus and accessibility.
  private var bodies: [TaskLayout: TaskDisplaySettingsView] = [:]
  private var body: TaskDisplaySettingsView?
  private var measuredHeight: CGFloat = 0
  private let send: (TaskDisplayConfiguration.Action) -> Void
  private var panelWidth: CGFloat { HaruMetrics.Display.width }
  private var padding: CGFloat { HaruMetrics.Menu.padding }
  private var selectorHeight: CGFloat { HaruMetrics.controlHeight }
  private var sectionGap: CGFloat { HaruMetrics.Menu.sectionSpacing }
  private var headerHeight: CGFloat { padding * 2 + selectorHeight }

  init(send: @escaping (TaskDisplayConfiguration.Action) -> Void) {
    self.send = send
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { fatalError() }

  func focusLayout() {
    view.window?.makeFirstResponder(selector)
  }

  var onEscape: (() -> Void)?

  override func cancelOperation(_ sender: Any?) {
    onEscape?()
  }

  override func loadView() {
    let root = BoardPanelSurface()
    root.wantsLayer = true
    view = root
    selector.frame = CGRect(x: padding, y: padding,
      width: panelWidth - 2 * padding, height: selectorHeight)
    selector.select = { [send] in send(.layout($0)) }
    root.addSubview(selector)
    scroll.drawsBackground = false
    scroll.wantsLayer = true
    scroll.autohidesScrollers = true
    scroll.scrollerStyle = .overlay
    root.addSubview(scroll)
  }

  func apply(_ next: TaskDisplayConfiguration, animated: Bool, force: Bool = false) {
    guard configuration != next || force else { return }
    _ = view
    let previous = configuration
    configuration = next
    let switching = previous?.layout != next.layout
    if switching || previous?.layouts != next.layouts || force {
      selector.apply(next, animated: animated && switching)
    }
    let replace = switching || force || previous?.groups != next.groups
    // A layer transition retains only rendered pixels. Detached controls
    // leave the responder and accessibility hierarchies synchronously.
    if replace {
      scroll.layer?.removeAnimation(forKey: "settings")
      if animated && switching, let layer = scroll.layer {
        let fade = CATransition()
        fade.duration = HaruMotion.interactive(reduceMotion: false).duration
        layer.add(fade, forKey: "settings")
      }
      if force { bodies.removeAll() }
      if next.rows.isEmpty {
        body = nil
      } else {
        let settings = bodies[next.layout] ?? TaskDisplaySettingsView(width: selector.frame.width, send: send)
        bodies[next.layout] = settings
        body = settings
      }
      scroll.documentView = body
    }
    body?.apply(next, animated: animated && !replace)
    if replace || previous?.rows.map(\.id) != next.rows.map(\.id) {
      measuredHeight = DisplayTiming.measure("Measure settings") { body?.measure() ?? 0 }
    }
    if replace { scroll.contentView.scroll(to: .zero) }
  }

  func measure(maxHeight: CGFloat) -> CGSize {
    let gap = measuredHeight > 0 ? sectionGap : 0
    let height = min(measuredHeight, max(0, maxHeight - headerHeight - gap))
    let clipped = height < measuredHeight
    if scroll.hasVerticalScroller != clipped { scroll.hasVerticalScroller = clipped }
    let frame = CGRect(x: padding, y: selector.frame.maxY + gap, width: selector.frame.width, height: height)
    if scroll.frame != frame { scroll.frame = frame }
    return CGSize(width: panelWidth, height: headerHeight + gap + height)
  }
}
