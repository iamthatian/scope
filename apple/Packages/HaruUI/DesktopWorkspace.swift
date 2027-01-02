import AppKit

/// Keep the document controller alive when navigation is hidden or resized.
final class DesktopSplitController: NSSplitViewController {
  private let navigation = NSViewController()
  private let document = NSViewController()
  private let onResize: (CGFloat) -> Void
  private var lastVisibility: Bool?
  private var preferredWidth: NSLayoutConstraint!

  init(sidebar: NSView, content: NSView, width: CGFloat, limits: ClosedRange<CGFloat>,
    visible: Bool, onResize: @escaping (CGFloat) -> Void
  ) {
    self.onResize = onResize
    super.init(nibName: nil, bundle: nil)
    navigation.view = sidebar
    document.view = content
    splitView.isVertical = true
    splitView.dividerStyle = .thin
    let item = NSSplitViewItem(viewController: navigation)
    item.minimumThickness = limits.lowerBound
    item.maximumThickness = limits.upperBound
    item.holdingPriority = .defaultLow
    addSplitViewItem(item)
    addSplitViewItem(NSSplitViewItem(viewController: document))
    preferredWidth = navigation.view.widthAnchor.constraint(equalToConstant: width)
    preferredWidth.priority = .init(500)
    preferredWidth.isActive = true
    update(visible: visible)
  }

  required init?(coder: NSCoder) { fatalError("Programmatic workspace") }

  func constrain(width: CGFloat, limits: ClosedRange<CGFloat>) {
    splitViewItems[0].maximumThickness = limits.upperBound
    splitViewItems[1].minimumThickness = limits.lowerBound
    if NSApp.currentEvent?.type != .leftMouseDragged { preferredWidth.constant = width }
  }

  func update(visible: Bool, reduceMotion: Bool = false) {
    guard lastVisibility != visible else { return }
    let animate = lastVisibility != nil && view.window?.isVisible == true && !reduceMotion
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    lastVisibility = visible
    let item = splitViewItems[0]
    if animate {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.2
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        item.animator().isCollapsed = !visible
      }
    } else {
      item.isCollapsed = !visible
    }
  }

  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)
    guard preferredWidth != nil, splitViewItems.count == 2, !splitViewItems[0].isCollapsed,
      NSApp.currentEvent?.type == .leftMouseDragged else { return }
    let value = navigation.view.frame.width
    guard preferredWidth.constant != value else { return }
    preferredWidth.constant = value
    onResize(value)
  }
}

class DesktopSurface: NSView {
  var fill: NSColor { didSet { needsDisplay = true } }
  var radius: CGFloat = 0 { didSet { needsDisplay = true } }
  var draggable = false
  override var mouseDownCanMoveWindow: Bool { draggable }
  override var isFlipped: Bool { true }
  init(_ fill: NSColor = .clear) {
    self.fill = fill
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) { nil }
  override func draw(_ dirtyRect: NSRect) {
    fill.setFill()
    NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
  }
}

final class DesktopButton: HaruTooltipNSButton {
  var run: () -> Void
  var active = false { didSet { needsDisplay = true } }
  private var popup: NSPopover?
  func present(_ build: (@escaping () -> Void) -> NSViewController) {
    if let popup, popup.isShown { popup.close(); return }
    let popover = NSPopover()
    let controller = build { [weak popover] in popover?.close() }
    popover.behavior = .transient
    popover.animates = false
    popover.contentViewController = controller
    _ = controller.view
    popover.contentSize = controller.preferredContentSize
    self.popup = popover
    popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
  }
  func presentActions(_ configure: (DesktopActionMenu) -> Void) {
    present { close in
      let menu = DesktopActionMenu(close: close)
      configure(menu)
      return menu
    }
  }
  private var inside = false
  override var intrinsicContentSize: NSSize {
    imagePosition == .imageOnly ? NSSize(width: 26, height: 26)
      : NSSize(width: max(26, super.intrinsicContentSize.width + 14), height: 26)
  }
  init(_ symbol: String, label: String, tint: NSColor = HaruColors.textSecondary, action: @escaping () -> Void) {
    run = action
    super.init(frame: .zero)
    target = self
    self.action = #selector(activate)
    font = .systemFont(ofSize: 13, weight: .medium)
    configure(symbol, label: label, tint: tint)
  }
  required init?(coder: NSCoder) { nil }
  func configure(_ symbol: String, label: String, tint: NSColor = HaruColors.textSecondary) {
    contentTintColor = tint
    setAccessibilityLabel(label)
    title = symbol.isEmpty ? label : ""
    imagePosition = symbol.isEmpty ? .noImage : .imageOnly
    image = symbol.isEmpty ? nil : NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
    haruTip = symbol.isEmpty ? nil : .init(title: label)
  }
  @objc private func activate() {
    guard window?.interaction.permits(.activate, self) == true else { return }
    haruDismissTooltips()
    run()
  }
  override func mouseEntered(with event: NSEvent) {
    guard window?.interaction.permits(.hover, self) == true else { return }
    inside = true
    needsDisplay = true
    super.mouseEntered(with: event)
  }
  override func mouseExited(with event: NSEvent) {
    inside = false
    needsDisplay = true
    super.mouseExited(with: event)
  }
  override func draw(_ dirtyRect: NSRect) {
    if active {
      (contentTintColor ?? HaruColors.accent).withAlphaComponent(0.12).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
    if isEnabled && (inside || isHighlighted) {
      (isHighlighted ? HaruColors.surfacePressed : HaruColors.surfaceHover).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
    super.draw(dirtyRect)
  }
}

/// Shared popover commands use the same menu geometry and colors as the other
/// desktop menus. Rows own their actions for the lifetime of the popover.
final class DesktopActionMenu: NSViewController {
  private typealias M = HaruMetrics.Menu
  private final class Item: NSButton {
    var run: (() -> Void)?
    var highlight: ((Item) -> Void)?
    var focused = false { didSet { needsDisplay = true } }
    var chosen = false
    var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited],
        owner: self, userInfo: nil)
      tracking = area
      addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) {
      if window?.interaction.permits(.hover, self) == true { highlight?(self) }
    }
    override func draw(_ dirtyRect: NSRect) {
      if focused || isHighlighted {
        (isHighlighted ? HaruColors.surfacePressed : HaruColors.surfaceHover).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: M.rowRadius, yRadius: M.rowRadius).fill()
      }
      let color = isEnabled ? contentTintColor ?? HaruColors.textPrimary : HaruColors.textTertiary
      var x = M.rowInset
      func draw(_ symbol: NSImage?, _ at: CGFloat) {
        guard let symbol = symbol?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular)
          .applying(.init(paletteColors: [color]))) else { return }
        let size = symbol.size
        symbol.draw(at: .init(x: at - size.width / 2, y: bounds.midY - size.height / 2), from: .zero,
          operation: .sourceOver, fraction: 1)
      }
      if image != nil { draw(image, x + M.iconSize / 2); x += M.iconColumn }
      if chosen { draw(NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil), bounds.maxX - 18) }
      let font = NSFont.systemFont(ofSize: M.textSize)
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      (title as NSString).draw(in: CGRect(x: x, y: bounds.midY - 8, width: bounds.width - x - (chosen ? 35 : 10), height: 17),
        withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }
  }

  private let close: () -> Void
  private let content = DesktopSurface(HaruColors.surfacePopover)
  private var items = [Item]()
  private var y = M.padding
  private var highlighted: Item?
  init(close: @escaping () -> Void) {
    self.close = close
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }

  func add(_ title: String, _ symbol: String? = nil, selected: Bool = false, enabled: Bool = true,
    destructive: Bool = false, action: @escaping () -> Void
  ) {
    let item = Item(title: title, target: self, action: #selector(choose(_:)))
    item.frame = CGRect(x: M.padding, y: y, width: M.width - 2 * M.padding, height: M.rowHeight)
    item.isBordered = false
    item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
    item.contentTintColor = destructive ? HaruColors.destructive : HaruColors.textPrimary
    item.chosen = selected
    item.isEnabled = enabled
    item.setAccessibilityLabel(title)
    item.setAccessibilitySelected(selected)
    item.run = action
    item.highlight = { [weak self] in self?.focus($0) }
    items.append(item)
    content.addSubview(item)
    y += M.rowHeight + M.rowSpacing
  }

  func separator() {
    let line = DesktopSurface(HaruColors.divider)
    line.frame = CGRect(x: 12, y: y + 4, width: M.width - 24, height: 1)
    content.addSubview(line)
    y += 9
  }
  override func loadView() {
    let scroll = NSScrollView()
    content.frame.size = NSSize(width: M.width, height: y + M.padding)
    let size = NSSize(width: M.width, height: min(M.maxHeight, content.frame.height))
    scroll.frame.size = size
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.scrollerStyle = .overlay
    scroll.autohidesScrollers = true
    scroll.documentView = content
    view = scroll
    preferredContentSize = size
  }
  override func viewDidAppear() {
    super.viewDidAppear()
    if let item = items.first(where: { $0.isEnabled }) { view.window?.makeFirstResponder(item) }
  }
  private func focus(_ item: Item) {
    guard item.isEnabled else { return }
    highlighted?.focused = false
    highlighted = item
    item.focused = true
    content.scrollToVisible(item.frame)
  }
  @objc private func choose(_ item: Item) {
    guard item.isEnabled else { return }
    close()
    item.run?()
  }
  override func keyDown(with event: NSEvent) {
    let options = items.filter(\.isEnabled)
    guard !options.isEmpty else { return super.keyDown(with: event) }
    switch event.keyCode {
    case 125, 126:
      let next = event.keyCode == 125
      let current = highlighted.flatMap { options.firstIndex(of: $0) } ?? (next ? -1 : 0)
      focus(options[(current + (next ? 1 : -1) + options.count) % options.count])
    case 36, 76: choose(highlighted ?? options[0])
    default: super.keyDown(with: event)
    }
  }
  override func cancelOperation(_ sender: Any?) { close() }
}

#if NOTES || JOURNAL
final class DesktopFilters: DesktopSurface {
  private let edit: DesktopButton
  private let clear: DesktopButton
  init(_ w: AppModel) {
    edit = DesktopButton("", label: "Edit filters", tint: w.kind.tint) {
      w.editingSearch = CollectionRecord(kind: .search, filter: w.filter, name: "")
    }
    clear = DesktopButton("xmark.circle.fill", label: "Clear filters", tint: w.kind.tint) { w.clearViewFilters() }
    super.init(w.kind.tint.withAlphaComponent(0.08))
    radius = 9
    addSubview(edit)
    addSubview(clear)
    edit.alignment = .left
    edit.lineBreakMode = .byTruncatingTail
    edit.image = NSImage(systemSymbolName: "line.3.horizontal.decrease", accessibilityDescription: nil)
    edit.imagePosition = .imageLeading
  }
  required init?(coder: NSCoder) { nil }
  func update(_ labels: [String]) {
    isHidden = labels.isEmpty
    edit.title = labels.joined(separator: " · ")
    edit.haruTip = .init(title: "Edit filters", description: edit.title)
  }
  override func layout() {
    super.layout()
    edit.frame = CGRect(x: 8, y: 6, width: max(0, bounds.width - 46), height: 26)
    clear.frame = CGRect(x: bounds.width - 33, y: 6, width: 26, height: 26)
  }
}

extension DesktopActionMenu {
  func organize(_ w: AppModel, row: Row) {
    add("Unfiled", "folder", selected: row.collectionID == nil) { w.assign(row, to: nil) }
    for group in w.catalog.groups(w.kind.primary) {
      add(w.catalog.label(group.id), "folder", selected: row.collectionID == group.id) { w.assign(row, to: group.id) }
    }
    add("Manage " + w.kind.primary.label + "s…", "folder.badge.gearshape") { w.managing = w.kind.primary }
    separator()
    for tag in w.catalog.groups(.tag) {
      add(w.catalog.label(tag.id), "number", selected: row.tagIDs?.contains(tag.id) == true) {
        var tags = w.item(row.id)?.tagIDs ?? []
        if tags.contains(tag.id) { tags.removeAll { $0 == tag.id } } else { tags.append(tag.id) }
        w.setTags(tags.isEmpty ? nil : tags.sorted(), for: row.id)
      }
    }
    add("Manage " + w.kind.tagPluralTitle + "…", "tag") { w.managing = .tag }
  }
}

extension NSView {
  func addDesktopLabel(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular,
    color: NSColor = HaruColors.textPrimary) -> NSTextField {
    let label = NSTextField(labelWithString: string)
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.lineBreakMode = .byTruncatingTail
    addSubview(label)
    return label
  }
}
#endif
