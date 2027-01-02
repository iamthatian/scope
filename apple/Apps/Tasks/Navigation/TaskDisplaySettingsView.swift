import AppKit

private typealias Configuration = TaskDisplayConfiguration

final class TaskDisplaySettingsView: NSView {
  override var isFlipped: Bool { true }
  private let stack = NSStackView()
  private let send: (TaskDisplayConfiguration.Action) -> Void
  private var rows: [Configuration.ID: NSStackView] = [:]
  private var chips: [TaskPropertyKey: HaruNativePropertyChip] = [:]
  private var configuration: Configuration?
  private var measuredRows: [Configuration.ID] = []
  private let width: CGFloat
  private let font = HaruTypography.menuAction

  init(width: CGFloat, send: @escaping (TaskDisplayConfiguration.Action) -> Void) {
    self.width = width
    self.send = send
    super.init(frame: CGRect(x: 0, y: 0, width: width, height: 0))
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = HaruMetrics.Menu.padding / 2
    stack.detachesHiddenViews = false
    addSubview(stack)
  }
  required init?(coder: NSCoder) { fatalError() }

  func apply(_ next: TaskDisplayConfiguration, animated: Bool) {
    guard next != configuration else { return }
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
        let menu = line.arrangedSubviews.last as! HaruBoardPopup
        menu.selection = options.firstIndex { $0.action == selected } ?? 0
      case .toggle(_, _, let value):
        let control = line.arrangedSubviews.last as! HaruNativeSwitch
        control.state = value ? .on : .off
        control.refresh(animated: animated)
      }
    }
    if old == nil {
      for group in next.groups { addGroup(group) }
    }
    if let last = next.rows.last, let line = rows[last.id] {
      stack.setCustomSpacing(HaruMetrics.Menu.sectionSpacing, after: line)
    }
    for (key, chip) in chips {
      let visible = next.properties.contains(key)
      guard old?.properties.contains(key) != visible else { continue }
      chip.state = visible ? .on : .off
      chip.setAccessibilityValue(visible ? 1 : 0)
      chip.style(animated: animated)
    }
  }

  private func makeRow(_ row: Configuration.Row, at index: Int) -> NSStackView {
    let line: NSStackView
    switch row {
    case .choice(_, let title, _, let options):
      let popup = HaruBoardPopup(frame: .zero)
      popup.options = options.map(\.title)
      popup.tip = title
      popup.widthAnchor.constraint(equalToConstant: floor(width * 0.55)).isActive = true
      popup.onChange = { [weak self] index in
        guard options.indices.contains(index) else { return }
        self?.send(options[index].action)
      }
      let text = NSTextField(labelWithString: title)
      text.font = font
      text.textColor = HaruColors.menuText
      text.lineBreakMode = .byTruncatingTail
      text.setContentHuggingPriority(.defaultLow, for: .horizontal)
      line = NSStackView(views: [text, popup])
      line.distribution = .fill
      line.spacing = HaruMetrics.Menu.iconTextSpacing
    case .toggle(_, let title, _):
      let control = HaruNativeSwitch(label: title, accent: HaruColors.accent)
      control.font = HaruTypography.menuAction
      control.target = self
      control.action = #selector(change)
      control.widthAnchor.constraint(equalToConstant: width).isActive = true
      line = NSStackView(views: [control])
    }
    line.alignment = .centerY
    line.widthAnchor.constraint(equalToConstant: width).isActive = true
    line.heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.rowHeight).isActive = true
    rows[row.id] = line
    stack.insertArrangedSubview(line, at: index)
    if index > 0 { stack.setCustomSpacing(HaruMetrics.Menu.padding / 2, after: stack.arrangedSubviews[index - 1]) }
    return line
  }

  private func addGroup(_ group: Configuration.Group) {
    let title = NSTextField(labelWithString: group.title)
    title.textColor = HaruColors.menuSecondaryText
    title.font = HaruTypography.menuSection
    title.widthAnchor.constraint(equalToConstant: width).isActive = true
    stack.addArrangedSubview(title)
    stack.setCustomSpacing(HaruMetrics.Menu.padding, after: title)
    let flow = BoardFlipped()
    let gap = HaruMetrics.Menu.padding / 2
    let height = HaruMetrics.minHitTarget
    var x: CGFloat = 0
    var y: CGFloat = 0
    for key in group.keys {
      let text = key == .identifier ? "ID" : key == .created ? String(localized: "Created") : key.title
      let chip = HaruNativePropertyChip(title: text, target: self, action: #selector(change))
      chip.setButtonType(.toggle)
      chip.isBordered = false
      chip.lineBreakMode = .byTruncatingTail
      chip.setAccessibilityRole(.checkBox)
      chip.setAccessibilityLabel(key.title)
      chip.font = font
      chip.wantsLayer = true
      chip.layer?.cornerRadius = height / 2
      chip.layer?.borderWidth = HaruMetrics.borderWidth
      let length = min(width, ceil((text as NSString).size(withAttributes: [.font: font]).width)
        + HaruMetrics.Menu.rowInset * 2)
      if x > 0 && x + length > width { x = 0; y += height + gap }
      let left = userInterfaceLayoutDirection == .rightToLeft ? width - x - length : x
      chip.frame = CGRect(x: left, y: y, width: length, height: height)
      flow.addSubview(chip)
      chips[key] = chip
      x += length + gap
    }
    flow.widthAnchor.constraint(equalToConstant: width).isActive = true
    flow.heightAnchor.constraint(equalToConstant: y + height).isActive = true
    stack.addArrangedSubview(flow)
    stack.setCustomSpacing(HaruMetrics.Menu.sectionSpacing, after: flow)
  }

  func measure() -> CGFloat {
    let ids = configuration?.rows.map(\.id) ?? []
    if measuredRows == ids { return frame.height }
    measuredRows = ids
    let height = ceil(stack.fittingSize.height)
    setFrameSize(CGSize(width: width, height: height))
    stack.frame = bounds
    return height
  }

  @objc private func change(_ sender: NSControl) {
    guard let configuration else { return }
    if let chip = sender as? HaruNativePropertyChip, let key = chips.first(where: { $0.value === chip })?.key {
      send(.property(configuration.layout, key, chip.state == .on))
      return
    }
    guard let toggle = sender as? HaruNativeSwitch,
      case .toggle(let key, _, _) = configuration.rows.first(where: { rows[$0.id]?.arrangedSubviews.last === toggle })
    else { return }
    send(.toggle(key, toggle.state == .on))
  }
}
