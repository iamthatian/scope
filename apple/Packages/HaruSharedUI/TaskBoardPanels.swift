#if TASKS && os(macOS)
import AppKit
import SwiftUI

final class BoardFlipped: NSView {
  override var isFlipped: Bool { true }
}

final class BoardButton: NSButton {
  var click: () -> Void = {}
  var showsHoverBackground = true
  var haruTip: HaruTooltipContent? {
    didSet {
      if inside {
        if let haruTip { _ = haruRequestTooltip(id: tipID, content: haruTip, in: bounds) }
        else { haruExitTooltip(id: tipID) }
      }
    }
  }
  private let tipID = UUID()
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
  @objc private func activate() {
    guard window?.interaction.permits(.activate, self) != false else { return }
    click()
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let region = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    tracking = region
    addTrackingArea(region)
  }
  override func mouseEntered(with event: NSEvent) {
    guard window?.interaction.permits(.hover, self) == true else { return }
    inside = true
    needsDisplay = true
    if let haruTip { _ = haruRequestTooltip(id: tipID, content: haruTip, in: bounds) }
  }
  override func mouseExited(with event: NSEvent) {
    inside = false
    needsDisplay = true
    haruExitTooltip(id: tipID)
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if let window {
      NotificationCenter.default.removeObserver(self, name: InteractionContext.ownershipChanged, object: window)
    }
    if let newWindow {
      NotificationCenter.default.addObserver(self, selector: #selector(ownershipChanged),
        name: InteractionContext.ownershipChanged, object: newWindow)
    }
    if window != nil, newWindow == nil {
      inside = false
      haruInvalidateTooltip(id: tipID)
    }
    super.viewWillMove(toWindow: newWindow)
  }
  @objc private func ownershipChanged() {
    guard inside, window?.interaction.permits(.hover, self) != true else { return }
    inside = false
    needsDisplay = true
    haruInvalidateTooltip(id: tipID)
  }
  override func draw(_ dirtyRect: NSRect) {
    if showsHoverBackground && (inside || window?.firstResponder === self) {
      NSColor.labelColor.withAlphaComponent(0.08).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
    }
    super.draw(dirtyRect)
  }
}

final class BoardPanelSurface: NSView {
  var onKeyDown: ((NSEvent) -> Bool)?
  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  override var acceptsFirstResponder: Bool { onKeyDown != nil }
  override func keyDown(with event: NSEvent) {
    if onKeyDown?(event) == true { return }
    super.keyDown(with: event)
  }
  override func updateLayer() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = NSColor(HaruColors.surfacePopover).cgColor
    }
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
}

/// Wraps an AppKit settings panel in Haru's popover surface for native popovers.
@MainActor func boardPopoverSurface(_ view: NSView) -> BoardPanelSurface {
  let surface = BoardPanelSurface(frame: view.frame)
  surface.wantsLayer = true
  surface.layerContentsRedrawPolicy = .onSetNeedsDisplay
  surface.needsDisplay = true
  view.frame = surface.bounds
  view.autoresizingMask = [.width, .height]
  surface.addSubview(view)
  return surface
}

private final class BoardMenuItem: NSButton {
  var click: () -> Void = {}
  var onHover: (() -> Void)?
  var keyboardHighlighted = false {
    didSet { if oldValue != keyboardHighlighted { needsDisplay = true } }
  }
  private let symbolName: String?
  private let symbolTint: NSColor?
  private let priorityGlyph: TaskPriorityGlyph?
  private let showsSelection: Bool
  private let showsSubmenuArrow: Bool
  private var tracking: NSTrackingArea?

  init(_ title: String, symbol: String? = nil, symbolTint: NSColor? = nil,
    selected: Bool = false, glyph: TaskPriorityGlyph? = nil,
    submenu: Bool = false, click: @escaping () -> Void) {
    self.click = click
    showsSubmenuArrow = submenu
    priorityGlyph = glyph
    showsSelection = selected || symbol == "checkmark"
    self.symbolName = (symbol != nil && symbol != "checkmark") ? symbol : nil
    self.symbolTint = symbolTint
    super.init(frame: .zero)
    self.title = title
    setAccessibilityLabel(title)
    setAccessibilitySelected(showsSelection)
    isBordered = false
    setButtonType(.momentaryChange)
    font = .systemFont(ofSize: HaruMetrics.Menu.textSize)
    wantsLayer = true
    layer?.cornerRadius = HaruMetrics.Menu.rowRadius
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    target = self
    action = #selector(activate)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic Board menu row") }
  @objc private func activate() { click() }
  override var isFlipped: Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let region = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    tracking = region
    addTrackingArea(region)
  }
  override func mouseEntered(with event: NSEvent) {
    onHover?()
  }
  override func draw(_ dirtyRect: NSRect) {
    layer?.backgroundColor = keyboardHighlighted ? NSColor(HaruColors.surfaceHover).cgColor : nil
    let enabled = isEnabled
    let inset = HaruMetrics.Menu.rowInset
    let side = HaruMetrics.Menu.iconSize
    var x = inset
    if let priorityGlyph {
      let image = TaskGlyphImages.priority(priorityGlyph, size: side)
      image.draw(in: CGRect(x: x, y: (bounds.height - side) / 2, width: side, height: side),
        from: .zero, operation: .sourceOver, fraction: enabled ? 1 : 0.35,
        respectFlipped: true, hints: nil)
      x += HaruMetrics.Menu.iconColumn
    } else if let symbolName {
      let tint = symbolTint ?? NSColor(HaruColors.textPrimary)
      let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        .applying(.init(paletteColors: [tint]))
      if let symbolImage = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
        .withSymbolConfiguration(config) {
        let size = symbolImage.size
        symbolImage.draw(
          in: CGRect(x: x + (side - size.width) / 2, y: (bounds.height - size.height) / 2,
            width: size.width, height: size.height),
          from: .zero, operation: .sourceOver, fraction: enabled ? (symbolTint != nil ? 1.0 : 0.82) : 0.35,
          respectFlipped: true, hints: nil)
      }
      x += HaruMetrics.Menu.iconColumn
    }
    let rtl = userInterfaceLayoutDirection == .rightToLeft && window is HaruMenuPanel
    let arrowSpace: CGFloat = showsSubmenuArrow || showsSelection ? HaruMetrics.Menu.iconColumn : 0
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    paragraph.alignment = rtl ? .right : .left
    let attrs: [NSAttributedString.Key: Any] = [
      .font: font ?? NSFont.systemFont(ofSize: HaruMetrics.Menu.textSize),
      .foregroundColor: enabled ? NSColor(HaruColors.textPrimary) : NSColor(HaruColors.textPrimary).withAlphaComponent(0.42),
      .paragraphStyle: paragraph,
    ]
    let textHeight = ceil((title as NSString).size(withAttributes: attrs).height)
    let textRect = CGRect(x: rtl ? inset + arrowSpace : x, y: round((bounds.height - textHeight) / 2),
      width: max(0, bounds.width - x - inset - arrowSpace), height: textHeight)
    (title as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
      attributes: attrs)
    if showsSubmenuArrow,
      let arrow = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
        .withSymbolConfiguration(
          NSImage.SymbolConfiguration(pointSize: 10, weight: .semibold)
            .applying(.init(paletteColors: [NSColor(HaruColors.textSecondary)]))
        ) {
      let size = arrow.size
      arrow.draw(
        in: CGRect(x: bounds.width - inset - (side + size.width) / 2, y: (bounds.height - size.height) / 2,
          width: size.width, height: size.height),
        from: .zero, operation: .sourceOver, fraction: enabled ? 0.8 : 0.3,
        respectFlipped: true, hints: nil)
    } else if showsSelection,
      let check = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: HaruMetrics.Menu.accessorySize, weight: .semibold)
          .applying(.init(paletteColors: [NSColor(Kind.tasks.tint)]))) {
      let size = check.size
      check.draw(
        in: CGRect(x: rtl ? inset + (side - size.width) / 2 : bounds.width - inset - (side + size.width) / 2, y: (bounds.height - size.height) / 2,
          width: size.width, height: size.height),
        from: .zero, operation: .sourceOver, fraction: enabled ? 1 : 0.35,
        respectFlipped: true, hints: nil)
    }
  }
}

/// Search field styled like SwiftUI `HaruSearchField` inside AppKit menus.
final class BoardSearchField: NSView, NSTextFieldDelegate {
  let field = NSTextField()
  private let icon = NSImageView()
  var placeholder: String? {
    didSet {
      field.placeholderString = placeholder
      field.setAccessibilityLabel(placeholder ?? "")
    }
  }
  var onChange: ((String) -> Void)?
  var onSubmit: (() -> Void)?
  var onKey: ((NSEvent) -> Bool)?

  override var isFlipped: Bool { true }
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    icon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 12.5, weight: .medium))
    icon.contentTintColor = NSColor(HaruColors.textTertiary)
    addSubview(icon)
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = .systemFont(ofSize: HaruMetrics.Menu.textSize)
    field.textColor = .labelColor
    field.delegate = self
    field.target = self
    field.action = #selector(submit)
    addSubview(field)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic board search") }

  func focus() { window?.makeFirstResponder(field) }
  override func layout() {
    super.layout()
    let inset = HaruMetrics.Menu.rowInset
    let side = HaruMetrics.Menu.iconSize
    let start = inset + HaruMetrics.Menu.iconColumn
    let height = field.intrinsicContentSize.height
    icon.frame = CGRect(x: inset, y: (bounds.height - side) / 2, width: side, height: side)
    field.frame = CGRect(x: start, y: round((bounds.height - height) / 2),
      width: max(0, bounds.width - start - inset), height: height)
  }
  override func mouseDown(with event: NSEvent) { focus() }

  func controlTextDidChange(_ obj: Notification) {
    onChange?(field.stringValue)
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    if let event = NSApp.currentEvent, event.type == .keyDown,
      [53, 125, 126].contains(event.keyCode) {
      return onKey?(event) ?? false
    }
    if commandSelector == #selector(NSResponder.insertNewline(_:)) {
      submit()
      return true
    }
    return false
  }
  @objc private func submit() { onSubmit?() }
}

/// Haru-styled dropdown used inside AppKit settings panels. Opening it shows the
/// same themed action panel as task property editors instead of a native `NSPopUpButton`.
final class HaruBoardPopup: NSView {
  var options: [String] = [] {
    didSet { needsDisplay = true; setAccessibilityValue(accessibilitySelected) }
  }
  var selection = 0 {
    didSet { needsDisplay = true; setAccessibilityValue(accessibilitySelected) }
  }
  var onChange: ((Int) -> Void)?
  var tip: String? {
    didSet { setAccessibilityLabel(tip ?? "") }
  }
  private var panel: BoardPanel?
  private var tracking: NSTrackingArea?
  private var hovered = false
  private var accessibilitySelected: String {
    options.indices.contains(selection) ? options[selection] : ""
  }

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 26) }
  override var acceptsFirstResponder: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(true)
    setAccessibilityRole(.popUpButton)
  }
  required init?(coder: NSCoder) { fatalError("Programmatic Haru popup") }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let region = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
      owner: self, userInfo: nil)
    tracking = region
    addTrackingArea(region)
  }
  override func mouseEntered(with event: NSEvent) { hovered = true; needsDisplay = true }
  override func mouseExited(with event: NSEvent) { hovered = false; needsDisplay = true }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if window != nil, newWindow == nil {
      panel?.close()
      panel = nil
    }
    super.viewWillMove(toWindow: newWindow)
  }
  override func becomeFirstResponder() -> Bool {
    needsDisplay = true
    return true
  }
  override func resignFirstResponder() -> Bool {
    needsDisplay = true
    return true
  }

  override func draw(_ dirtyRect: NSRect) {
    let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
    NSColor(hovered || panel != nil ? HaruColors.surfaceHover : HaruColors.surfaceInput).setFill()
    path.fill()
    NSColor(window?.firstResponder === self ? HaruColors.focusRing(accent: Kind.tasks.tint) : HaruColors.borderSubtle)
      .setStroke()
    path.lineWidth = hovered || panel != nil ? 1 : 0.75
    path.stroke()

    let chevronSize: CGFloat = 10
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    paragraph.alignment = rtl ? .right : .left
    let attrs: [NSAttributedString.Key: Any] = [
      .font: NSFont.systemFont(ofSize: 13),
      .foregroundColor: NSColor(HaruColors.textPrimary),
      .paragraphStyle: paragraph,
    ]
    let value = accessibilitySelected
    let height = ceil((value as NSString).size(withAttributes: attrs).height)
    (value as NSString).draw(
      with: CGRect(x: rtl ? chevronSize + 16 : 9, y: round((bounds.height - height) / 2),
        width: max(0, bounds.width - 9 - chevronSize - 16), height: height),
      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
    if let raw = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil),
      let chevron = raw.withSymbolConfiguration(
        NSImage.SymbolConfiguration(pointSize: chevronSize, weight: .semibold)
          .applying(.init(paletteColors: [NSColor(HaruColors.textSecondary)]))
          .applying(.preferringMonochrome())) {
      let size = chevron.size
      chevron.draw(
        in: CGRect(x: rtl ? 9 : bounds.width - 9 - size.width, y: round((bounds.height - size.height) / 2),
          width: size.width, height: size.height),
        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
  }

  override func mouseDown(with event: NSEvent) { openPanel() }
  override func accessibilityPerformPress() -> Bool { openPanel(); return true }
  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 36, 49: openPanel()
    case 125 where selection + 1 < options.count: choose(selection + 1)
    case 126 where selection > 0: choose(selection - 1)
    default: super.keyDown(with: event)
    }
  }
  private func openPanel() {
    if let panel {
      panel.close()
      self.panel = nil
      return
    }
    guard window != nil, !options.isEmpty else { return }
    let font = NSFont.systemFont(ofSize: 13)
    let widest = options.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
    let panelWidth = min(320, max(bounds.width, ceil(widest) + 56))
    let actions = options.enumerated().map { index, title in
      BoardAction(title, selected: index == selection) { [weak self] in
        self?.choose(index)
      }
    }
    let host = BoardPanel(actions: actions, width: panelWidth)
    panel = host
    host.closed = { [weak self, weak host] in
      if self?.panel === host { self?.panel = nil; self?.needsDisplay = true }
    }
    needsDisplay = true
    host.show(from: self, rect: bounds)
  }
  private func choose(_ index: Int) {
    guard options.indices.contains(index) else { return }
    if index != selection {
      selection = index
      onChange?(index)
    }
    panel?.close()
    panel = nil
    needsDisplay = true
  }
}

@MainActor final class BoardPanel: NSObject, NSPopoverDelegate {
  private lazy var popup = NSPopover()
  private var menuPanel: HaruMenuPanel?
  private let root = BoardPanelSurface()
  private let list = NSScrollView()
  private let document = BoardFlipped()
  private let search = BoardSearchField()
  private let headerLabel = NSTextField(labelWithString: "")
  private let footerSeparator = NSBox()
  private let footerLabel = NSTextField(labelWithString: "↑ ↓ Navigate   ↵ Apply   Esc Close")
  private var dateController: NSHostingController<AnyView>?
  private var actions: [BoardAction] = []
  private var visibleItems: [BoardAction] = []
  private var itemButtons: [BoardMenuItem] = []
  private var highlightedIndex: Int?
  private var typeBuffer = ""
  private var lastTypeTime = Date.distantPast
  private var previousFocus: InteractionFocus?
  private weak var anchorWindow: NSWindow?
  private var history = [[BoardAction]]()
  private var dateSelected: ((TaskDate?) -> Void)?
  private var width: CGFloat = 260
  private var headerText: String?
  private var showsKeyboardHints = false
  var reload: (() -> [BoardAction])?
  private var existingLabel: ((String) -> String?)?
  private var createLabel: ((LabelCreationRequest) -> Bool)?
  private var manageLabels: (() -> Void)?
  private var pendingLabel: String?
  private var creationFailed = false

  func configureLabels(existing: @escaping (String) -> String?,
    create: @escaping (LabelCreationRequest) -> Bool, manage: @escaping () -> Void) {
    existingLabel = existing
    createLabel = create
    manageLabels = manage
    rebuild()
  }

  private func showColors(for name: String) {
    pendingLabel = name
    creationFailed = false
    search.isHidden = true
    root.window?.makeFirstResponder(root)
    rebuild()
  }

  private func returnToLabels(created: Bool) {
    pendingLabel = nil
    creationFailed = false
    search.isHidden = false
    if created {
      search.field.stringValue = ""
      if let reload { actions = reload() }
    }
    rebuild()
    search.focus()
  }

  var closed: (() -> Void)?

  private let inset: CGFloat = HaruMetrics.Menu.padding
  private let rowHeight: CGFloat = HaruMetrics.Menu.rowHeight
  private let rowGap: CGFloat = HaruMetrics.Menu.rowSpacing

  init(actions: [BoardAction], width: CGFloat, search placeholder: String? = nil,
    header: String? = nil, showKeyboardHints: Bool = false) {
    self.actions = actions
    self.width = width
    self.headerText = header
    self.showsKeyboardHints = showKeyboardHints
    super.init()
    root.wantsLayer = true
    root.layerContentsRedrawPolicy = .onSetNeedsDisplay
    root.needsDisplay = true
    root.onKeyDown = { [weak self] event in
      self?.handleKeyDown(event) ?? false
    }
    if let header {
      headerLabel.stringValue = header
      headerLabel.font = .systemFont(ofSize: 11, weight: .medium)
      headerLabel.textColor = .secondaryLabelColor
      root.addSubview(headerLabel)
    }
    if let placeholder {
      search.onKey = root.onKeyDown
      search.placeholder = placeholder
      search.onChange = { [weak self] _ in self?.rebuild() }
      search.onSubmit = { [weak self] in
        guard let self else { return }
        if let idx = self.highlightedIndex, self.visibleItems.indices.contains(idx) {
          self.triggerItem(at: idx)
          return
        }
        let query = self.search.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if self.visibleItems.count == 1, !query.isEmpty {
          self.triggerItem(at: 0)
        }
      }
      root.addSubview(search)
    }
    list.drawsBackground = false
    list.hasVerticalScroller = true
    list.scrollerStyle = .overlay
    list.autohidesScrollers = true
    list.documentView = document
    root.addSubview(list)
    if showKeyboardHints {
      footerSeparator.boxType = .separator
      root.addSubview(footerSeparator)
      footerLabel.font = .systemFont(ofSize: 10)
      footerLabel.textColor = .tertiaryLabelColor
      root.addSubview(footerLabel)
    }
    rebuild()
  }

  init(date: TaskDate?, apply: @escaping (TaskDate?) -> Void) {
    dateSelected = apply
    super.init()
    root.wantsLayer = true
    root.layerContentsRedrawPolicy = .onSetNeedsDisplay
    root.needsDisplay = true
    width = 310
    let picker = TaskDateEditor(date) { [weak self] picked in self?.finish(picked) }
    .background(HaruColors.surfacePopover)
    .environment(\.haruAccent, Kind.tasks.tint)
    .tint(Kind.tasks.tint)
    .haruTooltipHost()
    let controller = NSHostingController(rootView: AnyView(picker))
    controller.sizingOptions = [.preferredContentSize]
    dateController = controller
  }

  private func finish(_ date: TaskDate?) {
    let apply = dateSelected
    close()
    apply?(date)
  }

  private func rebuild() {
    document.subviews.forEach { $0.removeFromSuperview() }
    itemButtons.removeAll(keepingCapacity: true)
    let query = search.superview == nil ? "" : search.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    var items = query.isEmpty ? actions : actions.filter { $0.title.localizedCaseInsensitiveContains(query) }
    if let name = pendingLabel {
      items = [BoardAction(String(localized: "Back"), "chevron.left") { [weak self] in
        self?.returnToLabels(created: false)
      }]
      let prompt = creationFailed ? String(localized: "Couldn’t assign label. Try again.") : String(localized: "Choose color for “\(name)”")
      items.append(BoardAction(prompt, enabled: false))
      items += TagColor.quick.map { color in
        BoardAction(color.label, "circle.fill", symbolTint: boardColor(color.swiftUIColor)) { [weak self] in
          guard let self else { return }
          if self.createLabel?(.init(name: name, colorID: color.id)) == true {
            self.returnToLabels(created: true)
          } else {
            self.creationFailed = true
            self.rebuild()
          }
        }
      }
    } else if let existingLabel {
      if !query.isEmpty {
        if let title = existingLabel(query), let index = items.firstIndex(where: { $0.title == title }) {
          items.insert(items.remove(at: index), at: 0)
        } else if !items.contains(where: { $0.title.localizedCaseInsensitiveCompare(query) == .orderedSame }) {
          items.insert(BoardAction(String(localized: "Create “\(query)”"), "plus") { [weak self] in
            self?.showColors(for: query)
          }, at: 0)
        }
      } else {
        items.append(BoardAction(String(localized: "Manage labels…"), "slider.horizontal.3") { [weak self] in
          guard let self, let manage = self.manageLabels else { return }
          self.close()
          manage()
        })
      }
    }
    if !history.isEmpty {
      items.insert(BoardAction("Back", "chevron.left") { [weak self] in
        guard let self, let previous = self.history.popLast() else { return }
        self.search.field.stringValue = ""
        self.actions = previous
        self.rebuild()
      }, at: 0)
    }
    visibleItems = items
    let pitch = rowHeight + rowGap
    let contentHeight = CGFloat(max(1, items.count)) * pitch - rowGap
    let headerHeight: CGFloat = headerText == nil ? 0 : 22
    let searchHeight: CGFloat = search.superview == nil || search.isHidden ? 0 : HaruMetrics.Menu.searchHeight + HaruMetrics.Menu.searchGap
    let footerHeight: CGFloat = showsKeyboardHints ? 24 : 0
    let listY = inset + headerHeight + searchHeight
    let visible = min(contentHeight, max(rowHeight, HaruMetrics.Menu.maxHeight - listY - footerHeight - inset))
    root.frame.size = CGSize(width: width, height: listY + visible + footerHeight + inset)
    if headerText != nil {
      headerLabel.frame = CGRect(x: inset + HaruMetrics.Menu.rowInset, y: inset + 3, width: width - 2 * (inset + HaruMetrics.Menu.rowInset), height: 16)
    }
    if search.superview != nil {
      search.frame = CGRect(x: inset, y: inset + headerHeight, width: width - 2 * inset, height: HaruMetrics.Menu.searchHeight)
    }
    list.frame = CGRect(x: inset, y: listY, width: width - 2 * inset, height: visible)
    document.frame = CGRect(x: 0, y: 0, width: width - 2 * inset, height: contentHeight)
    if showsKeyboardHints {
      footerSeparator.frame = CGRect(x: inset + 4, y: listY + visible + 4, width: width - 2 * (inset + 4), height: 1)
      footerLabel.frame = CGRect(x: inset + HaruMetrics.Menu.rowInset, y: listY + visible + 8, width: width - 2 * (inset + HaruMetrics.Menu.rowInset), height: 14)
    }
    for (index, item) in items.enumerated() {
      let button = BoardMenuItem(item.title, symbol: item.symbol, symbolTint: item.symbolTint,
        selected: item.selected, glyph: item.glyph, submenu: !item.children.isEmpty) { [weak self] in
        self?.triggerItem(at: index)
      }
      button.onHover = { [weak self] in
        self?.setHighlight(index, scroll: false)
      }
      button.isEnabled = item.enabled
      button.toolTip = item.disabledReason
      button.setAccessibilityHelp(item.disabledReason)
      button.frame = CGRect(x: 0, y: CGFloat(index) * pitch, width: document.frame.width, height: rowHeight)
      document.addSubview(button)
      itemButtons.append(button)
    }
    let initial: Int?
    if pendingLabel != nil { initial = 2 }
    else if existingLabel != nil && !query.isEmpty { initial = 0 }
    else { initial = items.firstIndex(where: { $0.selected && $0.enabled }) ?? items.firstIndex(where: { $0.enabled }) }
    setHighlight(initial, scroll: true)
    if popup.isShown { popup.contentSize = root.frame.size }
  }

  private func setHighlight(_ index: Int?, scroll: Bool) {
    highlightedIndex = index
    for (i, button) in itemButtons.enumerated() {
      button.keyboardHighlighted = (i == index)
    }
    if scroll, let index, itemButtons.indices.contains(index) {
      document.scrollToVisible(itemButtons[index].frame)
    }
  }

  #if HARU_BENCH
  func testLabelSearch(_ query: String) -> [BoardAction] {
    search.field.stringValue = query
    rebuild()
    return visibleItems
  }

  @discardableResult func testPick(_ index: Int) -> [BoardAction] {
    triggerItem(at: index)
    return visibleItems
  }
  #endif

  private func triggerItem(at index: Int) {
    guard visibleItems.indices.contains(index) else { return }
    let item = visibleItems[index]
    guard item.enabled else { return }
    if pendingLabel != nil || (manageLabels != nil && search.field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && index == visibleItems.count - 1) {
      item.run()
      return
    }
    let back = index == 0 && !history.isEmpty
    if back { item.run(); return }
    if !item.children.isEmpty {
      history.append(actions)
      search.field.stringValue = ""
      actions = item.children
      rebuild()
    } else if let reload = reload {
      item.run()
      guard pendingLabel == nil else { return }
      actions = reload()
      rebuild()
    } else {
      close()
      item.run()
    }
  }

  private func handleKeyDown(_ event: NSEvent) -> Bool {
    if event.keyCode == 53 {
      guard !event.isARepeat else { return true }
      if pendingLabel != nil { returnToLabels(created: false) }
      else { close() }
      return true
    }
    if pendingLabel != nil && event.keyCode == 123 {
      returnToLabels(created: false)
      return true
    }
    guard !visibleItems.isEmpty else { return false }
    switch event.keyCode {
    case 36, 76: // Return / Enter
      if let idx = highlightedIndex {
        triggerItem(at: idx)
        return true
      }
      return false
    case 125: // Down arrow
      let count = visibleItems.count
      var next = ((highlightedIndex ?? -1) + 1) % count
      for _ in 0..<count {
        if visibleItems[next].enabled { setHighlight(next, scroll: true); return true }
        next = (next + 1) % count
      }
      return true
    case 126: // Up arrow
      let count = visibleItems.count
      var next = ((highlightedIndex ?? 0) - 1 + count) % count
      for _ in 0..<count {
        if visibleItems[next].enabled { setHighlight(next, scroll: true); return true }
        next = (next - 1 + count) % count
      }
      return true
    default:
      if search.superview == nil,
        let chars = event.charactersIgnoringModifiers, !chars.isEmpty,
        !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control),
        chars.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == " " })
      {
        let now = Date()
        if now.timeIntervalSince(lastTypeTime) > 0.7 { typeBuffer = "" }
        lastTypeTime = now
        typeBuffer += chars.lowercased()
        if let idx = visibleItems.firstIndex(where: { $0.enabled && $0.title.lowercased().hasPrefix(typeBuffer) })
          ?? visibleItems.firstIndex(where: { $0.enabled && $0.title.lowercased().contains(typeBuffer) })
        {
          setHighlight(idx, scroll: true)
          return true
        }
      }
      return false
    }
  }

  func show(from view: NSView, rect: CGRect) {
    guard let window = view.window else { return }
    anchorWindow = window
    previousFocus = InteractionFocus(window.firstResponder)
    if view is HaruBoardPopup {
      let size = root.frame.size
      let controller = NSViewController()
      controller.view = root
      let menu = HaruMenuPanel(controller: controller)
      menuPanel = menu
      menu.didClose = { [weak self] in self?.finishClosing() }
      menu.show(from: view, size: size)
      menu.makeFirstResponder(root)
      return
    }
    if let dateController {
      dateController.view.appearance = view.effectiveAppearance
      popup.contentViewController = dateController
      popup.contentSize = dateController.sizeThatFits(
        in: CGSize(width: HaruCalendarMetrics.popoverWidth, height: 10_000))
    } else {
      let controller = NSViewController()
      controller.view = root
      popup.contentViewController = controller
      popup.contentSize = root.frame.size
    }
    popup.delegate = self
    popup.behavior = .transient
    popup.animates = false
    popup.show(relativeTo: rect, of: view, preferredEdge: .maxY)
    if search.superview != nil {
      root.window?.makeFirstResponder(search.field)
    } else if dateController == nil {
      root.window?.makeFirstResponder(root)
    }
  }
  func popoverDidClose(_ notification: Notification) { close() }
  func close() {
    if let menuPanel { menuPanel.close(); return }
    popup.delegate = nil
    if popup.isShown { popup.close() }
    finishClosing()
  }
  private func finishClosing() {
    menuPanel = nil
    if let window = anchorWindow, window.isKeyWindow {
      _ = previousFocus?.restore(in: window)
    }
    previousFocus = nil
    anchorWindow = nil
    let done = closed
    closed = nil
    done?()
  }
}
#endif
