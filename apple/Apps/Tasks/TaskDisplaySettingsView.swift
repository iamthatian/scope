import AppKit

private typealias Metrics = HaruMetrics.Display
private typealias Configuration = TaskDisplayConfiguration

private final class PropertyChip: NSButton {
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    style(animated: false)
  }

  func style(animated: Bool) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      guard let layer else { return }
      let selected = state == .on
      let color = selected ? NSColor.controlAccentColor.withAlphaComponent(0.15) : NSColor.clear
      if animated {
        let fade = CABasicAnimation(keyPath: "backgroundColor")
        fade.fromValue = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        fade.duration = 0.11
        layer.add(fade, forKey: "selection")
      }
      layer.backgroundColor = color.cgColor
      layer.borderColor = selected ? NSColor.clear.cgColor : NSColor.separatorColor.cgColor
    }
  }
}

final class TaskDisplaySettingsView: NSView {
  override var isFlipped: Bool { true }
  private let stack = NSStackView()
  private let send: (TaskDisplayConfiguration.Action) -> Void
  private var rows: [Configuration.ID: NSStackView] = [:]
  private var chips: [TaskPropertyKey: PropertyChip] = [:]
  private var configuration: Configuration?
  private let width: CGFloat
  private let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

  init(width: CGFloat, send: @escaping (TaskDisplayConfiguration.Action) -> Void) {
    self.width = width
    self.send = send
    super.init(frame: CGRect(x: 0, y: 0, width: width, height: 0))
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = Metrics.rowSpacing
    stack.detachesHiddenViews = false
    addSubview(stack)
  }
  required init?(coder: NSCoder) { fatalError() }

  func apply(_ next: TaskDisplayConfiguration, animated: Bool) {
    let old = configuration
    configuration = next
    for (key, view) in rows where !next.rows.contains(where: { $0.id == key }) {
      stack.removeArrangedSubview(view)
      view.removeFromSuperview()
      rows[key] = nil
    }
    for (index, row) in next.rows.enumerated() where old?.rows.contains(row) != true {
      let line = rows[row.id] ?? makeRow(row, at: index)
      switch row {
      case .choice(_, _, let selected, let options):
        let menu = line.arrangedSubviews.last as! NSPopUpButton
        menu.selectItem(at: options.firstIndex { $0.action == selected } ?? 0)
      case .toggle(_, _, let value):
        let control = line.arrangedSubviews.last as! NSSwitch
        control.state = value ? .on : .off
      }
    }
    if old == nil {
      for group in next.groups { addGroup(group) }
    }
    if let last = next.rows.last, let line = rows[last.id] {
      stack.setCustomSpacing(Metrics.sectionSpacing, after: line)
    }
    for (key, chip) in chips {
      let visible = next.properties.contains(key)
      guard old?.properties.contains(key) != visible else { continue }
      chip.state = visible ? .on : .off
      chip.style(animated: animated)
    }
  }

  private func makeRow(_ row: Configuration.Row, at index: Int) -> NSStackView {
    let label: String
    let control: NSControl
    switch row {
    case .choice(_, let title, _, let options):
      label = title
      let popup = NSPopUpButton(frame: .zero, pullsDown: false)
      popup.isBordered = false
      popup.addItems(withTitles: options.map(\.title))
      popup.font = font
      control = popup
    case .toggle(_, let title, _):
      label = title
      control = NSSwitch()
    }
    control.setAccessibilityLabel(label)
    control.controlSize = .small
    control.target = self
    control.action = #selector(change)
    let text = NSTextField(labelWithString: label)
    text.font = font
    text.lineBreakMode = .byTruncatingTail
    text.setContentHuggingPriority(.defaultLow, for: .horizontal)
    let line = NSStackView(views: [text, control])
    line.alignment = .centerY
    line.widthAnchor.constraint(equalToConstant: width).isActive = true
    line.heightAnchor.constraint(equalToConstant: Metrics.rowHeight).isActive = true
    rows[row.id] = line
    stack.insertArrangedSubview(line, at: index)
    if index > 0 { stack.setCustomSpacing(Metrics.rowSpacing, after: stack.arrangedSubviews[index - 1]) }
    return line
  }

  private func addGroup(_ group: Configuration.Group) {
    let title = NSTextField(labelWithString: group.title)
    title.textColor = .secondaryLabelColor
    title.font = .systemFont(ofSize: font.pointSize, weight: .medium)
    title.widthAnchor.constraint(equalToConstant: width).isActive = true
    stack.addArrangedSubview(title)
    stack.setCustomSpacing(8, after: title)
    let flow = NSView()
    let gap = Metrics.chipSpacing
    let height = Metrics.chipHeight
    var x: CGFloat = 0
    var y: CGFloat = 0
    for key in group.keys {
      let text = key == .identifier ? "ID" : key == .created ? String(localized: "Created") : key.title
      let chip = PropertyChip(title: text, target: self, action: #selector(change))
      chip.setButtonType(.toggle)
      chip.isBordered = false
      chip.setAccessibilityRole(.checkBox)
      chip.setAccessibilityLabel(key.title)
      chip.font = font
      chip.wantsLayer = true
      chip.layer?.cornerRadius = height / 2
      chip.layer?.borderWidth = 1
      let length = min(width, ceil((text as NSString).size(withAttributes: [.font: font]).width) + 18)
      if x > 0 && x + length > width { x = 0; y += height + gap }
      let left = userInterfaceLayoutDirection == .rightToLeft ? width - x - length : x
      chip.frame = CGRect(x: left, y: y, width: length, height: height)
      flow.addSubview(chip)
      chips[key] = chip
      x += length + gap
    }
    for chip in flow.subviews { chip.frame.origin.y = y - chip.frame.minY }
    flow.widthAnchor.constraint(equalToConstant: width).isActive = true
    flow.heightAnchor.constraint(equalToConstant: y + height).isActive = true
    stack.addArrangedSubview(flow)
    stack.setCustomSpacing(Metrics.sectionSpacing, after: flow)
  }

  func measure() -> CGFloat {
    let height = ceil(stack.fittingSize.height)
    setFrameSize(CGSize(width: width, height: height))
    stack.frame = bounds
    return height
  }

  @objc private func change(_ sender: NSControl) {
    guard let configuration else { return }
    if let chip = sender as? PropertyChip, let key = chips.first(where: { $0.value === chip })?.key {
      send(.property(configuration.layout, key, chip.state == .on))
      return
    }
    guard let row = configuration.rows.first(where: { rows[$0.id]?.arrangedSubviews.last === sender }) else { return }
    switch row {
    case .toggle(let key, _, _): send(.toggle(key, (sender as! NSSwitch).state == .on))
    case .choice(_, _, _, let options):
      let index = (sender as! NSPopUpButton).indexOfSelectedItem
      if options.indices.contains(index) { send(options[index].action) }
    }
  }
}
