#if TASKS && os(macOS)
import AppKit

final class BoardFlipped: NSView {
  override var isFlipped: Bool { true }
}

final class BoardButton: NSButton {
  var click: () -> Void = {}
  private var tracking: NSTrackingArea?
  private var inside = false
  init(_ title: String, symbol: String? = nil, click: @escaping () -> Void) {
    self.click = click
    super.init(frame: .zero)
    self.title = title
    setAccessibilityLabel(title)
    font = .systemFont(ofSize: 12)
    alignment = .left
    isBordered = false
    lineBreakMode = .byTruncatingTail
    if let symbol {
      image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      imagePosition = title.isEmpty ? .imageOnly : .imageLeading
    }
    target = self
    action = #selector(activate)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic Board action") }
  @objc private func activate() { click() }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let region = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    tracking = region
    addTrackingArea(region)
  }
  override func mouseEntered(with event: NSEvent) { inside = true; needsDisplay = true }
  override func mouseExited(with event: NSEvent) { inside = false; needsDisplay = true }
  override func draw(_ dirtyRect: NSRect) {
    if inside || window?.firstResponder === self {
      NSColor.labelColor.withAlphaComponent(0.08).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
    super.draw(dirtyRect)
  }
}

@MainActor final class BoardPanel: NSObject, NSPopoverDelegate, NSSearchFieldDelegate {
  private let popup = NSPopover()
  private let root = BoardFlipped()
  private let list = NSScrollView()
  private let document = BoardFlipped()
  private let search = NSSearchField()
  private var actions: [BoardAction] = []
  private var history = [[BoardAction]]()
  private var dateSelected: ((Date?) -> Void)?
  private var width: CGFloat = 260
  var reload: (() -> [BoardAction])?
  var create: ((String) -> Void)?
  var closed: (() -> Void)?

  init(actions: [BoardAction], width: CGFloat, search placeholder: String? = nil) {
    self.actions = actions
    self.width = width
    super.init()
    if let placeholder {
      search.placeholderString = placeholder
      search.delegate = self
      search.frame = CGRect(x: 8, y: 8, width: width - 16, height: 24)
      root.addSubview(search)
    }
    list.drawsBackground = false
    list.hasVerticalScroller = true
    list.scrollerStyle = .overlay
    list.autohidesScrollers = true
    list.documentView = document
    root.addSubview(list)
    rebuild()
  }

  init(date: Date?, apply: @escaping (Date?) -> Void) {
    dateSelected = apply
    super.init()
    let picker = NSDatePicker()
    picker.datePickerStyle = .clockAndCalendar
    picker.datePickerElements = .yearMonthDay
    picker.dateValue = date ?? .now
    picker.drawsBackground = false
    picker.sizeToFit()
    width = max(266, picker.frame.width + 20)
    picker.frame.origin = CGPoint(x: (width - picker.frame.width) / 2, y: 74)
    picker.target = self
    picker.action = #selector(selectDate)
    root.addSubview(picker)
    search.placeholderString = "Type a date…"
    search.frame = CGRect(x: 10, y: 10, width: width - 20, height: 24)
    search.target = self
    search.action = #selector(parseDate)
    search.sendsWholeSearchString = true
    root.addSubview(search)
    let presets = HaruDatePreset.standardTaskPresets
    let step = (width - 20) / CGFloat(presets.count)
    for (i, preset) in presets.enumerated() {
      let button = BoardButton(preset.title) { [weak self] in
        if let date = preset.resolve(.now, .current) { self?.finish(date) }
      }
      button.alignment = .center
      button.frame = CGRect(x: 10 + CGFloat(i) * step, y: 40, width: step, height: 26)
      root.addSubview(button)
    }
    var bottom = picker.frame.maxY + 8
    if date != nil {
      let clear = BoardButton("Clear date", symbol: "xmark.circle") { [weak self] in self?.finish(nil) }
      clear.frame = CGRect(x: 10, y: bottom, width: width - 20, height: 26)
      root.addSubview(clear)
      bottom += 28
    }
    root.frame.size = CGSize(width: width, height: bottom + 6)
  }

  @objc private func selectDate(_ sender: NSDatePicker) { finish(sender.dateValue) }
  @objc private func parseDate() {
    let text = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    guard let result = HaruDateInputParser.parseDetailed(text, reference: .now, calendar: .current) else {
      search.textColor = .systemRed
      NSSound.beep()
      return
    }
    finish(result.date)
  }
  private func finish(_ date: Date?) {
    let apply = dateSelected
    close()
    apply?(date.map { Calendar.current.startOfDay(for: $0) })
  }

  func controlTextDidChange(_ obj: Notification) { rebuild() }
  private func rebuild() {
    document.subviews.forEach { $0.removeFromSuperview() }
    let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    var items = actions.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
    if let create, !query.isEmpty && !items.contains(where: { $0.title.caseInsensitiveCompare(query) == .orderedSame }) {
      items.append(BoardAction("Create “\(query)”", "plus") { create(query) })
    }
    let start: CGFloat = search.superview == nil ? 6 : 38
    if !history.isEmpty {
      items.insert(BoardAction("Back", "chevron.left") { [weak self] in
        guard let self, let previous = self.history.popLast() else { return }
        self.actions = previous
        self.rebuild()
      }, at: 0)
    }
    let height = CGFloat(max(1, items.count)) * 28
    let visible = min(height, 440)
    root.frame.size = CGSize(width: width, height: start + visible + 6)
    list.frame = CGRect(x: 6, y: start, width: width - 12, height: visible)
    document.frame = CGRect(x: 0, y: 0, width: width - 12, height: height)
    for (index, item) in items.enumerated() {
      let back = index == 0 && !history.isEmpty
      let button = BoardButton(item.title, symbol: item.symbol) { [weak self] in
        guard let self else { return }
        if back { item.run(); return }
        if !item.children.isEmpty {
          self.history.append(self.actions)
          self.actions = item.children
          self.rebuild()
        } else if let reload = self.reload {
          item.run()
          self.actions = reload()
          self.rebuild()
        } else {
          self.close()
          item.run()
        }
      }
      button.isEnabled = item.enabled
      button.frame = CGRect(x: 4, y: CGFloat(index) * 28, width: width - 20, height: 26)
      if !item.children.isEmpty {
        let arrow = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)!)
        arrow.frame = CGRect(x: width - 40, y: 6, width: 12, height: 14)
        button.addSubview(arrow)
      }
      document.addSubview(button)
    }
    list.contentView.scroll(to: .zero)
    if popup.isShown { popup.contentSize = root.frame.size }
  }

  func show(from view: NSView, rect: CGRect) {
    guard view.window != nil else { return }
    let controller = NSViewController()
    controller.view = root
    popup.contentViewController = controller
    popup.contentSize = root.frame.size
    popup.delegate = self
    popup.behavior = .transient
    popup.show(relativeTo: rect, of: view, preferredEdge: .maxY)
    if search.superview != nil { root.window?.makeFirstResponder(search) }
  }
  func popoverDidClose(_ notification: Notification) { close() }
  func close() {
    popup.delegate = nil
    if popup.isShown { popup.close() }
    let done = closed
    closed = nil
    done?()
  }
}
#endif
