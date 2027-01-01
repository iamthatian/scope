#if TASKS && os(macOS)
import AppKit

func boardPath(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
  CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

/// Fallback only: callers should snapshot the actual source presentation with
/// `NativeDragPreview.snapshot(of:)`. When no live view exists (an offscreen or
/// not-yet-mounted card), draw the same card anatomy used by the board: status
/// glyph, title and metadata on a full-width card, never a compact title pill.
@MainActor func boardPreview(_ task: Todo) -> NSImage {
  NativeDragPreview.recordFallback()
  let card = BoardPreviewCard(task: task)
  let scale = NSScreen.main?.backingScaleFactor ?? 2
  return NativeDragPreview.snapshot(of: card, padding: 10, cornerRadius: 10,
    surface: boardColor(HaruColors.surfaceBase),
    outline: NSColor.labelColor.withAlphaComponent(0.08),
    shadow: true, scale: scale, appearance: NSApp.effectiveAppearance)
    ?? NSImage(size: card.contentSize)
}

/// Offscreen reconstruction of a board card used only when a live card view is
/// unavailable. Coordinates are flipped (top-left origin) like `BoardFace.Face`.
@MainActor private final class BoardPreviewCard: NSView {
  private final class ContentSize: NSObject {
    var value = CGSize(width: 280, height: 52)
  }
  private let content = ContentSize()
  private let title: NSMutableAttributedString
  private let meta: NSAttributedString
  private let titleHeight: CGFloat
  private let metaHeight: CGFloat
  private let symbol: NSImage?
  private let priority: NSImage?
  private let lead: CGFloat
  var contentSize: CGSize { content.value }

  init(task: Todo) {
    let closed = task.completed != nil || task.canceled != nil
    let font = NSFont.systemFont(ofSize: 13.5, weight: .medium)
    let title = NSMutableAttributedString(string: task.name, attributes: [
      .font: font,
      .foregroundColor: closed || task.title.isEmpty ? NSColor.secondaryLabelColor : NSColor.labelColor])
    if closed {
      title.addAttribute(.strikethroughStyle, value: 1, range: NSRange(location: 0, length: title.length))
    }
    self.title = title
    priority = task.priority.map { TaskGlyphImages.priority(TaskPriorityGlyph(priority: $0), size: 14) }
    lead = priority == nil ? 0 : 20
    let titleWidth: CGFloat = 280 - 38 - lead - 14
    let measured = ceil(title.boundingRect(with: CGSize(width: titleWidth, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine]).height)
    let lineHeight = ceil(font.ascender - font.descender)
    titleHeight = min(measured, lineHeight * 3)
    var parts = [String]()
    if let minutes = task.estimate { parts.append("\(minutes)m") }
    if let date = task.taskDate { parts.append(date.label) }
    if let created = task.created {
      parts.append(String(localized: "Created") + " " + created.formatted(date: .abbreviated, time: .omitted))
    }
    let meta = NSAttributedString(string: parts.joined(separator: " · "), attributes: [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
      .foregroundColor: NSColor.secondaryLabelColor])
    self.meta = meta
    metaHeight = parts.isEmpty ? 0 : ceil(meta.size().height)
    let symbolName: String
    let tint: NSColor
    if task.canceled != nil {
      symbolName = "xmark.circle"; tint = .secondaryLabelColor
    } else if closed {
      symbolName = "checkmark.circle.fill"; tint = boardColor(Kind.tasks.tint)
    } else {
      symbolName = "circle"
      tint = .secondaryLabelColor
    }
    symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?.withSymbolConfiguration(
      NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
        .applying(.init(paletteColors: [tint])).applying(.preferringMonochrome()))
    super.init(frame: .zero)
    let height = max(52, 12 + titleHeight + (metaHeight > 0 ? 8 + metaHeight : 0) + 12)
    content.value = CGSize(width: 280, height: ceil(height))
    frame = CGRect(origin: .zero, size: content.value)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic board preview") }

  override var isFlipped: Bool { true }

  override func draw(_ dirtyRect: NSRect) {
    priority?.draw(in: CGRect(x: 14, y: 13, width: 14, height: 14), from: .zero,
      operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    symbol?.draw(in: CGRect(x: 14 + lead, y: 11, width: 17, height: 17), from: .zero,
      operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    let titleWidth = bounds.width - 38 - lead - 14
    title.draw(with: CGRect(x: 38 + lead, y: 11, width: titleWidth, height: titleHeight),
      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    if meta.length > 0 {
      meta.draw(with: CGRect(x: 38 + lead, y: 11 + titleHeight + 8, width: titleWidth, height: metaHeight),
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
  }
}

final class BoardGap: NSView {
  var cornerRadius: CGFloat = 10

  override func draw(_ dirtyRect: NSRect) {
    let tint = boardColor(Kind.tasks.tint)
    let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
      xRadius: cornerRadius, yRadius: cornerRadius)
    tint.withAlphaComponent(0.075).setFill()
    box.fill()
    tint.withAlphaComponent(0.28).setStroke()
    box.lineWidth = 0.75
    box.stroke()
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
  private let completion = TaskCompletionController()
  private var panel: BoardPanel?
  private var monitor: Any?
  private var selectedDate: TaskDate? {
    didSet {
      calendar.image = NSImage(systemSymbolName: selectedDate == nil ? "calendar" : "calendar.badge.checkmark",
        accessibilityDescription: "Due date")
      calendar.contentTintColor = selectedDate == nil ? .secondaryLabelColor : boardColor(Kind.tasks.tint)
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
    selectedDate = today.map { TaskDate($0) }
    calendar.setAccessibilityLabel("Due date")
    calendar.click = { [weak self] in self?.chooseDate() }
    more.setAccessibilityLabel("New task")
    more.click = { [weak self] in self?.expand() }
    addSubview(calendar)
    addSubview(more)
    completion.configure(library: w, excludingTaskID: nil, enableDuplicates: false) { [weak self] action in
      guard let self else { return nil }
      return TaskCompletionController.prepareAction(
        action, from: self.destination,
        apply: { [weak self] context in
          guard let self else { return }
          self.destination = context
          self.selectedDate = context.taskDate
        }, in: self.w)
    }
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
    completion.dismiss()
    panel?.close()
    if window?.firstResponder === field.currentEditor(), field.currentEditor() != nil { window?.makeFirstResponder(nil) }
  }
  func controlTextDidChange(_ obj: Notification) {
    completion.handleTextFieldChange(field)
  }
  func controlTextDidEndEditing(_ obj: Notification) {
    completion.titleFieldDidEndEditing()
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    if completion.handleTextFieldCommand(commandSelector, textView: textView) { return true }
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) { dismiss(); return true }
    return false
  }
  @objc private func submit() {
    completion.dismiss()
    destination.taskDate = selectedDate
    if w.createInlineTask(field.stringValue, context: destination) {
      field.stringValue = ""
      selectedDate = today.map { TaskDate($0) }
      focus()
    }
  }
  private func chooseDate() {
    let host = BoardPanel(date: selectedDate) { [weak self] in self?.selectedDate = $0 }
    host.closed = { [weak self] in self?.panel = nil; self?.focus() }
    panel = host
    host.show(from: calendar, rect: calendar.bounds)
  }
  private func expand() {
    destination.taskDate = selectedDate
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
    for (i, key) in TaskPropertyKey.displayKeys.enumerated() {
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
      button.state = w.boardProperties.contains(TaskPropertyKey.displayKeys[button.tag]) ? .on : .off
    }
  }

  @objc private func change(_ sender: NSControl) {
    guard let w = model else { return }
    if sender === hiddenColumns { w.boardHidden = hiddenColumns.state == .on }
    else if let button = sender as? NSButton {
      let key = TaskPropertyKey.displayKeys[button.tag]
      if button.state == .on { w.boardProperties.insert(key) } else { w.boardProperties.remove(key) }
    }
  }
}
#endif
