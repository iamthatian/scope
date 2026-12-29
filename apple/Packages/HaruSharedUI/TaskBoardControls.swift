#if TASKS && os(macOS)
import AppKit

func boardPath(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
  CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

@MainActor func boardPreview(_ task: Todo) -> NSImage {
  let closed = task.completed != nil || task.canceled != nil
  let text = NSMutableAttributedString(string: task.name, attributes: [
    .font: NSFont.systemFont(ofSize: 13.5, weight: .medium),
    .foregroundColor: closed || task.title.isEmpty ? NSColor.secondaryLabelColor : NSColor.labelColor])
  if closed { text.addAttribute(.strikethroughStyle, value: 1, range: NSRange(location: 0, length: text.length)) }
  let duration = task.duration.map { NSAttributedString(string: "\($0)m", attributes: [
    .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor]) }
  let extra = duration.map { ceil($0.size().width) + 8 } ?? 0
  let width = min(240, max(120, ceil(text.size().width) + 47 + extra))
  let symbol = task.canceled != nil ? "xmark.circle" : closed ? "checkmark.circle.fill" : "circle"
  let color = task.completed != nil ? boardColor(Kind.tasks.tint) : task.canceled != nil ? NSColor.secondaryLabelColor
    : task.priority == 3 ? boardColor(HaruColors.priorityHigh) : task.priority == 2 ? boardColor(HaruColors.priorityMedium)
    : task.priority == 1 ? boardColor(HaruColors.priorityLow) : NSColor.secondaryLabelColor
  let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(
    NSImage.SymbolConfiguration(pointSize: 14, weight: .medium).applying(.init(paletteColors: [color])).applying(.preferringMonochrome()))
  let paper = boardColor(HaruColors.surfaceBase)
  return NSImage(size: CGSize(width: width + 20, height: 51), flipped: true) { area in
    let box = NSBezierPath(roundedRect: area.insetBy(dx: 10, dy: 10), xRadius: 7, yRadius: 7)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowOffset = CGSize(width: 0, height: -3)
    shadow.shadowBlurRadius = 8
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
    shadow.set()
    paper.withAlphaComponent(0.95).setFill()
    box.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSColor.labelColor.withAlphaComponent(0.14).setStroke()
    box.lineWidth = 0.8
    box.stroke()
    image?.draw(in: CGRect(x: 21, y: 17, width: 17, height: 17))
    text.draw(with: CGRect(x: 46, y: 17, width: width - 47 - extra, height: 17),
      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    duration?.draw(at: CGPoint(x: width - extra + 7, y: 19))
    return true
  }
}

final class BoardGap: NSView {
  override func draw(_ dirtyRect: NSRect) {
    let tint = boardColor(Kind.tasks.tint)
    let box = NSBezierPath(roundedRect: CGRect(x: 4, y: 0, width: max(0, bounds.width - 20),
      height: bounds.height), xRadius: 7, yRadius: 7)
    tint.withAlphaComponent(0.075).setFill()
    box.fill()
    tint.withAlphaComponent(0.35).setStroke()
    box.stroke()
    tint.setFill()
    NSBezierPath(roundedRect: CGRect(x: 0, y: 5, width: 2.5, height: 20), xRadius: 1, yRadius: 1).fill()
  }
}

final class BoardEmpty: NSVisualEffectView {
  var clear: () -> Void = {}
  override init(frame: CGRect) {
    super.init(frame: frame)
    wantsLayer = true
    layer?.cornerRadius = 12
    blendingMode = .withinWindow
    let title = NSTextField(labelWithString: "No matching tasks")
    title.font = .systemFont(ofSize: 15, weight: .medium)
    title.alignment = .center
    title.frame = CGRect(x: 0, y: 80, width: 280, height: 20)
    addSubview(title)
    let detail = NSTextField(labelWithString: "No tasks match the current filters.")
    detail.textColor = .secondaryLabelColor
    detail.alignment = .center
    detail.frame = CGRect(x: 0, y: 54, width: 280, height: 20)
    addSubview(detail)
    let button = NSButton(title: "Clear filters", target: self, action: #selector(resetFilters))
    button.frame = CGRect(x: 70, y: 16, width: 140, height: 28)
    addSubview(button)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic empty state") }
  @objc private func resetFilters() { clear() }
}

struct BoardHidden {
  let columns: [TaskBoardColumn]
  let counts: [String: Int]
  let expanded: Bool
  let toggle: () -> Void
  let show: (String) -> Void

  final class Drawer: NSView {
    override var isFlipped: Bool { true }
    private let scroll = NSScrollView()
    private let document = BoardFlipped()
    private var toggle: BoardButton?
    func configure(_ model: BoardHidden) {
      if scroll.superview == nil {
        scroll.documentView = document
        scroll.drawsBackground = false
        addSubview(scroll)
      }
      toggle?.removeFromSuperview()
      let button = BoardButton("Hidden columns  \(model.columns.count)",
        symbol: model.expanded ? "chevron.down" : "chevron.right", click: model.toggle)
      button.font = .systemFont(ofSize: 13, weight: .bold)
      button.frame = CGRect(x: 10, y: 10, width: bounds.width - 20, height: 28)
      addSubview(button)
      toggle = button
      scroll.isHidden = !model.expanded
      scroll.frame = CGRect(x: 10, y: 50, width: bounds.width - 20, height: max(0, bounds.height - 60))
      document.subviews.forEach { $0.removeFromSuperview() }
      document.frame.size = CGSize(width: scroll.frame.width, height: CGFloat(model.columns.count) * 45)
      for (i, c) in model.columns.enumerated() {
        let item = BoardButton(c.title + "   " + String(model.counts[c.id] ?? 0), symbol: c.stage?.symbol) { model.show(c.id) }
        item.haruTip = HaruTooltipContent(title: "Show column")
        item.frame = CGRect(x: 0, y: CGFloat(i) * 45, width: document.frame.width, height: 36)
        item.wantsLayer = true
        item.layer?.cornerRadius = 8
        item.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
        let eye = NSImageView(image: NSImage(systemSymbolName: "eye", accessibilityDescription: "Show column")!)
        eye.frame = CGRect(x: item.frame.width - 26, y: 10, width: 16, height: 16)
        item.addSubview(eye)
        document.addSubview(item)
      }
    }
  }
}

final class BoardComposer: NSView, NSTextFieldDelegate {
  private let w: TaskList
  private var destination: TaskCreationContext
  private let dismiss: () -> Void
  private let field = NSTextField()
  private let calendar = BoardButton("", symbol: "calendar") {}
  private let more = BoardButton("", symbol: "chevron.down") {}
  private var panel: BoardPanel?
  private var monitor: Any?
  private var planned: Date? {
    didSet {
      calendar.image = NSImage(systemSymbolName: planned == nil ? "calendar" : "calendar.badge.checkmark",
        accessibilityDescription: "Planned date")
      calendar.contentTintColor = planned == nil ? .secondaryLabelColor : boardColor(Kind.tasks.tint)
    }
  }
  private var today: Date? { w.scope == .today && w.group.isEmpty ? Calendar.current.startOfDay(for: .now) : nil }
  init(w: TaskList, context: TaskCreationContext, dismiss: @escaping () -> Void) {
    self.w = w
    destination = context
    self.dismiss = dismiss
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 9
    layer?.borderWidth = 1
    layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.015).cgColor
    layer?.borderColor = boardColor(Kind.tasks.tint).cgColor
    let plus = NSImageView(image: NSImage(systemSymbolName: "plus", accessibilityDescription: nil)!)
    plus.frame = CGRect(x: 12, y: 12, width: 14, height: 14)
    plus.contentTintColor = .secondaryLabelColor
    addSubview(plus)
    field.placeholderString = "Add task"
    field.isBordered = false
    field.focusRingType = .none
    field.drawsBackground = false
    field.font = .systemFont(ofSize: 14)
    field.delegate = self
    field.target = self
    field.action = #selector(submit)
    addSubview(field)
    planned = today
    calendar.setAccessibilityLabel("Planned date")
    calendar.click = { [weak self] in self?.chooseDate() }
    more.setAccessibilityLabel("New task")
    more.click = { [weak self] in self?.expand() }
    addSubview(calendar)
    addSubview(more)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic Board composer") }
  override func layout() {
    super.layout()
    field.frame = CGRect(x: 34, y: 10, width: max(0, bounds.width - 92), height: 18)
    calendar.frame = CGRect(x: bounds.width - 54, y: 8, width: 22, height: 22)
    more.frame = CGRect(x: bounds.width - 29, y: 8, width: 18, height: 22)
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
    guard window != nil else { endEditingSession(); return }
    DispatchQueue.main.async { [weak self] in self?.focus() }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
      if let self, self.window === event.window, self.panel == nil, self.w.layout == .board,
        !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
        DispatchQueue.main.async { [weak self] in self?.dismiss() }
      }
      return event
    }
  }
  private func focus() { window?.makeFirstResponder(field) }
  override func mouseDown(with event: NSEvent) { focus() }
  func endEditingSession() {
    panel?.close()
    if window?.firstResponder === field.currentEditor(), field.currentEditor() != nil { window?.makeFirstResponder(nil) }
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) { dismiss(); return true }
    return false
  }
  @objc private func submit() {
    destination.planned = planned?.timeIntervalSinceReferenceDate
    if w.createInlineTask(field.stringValue, context: destination) {
      field.stringValue = ""
      planned = today
      focus()
    }
  }
  private func chooseDate() {
    let host = BoardPanel(date: planned) { [weak self] in self?.planned = $0 }
    host.closed = { [weak self] in self?.panel = nil; self?.focus() }
    panel = host
    host.show(from: calendar, rect: calendar.bounds)
  }
  private func expand() {
    destination.planned = planned?.timeIntervalSinceReferenceDate
    destination.initialTitle = field.stringValue
    dismiss()
    w.openComposer(destination)
  }
}

final class BoardSettings: NSView {
  private weak var model: TaskList?
  private let modes = ["Status", "Section", "Priority", "Project", "Tag", "Milestone"]
  private let lanes = ["None", "Priority", "Project"]
  private let grouping = HaruBoardPopup(frame: .zero)
  private let lane = HaruBoardPopup(frame: .zero)
  private let hiddenColumns = NSSwitch()
  private var checks: [NSButton] = []
  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize { NSSize(width: 310, height: 316) }

  override init(frame: NSRect) {
    super.init(frame: frame)
    func label(_ title: String, _ y: CGFloat) {
      let text = NSTextField(labelWithString: title)
      text.font = .systemFont(ofSize: 12)
      text.textColor = .secondaryLabelColor
      text.frame = NSRect(x: 12, y: y, width: 220, height: 18)
      addSubview(text)
    }
    grouping.options = modes.map { Kind.tasks.groupingDisplayName($0) }
    lane.options = lanes
    grouping.tip = String(localized: "Columns")
    grouping.onChange = { [weak self] index in
      guard let self, self.modes.indices.contains(index) else { return }
      self.model?.boardGrouping = self.modes[index]
    }
    lane.tip = String(localized: "Group cards")
    lane.onChange = { [weak self] index in
      guard let self, self.lanes.indices.contains(index) else { return }
      self.model?.boardLanes = self.lanes[index]
    }
    for (i, control) in [grouping, lane].enumerated() {
      let title = i == 0 ? "Columns" : "Group cards"
      let y = CGFloat(12 + i * 34)
      label(title, y + 4)
      control.frame = NSRect(x: 98, y: y, width: 200, height: 26)
      addSubview(control)
    }
    for y in [80, 119] {
      let line = NSBox(frame: NSRect(x: 12, y: y, width: 286, height: 1))
      line.boxType = .separator
      addSubview(line)
    }
    label("Show hidden and archived", 92)
    hiddenColumns.controlSize = .mini
    hiddenColumns.setAccessibilityLabel("Show hidden and archived")
    hiddenColumns.frame = NSRect(x: 263, y: 90, width: 35, height: 20)
    hiddenColumns.target = self
    hiddenColumns.action = #selector(change)
    addSubview(hiddenColumns)
    label("Card properties", 130)
    for (i, key) in TaskPropertyKey.allCases.enumerated() {
      let button = NSButton(checkboxWithTitle: key.title, target: self, action: #selector(change))
      button.tag = i
      button.font = .systemFont(ofSize: 12)
      button.frame = NSRect(x: 12 + i % 2 * 146, y: 153 + i / 2 * 22, width: 142, height: 19)
      addSubview(button)
      checks.append(button)
    }
  }
  required init?(coder: NSCoder) { fatalError("Programmatic Board settings") }

  func configure(_ w: TaskList) {
    model = w
    grouping.selection = modes.firstIndex(of: w.boardGrouping) ?? 0
    lane.selection = lanes.firstIndex(of: w.boardLanes) ?? 0
    hiddenColumns.state = w.boardHidden ? .on : .off
    for button in checks {
      button.state = w.boardProperties.contains(TaskPropertyKey.allCases[button.tag]) ? .on : .off
    }
  }

  @objc private func change(_ sender: NSControl) {
    guard let w = model else { return }
    if sender === hiddenColumns { w.boardHidden = hiddenColumns.state == .on }
    else if let button = sender as? NSButton {
      let key = TaskPropertyKey.allCases[button.tag]
      if button.state == .on { w.boardProperties.insert(key) } else { w.boardProperties.remove(key) }
    }
  }
}
#endif
