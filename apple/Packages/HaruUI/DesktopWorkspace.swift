import AppKit

private final class SidebarContainer: NSView {
  let content: NSView

  init(_ content: NSView) {
    self.content = content
    super.init(frame: .zero)
    addSubview(content)
    content.autoresizingMask = [.width, .height]
    content.frame = bounds
  }
  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    if content.frame != bounds { content.frame = bounds }
  }
  override func draw(_ dirtyRect: NSRect) {
    HaruColors.surfaceSidebar.setFill()
    dirtyRect.fill()
  }
}

/// Keep the document controller alive when navigation is hidden or resized.
/// Collapse and expand compute the endpoint split layout and animate only a
/// compositor layer. A live divider drag remains the only geometry-changing
/// resize, so the editor, selection and inspector are not remeasured per frame.
final class DesktopSplitController: NSSplitViewController {
  private let navigation = NSViewController()
  private let document = NSViewController()
  private let sidebar: NSView
  private let sidebarContainer: SidebarContainer
  private let onResize: (CGFloat) -> Void
  private var lastVisibility: Bool?
  private var preferredWidth: NSLayoutConstraint!
  private var sidebarLimits: ClosedRange<CGFloat>
  private var snapshotLayer: CALayer?
  private var revision = 0
  private static let slideKey = "desktopSidebarSlide"

  init(sidebar: NSView, content: NSView, width: CGFloat, limits: ClosedRange<CGFloat>,
    visible: Bool, onResize: @escaping (CGFloat) -> Void
  ) {
    self.sidebar = sidebar
    sidebarContainer = SidebarContainer(sidebar)
    sidebarLimits = limits
    self.onResize = onResize
    super.init(nibName: nil, bundle: nil)
    sidebar.wantsLayer = true
    navigation.view = sidebarContainer
    document.view = content
    splitView.isVertical = true
    splitView.dividerStyle = .thin
    splitView.wantsLayer = true
    let item = NSSplitViewItem(viewController: navigation)
    item.minimumThickness = limits.lowerBound
    item.maximumThickness = limits.upperBound
    item.holdingPriority = .defaultLow
    addSplitViewItem(item)
    addSplitViewItem(NSSplitViewItem(viewController: document))
    preferredWidth = sidebarContainer.widthAnchor.constraint(equalToConstant: width)
    preferredWidth.priority = .init(500)
    preferredWidth.isActive = true
    update(visible: visible)
  }

  required init?(coder: NSCoder) { fatalError("Programmatic workspace") }

  func constrain(width: CGFloat, limits: ClosedRange<CGFloat>) {
    sidebarLimits = limits
    splitViewItems[0].minimumThickness = limits.lowerBound
    splitViewItems[0].maximumThickness = limits.upperBound
    splitViewItems[1].minimumThickness = limits.lowerBound
    if NSApp.currentEvent?.type != .leftMouseDragged { preferredWidth.constant = width }
  }

  private func endpoint(for visible: Bool) -> (width: CGFloat, offset: CGFloat) {
    guard visible else { return (0, 0) }
    let requested = min(max(preferredWidth.constant, sidebarLimits.lowerBound), sidebarLimits.upperBound)
    let available = splitView.bounds.width > splitView.dividerThickness
      ? splitView.bounds.width - splitView.dividerThickness
      : requested
    let width = min(requested, available)
    let rtl = sidebarContainer.userInterfaceLayoutDirection == .rightToLeft
    return (width, rtl ? width : -width)
  }

  private func cancelSlide() {
    revision += 1
    sidebar.layer?.removeAnimation(forKey: Self.slideKey)
    snapshotLayer?.removeFromSuperlayer()
    snapshotLayer = nil
  }

  private func makeSnapshotLayer() -> CALayer? {
    let bounds = sidebarContainer.bounds
    guard bounds.width > 0, bounds.height > 0,
      let rep = sidebarContainer.bitmapImageRepForCachingDisplay(in: bounds),
      let parent = splitView.layer else { return nil }
    sidebarContainer.cacheDisplay(in: bounds, to: rep)
    guard let image = rep.cgImage else { return nil }
    let layer = CALayer()
    layer.contents = image
    layer.contentsScale = view.window?.backingScaleFactor ?? 2
    layer.frame = sidebarContainer.convert(bounds, to: splitView)
    layer.zPosition = 1000
    parent.addSublayer(layer)
    snapshotLayer = layer
    return layer
  }

  func update(visible: Bool, reduceMotion: Bool = false) {
    guard lastVisibility != visible else { return }
    let initial = lastVisibility == nil
    lastVisibility = visible
    let animate = !initial && view.window?.isVisible == true && !reduceMotion
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let item = splitViewItems[0]
    guard animate else {
      cancelSlide()
      item.isCollapsed = !visible
      return
    }
    let collapsing = snapshotLayer
    let animating = collapsing != nil || sidebar.layer?.animation(forKey: Self.slideKey) != nil
    let active = collapsing ?? sidebar.layer
    let start = animating ? (active?.presentation()?.transform.m41 ?? active?.transform.m41 ?? 0) : 0
    cancelSlide()
    let end = endpoint(for: visible)
    if visible {
      item.isCollapsed = false
      guard let layer = sidebar.layer else { return }
      let from = animating ? start : end.offset
      let animation = CALayer.sidebarTranslation(from: from, to: 0)
      animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
      layer.add(animation, forKey: Self.slideKey)
    } else {
      let snapshot = makeSnapshotLayer()
      item.isCollapsed = true
      guard let snapshot else { return }
      let from = animating ? start : 0
      let animation = CALayer.sidebarTranslation(from: from, to: end.offset)
      animation.beginTime = snapshot.convertTime(CACurrentMediaTime(), from: nil)
      animation.fillMode = .forwards
      animation.isRemovedOnCompletion = false
      let current = revision
      CATransaction.begin()
      CATransaction.setCompletionBlock { [weak self, weak snapshot] in
        MainActor.assumeIsolated {
          guard let self, let snapshot, self.revision == current else { return }
          snapshot.removeFromSuperlayer()
          if self.snapshotLayer === snapshot { self.snapshotLayer = nil }
        }
      }
      snapshot.add(animation, forKey: Self.slideKey)
      CATransaction.commit()
    }
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    cancelSlide()
  }

  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)
    guard preferredWidth != nil, splitViewItems.count == 2,
      NSApp.currentEvent?.type == .leftMouseDragged else { return }
    cancelSlide()
    guard !splitViewItems[0].isCollapsed else { return }
    let value = sidebarContainer.frame.width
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

final class DesktopButton: HaruTooltipNSButton, HoverTarget {
  var run: () -> Void
  var active = false { didSet { needsDisplay = true } }
  private var popup: NSPopover?
  private var menuPanel: HaruMenuPanel?
  private var peer: HaruPresentationCoordinator.Peer?
  private var peerObserver: UUID?
  private weak var peerCoordinator: HaruPresentationCoordinator?
  private let peerID = "desktopButton.\(UUID().uuidString)"

  func present(_ build: (@escaping () -> Void) -> NSViewController) {
    if menuPanel?.isVisible == true || popup?.isShown == true { dismissPresented(); return }
    dismissPresented()
    haruDismissTooltips()
    let coordinator = window?.presentations
    let token = coordinator?.open(peerID: peerID)
    peer = token
    peerCoordinator = coordinator
    if let coordinator, let token {
      peerObserver = coordinator.observe { [weak self] active in
        guard let self, active != token else { return }
        self.dismissPresented()
      }
    }
    let controller = build { [weak self] in self?.dismissPresented() }
    _ = controller.view
    if controller is DesktopActionMenu {
      let panel = HaruMenuPanel(controller: controller)
      menuPanel = panel
      panel.didClose = { [weak self, weak panel] in
        guard let self, let panel, self.menuPanel === panel else { return }
        self.menuPanel = nil
        self.releasePeer()
      }
      panel.show(from: self, size: controller.preferredContentSize)
      return
    }
    let popover = NSPopover()
    popover.behavior = .transient
    popover.animates = false
    popover.contentViewController = controller
    popover.contentSize = controller.preferredContentSize
    popup = popover
    popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
  }

  private func releasePeer() {
    if let observer = peerObserver {
      peerCoordinator?.removeObserver(observer)
      peerObserver = nil
    }
    if let token = peer {
      peerCoordinator?.close(token)
      peer = nil
    }
    peerCoordinator = nil
  }

  private func dismissPresented() {
    releasePeer()
    if let panel = menuPanel {
      menuPanel = nil
      panel.didClose = nil
      panel.close()
    }
    if let popup, popup.isShown {
      popup.close()
      self.popup = nil
    }
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if let window, window !== newWindow {
      dismissPresented()
      WindowPointerRouter.detach(self, from: window)
      clearHover()
    }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window { WindowPointerRouter.attach(self, to: window) }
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

  init(
    _ symbol: String,
    label: String,
    tint: NSColor = HaruColors.textSecondary,
    tooltip: HaruTooltipContent? = nil,
    action: @escaping () -> Void
  ) {
    run = action
    super.init(frame: .zero)
    target = self
    self.action = #selector(activate)
    font = .systemFont(ofSize: 13, weight: .medium)
    configure(symbol, label: label, tint: tint, tooltip: tooltip)
  }
  required init?(coder: NSCoder) { nil }

  func configure(
    _ symbol: String,
    label: String,
    tint: NSColor = HaruColors.textSecondary,
    tooltip: HaruTooltipContent? = nil
  ) {
    contentTintColor = tint
    setAccessibilityLabel(label)
    title = symbol.isEmpty ? label : ""
    imagePosition = symbol.isEmpty ? .noImage : .imageOnly
    image = symbol.isEmpty ? nil : NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
    haruTip = tooltip
  }

  @objc private func activate() {
    guard window?.interaction.permits(.activate, self) == true else { return }
    haruDismissTooltips()
    run()
  }

  func movePointer(to point: CGPoint) {
    let local = convert(point, from: nil)
    let hit = isEnabled && visibleRect.contains(local) && window?.interaction.permits(.hover, self) == true
    if inside != hit {
      inside = hit
      needsDisplay = true
    }
  }

  func clearHover() {
    if inside {
      inside = false
      needsDisplay = true
    }
  }

  override func mouseEntered(with event: NSEvent) {
    guard isEnabled, window?.interaction.permits(.hover, self) == true else { return }
    if !inside { inside = true; needsDisplay = true }
    super.mouseEntered(with: event)
  }

  override func mouseExited(with event: NSEvent) {
    clearHover()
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

/// Shared desktop action lists consume the menu tokens and present in
/// HaruMenuPanel through DesktopButton. Rows own their actions while shown.
final class DesktopActionMenu: NSViewController {
  private typealias M = HaruMetrics.Menu
  private final class Item: NSButton {
    var run: (() -> Void)?
    var highlight: ((Item) -> Void)?
    var focused = false { didSet { needsDisplay = true } }
    var chosen = false { didSet { setAccessibilitySelected(chosen); needsDisplay = true } }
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
      func draw(_ symbol: NSImage?, _ at: CGFloat, tint: NSColor) {
        guard let symbol = symbol?.withSymbolConfiguration(
          .init(pointSize: M.accessorySize, weight: .medium)
            .applying(.init(paletteColors: [tint]))) else { return }
        let size = symbol.size
        symbol.draw(at: .init(x: at - size.width / 2, y: bounds.midY - size.height / 2), from: .zero,
          operation: .sourceOver, fraction: isEnabled ? 1 : 0.35)
      }
      if image != nil { draw(image, x + M.iconSize / 2, tint: color); x += M.iconColumn }
      if chosen {
        draw(NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil),
          bounds.maxX - M.rowInset - M.accessorySize / 2, tint: HaruColors.nativeAccent)
      }
      let font = NSFont.systemFont(ofSize: M.textSize)
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineBreakMode = .byTruncatingTail
      let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
      let height = ceil((title as NSString).size(withAttributes: attrs).height)
      let trailing = chosen ? M.rowInset + M.iconSize + M.iconTextSpacing : M.rowInset
      (title as NSString).draw(
        in: CGRect(x: x, y: round((bounds.height - height) / 2),
          width: max(0, bounds.width - x - trailing), height: height),
        withAttributes: attrs)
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
    line.frame = CGRect(x: M.rowInset, y: y + 4, width: M.width - 2 * M.rowInset, height: 1)
    content.addSubview(line)
    y += M.iconTextSpacing + 2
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
