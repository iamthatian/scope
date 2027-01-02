#if os(macOS)
import AppKit

/// AppKit buttons provide key traversal, VoiceOver and the hit regions. The
/// disclosure, icon, menu and field only exist on rows that can use them.
@MainActor class SidebarCell: NSTableCellView, InteractionIdentity, HoverTarget, NSTextFieldDelegate, NSPopoverDelegate {
  override var isFlipped: Bool { true }

  private final class Control: NSButton {
    weak var owner: SidebarCell?
    var perform: (() -> Void)?
    private var captured = false
    var direct = false
    var reveal = false

    init(_ owner: SidebarCell) {
      self.owner = owner
      super.init(frame: .zero)
      isBordered = false
      title = ""
      imagePosition = .imageOnly
      imageScaling = .scaleNone
      target = self
      action = #selector(press)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func press() { perform?() }
    override func rightMouseDown(with event: NSEvent) { owner?.rightMouseDown(with: event) }
    override func mouseDown(with event: NSEvent) {
      if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
      // NSButton's modal tracking loop hides drag events from the list source.
      guard let policy = window?.interaction, policy.permits(.activate, self) else { return }
      if !direct { super.mouseDown(with: event); return }
      policy.capture(self) { [weak self] in self?.captured = false }
      captured = true
    }
    override func mouseUp(with event: NSEvent) {
      let valid = captured
      window?.interaction.releasePress(self)
      if valid, direct, isEnabled, !event.modifierFlags.contains(.control),
        bounds.contains(convert(event.locationInWindow, from: nil)) { perform?() }
    }
    override func accessibilityPerformShowMenu() -> Bool {
      guard let owner, owner.liveItem?.menu != nil else { return false }
      owner.showMenu(at: frame)
      return true
    }
    override func becomeFirstResponder() -> Bool {
      let result = super.becomeFirstResponder()
      if reveal { owner?.revealActions() }
      return result
    }
    override func resignFirstResponder() -> Bool {
      let result = super.resignFirstResponder()
      if reveal { DispatchQueue.main.async { [weak self] in self?.owner?.revealActions() } }
      return result
    }
  }

  var interactionID: AnyHashable? { liveItem?.id }
  private weak var node: SidebarNode?
  // Rendering reads the last configured snapshot. Actions read the live node so
  // refreshed closures take effect without rebuilding the mounted row.
  private var item: SidebarItem?
  private var liveItem: SidebarItem? { node?.item ?? item }
  private var inset: CGFloat = 0
  private var renderedDirection = NSUserInterfaceLayoutDirection.leftToRight
  private struct GlyphKey: Equatable {
    let name: String
    let size: CGFloat
    let weight: NSFont.Weight
    let color: NSColor
  }
  private var glyphKey: GlyphKey?
  private var glyph: NSImage?
  private static func paragraph(alignment: NSTextAlignment) -> NSParagraphStyle {
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    paragraph.alignment = alignment
    return paragraph
  }
  private static let left = paragraph(alignment: .left)
  private static let right = paragraph(alignment: .right)
  private var primary: Control?
  private var icon: Control?
  private var disclosure: Control?
  private var trailing: Control?
  private var editor: NSTextField?
  private var panel: NSPopover?
  private var hovering = false
  private var targeted = false
  private var clipped = false
  private var hint: String?
  // Rows share one tooltip request so moving between sidebar items updates the
  // visible bubble in place instead of dismissing and re-fading a new trigger.
  private let tipID: AnyHashable = "sidebar.row"
  private var row: CGRect {
    guard let item else { return .zero }
    let top: CGFloat = item.style == .compose ? 4 : 0
    let height = item.style == .compose ? item.height - 8 : item.height
    return CGRect(x: inset, y: top, width: max(0, bounds.width - 2 * inset), height: height)
  }
  private var rtl: Bool { renderedDirection == .rightToLeft }
  private func mirror(_ r: CGRect) -> CGRect {
    rtl ? CGRect(x: bounds.width - r.maxX, y: r.minY, width: r.width, height: r.height) : r
  }
  private var heading: Bool { item?.style == .caption || item?.style == .journalHeading }

  func configure(_ next: SidebarItem, inset: CGFloat) {
    node = nil
    apply(next, inset: inset)
  }
  func configure(_ node: SidebarNode, inset: CGFloat) {
    self.node = node
    apply(node.item, inset: inset)
  }
  private func apply(_ next: SidebarItem, inset: CGFloat) {
    let old = item
    let reused = old?.id != next.id
    if reused {
      clear()
      if old == nil { setAccessibilityElement(false) }
    }
    let changed = reused || old?.title != next.title || old?.style != next.style || old?.icon != next.icon
      || old?.selected != next.selected || old?.count != next.count || old?.depth != next.depth
      || old?.expanded != next.expanded || old?.height != next.height || old?.tint != next.tint
      || old?.iconTint != next.iconTint || old?.isFooter != next.isFooter
      || (old?.editIcon == nil) != (next.editIcon == nil) || (old?.menu == nil) != (next.menu == nil)
      || (old?.drop == nil) != (next.drop == nil) || (old?.drag == nil) != (next.drag == nil)
      || (old?.editor == nil) != (next.editor == nil) || (old?.toggle == nil) != (next.toggle == nil)
      || (old?.add == nil) != (next.add == nil) || old?.add?.label != next.add?.label
      || self.inset != inset || renderedDirection != userInterfaceLayoutDirection
    renderedDirection = userInterfaceLayoutDirection
    self.inset = inset
    item = next
    guard changed else { return }
    if next.drop != nil { registerForDraggedTypes([.string, .URL, .init("public.plain-text"), .init("public.text")]) }
    else { unregisterDraggedTypes() }
    if heading {
      setAccessibilityElement(true)
      setAccessibilityRole(.group)
      setAccessibilityLabel(next.title)
    } else {
      setAccessibilityElement(false)
    }
    func button(_ old: Control?, _ label: String?, _ name: String? = nil,
      size: CGFloat = 12, weight: NSFont.Weight = .regular, color: NSColor = .secondaryLabelColor,
      action: @escaping () -> Void
    ) -> Control? {
      guard let label else { old?.removeFromSuperview(); return nil }
      let button = old ?? Control(self)
      button.setAccessibilityLabel(label)
      button.image = name.flatMap { symbol($0, size, weight) }
      button.contentTintColor = color
      button.perform = action
      if button.superview == nil { addSubview(button) }
      return button
    }
    let editing = next.editor != nil
    let project = next.style == .project
    updateGlyph(for: next)
    primary = button(primary, heading || editing ? nil : next.title) { [weak self] in self?.liveItem?.activate() }
    // The primary hit region sits behind every accessory, including when it
    // is recreated after inline editing and the icon control is still mounted.
    if let primary, subviews.first !== primary {
      addSubview(primary, positioned: .below, relativeTo: nil)
    }
    primary?.setAccessibilitySelected(next.selected)
    primary?.setAccessibilityValue(next.count > 0 ? String(next.count) : "")
    primary?.direct = next.drag != nil
    icon = button(icon, next.editIcon != nil ? String(localized: "Edit icon and color for \(next.title)") : nil,
      next.icon, size: 14, weight: .medium, color: resolvedColor(next.iconTint ?? next.tint)) { [weak self] in self?.liveItem?.editIcon?() }
    let expandTitle = next.expanded ? String(localized: "Collapse \(next.title)") : String(localized: "Expand \(next.title)")
    disclosure = button(disclosure, next.toggle != nil && !editing ? expandTitle : nil,
      next.expanded ? "arrowtriangle.down.fill" : (rtl ? "arrowtriangle.left.fill" : "arrowtriangle.right.fill"),
      size: 7, color: decorativeControlColor) { [weak self] in self?.liveItem?.toggle?() }
    if let disclosure, !reused, old?.expanded != next.expanded, window?.isVisible == true,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      // Rotate the new glyph from its previous direction without moving its hit area.
      disclosure.wantsLayer = true
      // AppKit anchors the backing layer at a corner. Keep its anchor intact
      // and rotate around the button center in the flipped cell coordinates.
      let center = CGPoint(x: disclosure.bounds.midX, y: disclosure.bounds.midY)
      let start: CGFloat = next.expanded != rtl ? -.pi / 2 : .pi / 2
      let turn = CAKeyframeAnimation(keyPath: "transform")
      turn.values = (0...10).map { step in
        let transform = CGAffineTransform(translationX: center.x, y: center.y)
          .rotated(by: start * CGFloat(10 - step) / 10)
          .translatedBy(x: -center.x, y: -center.y)
        return NSValue(caTransform3D: CATransform3DMakeAffineTransform(transform))
      }
      turn.duration = 0.16
      turn.timingFunction = CAMediaTimingFunction(name: .easeOut)
      disclosure.layer?.add(turn, forKey: "disclosure")
    }
    let trailingTitle = project && (editing || next.menu != nil) ? (editing ? String(localized: "Confirm rename") :
      String(localized: "Actions for \(next.title)")) : next.add?.label
    trailing = button(trailing, trailingTitle, project ? (editing ? "checkmark.circle.fill" : "ellipsis") : "plus",
      size: project ? (editing ? 16 : 12) : 10, weight: editing ? .medium : .semibold,
      color: editing ? resolvedColor(next.tint) : decorativeControlColor) { [weak self] in
        guard let self else { return }
        if let editor = self.editor {
          guard (editor.currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
          self.finish(commit: true)
        } else if let add = self.liveItem?.add { add.perform() }
        else if let trailing = self.trailing { self.showMenu(at: trailing.frame) }
      }
    trailing?.reveal = project && !editing
    revealActions()
    if editing { mountEditor() } else { discardEditor() }
    needsLayout = true
    needsDisplay = true
  }

  private var decorativeControlColor: NSColor {
    #if TASKS || NOTES || JOURNAL
      resolvedColor(HaruColors.decorativeControl)
    #else
      .tertiaryLabelColor
    #endif
  }

  private var primaryTextColor: NSColor {
    #if TASKS || NOTES || JOURNAL
      HaruColors.textPrimary
    #else
      .labelColor
    #endif
  }

  private var secondaryTextColor: NSColor {
    #if TASKS || NOTES || JOURNAL
      HaruColors.textSecondary
    #else
      .secondaryLabelColor
    #endif
  }

  private var tertiaryTextColor: NSColor {
    #if TASKS || NOTES || JOURNAL
      HaruColors.textTertiary
    #else
      .tertiaryLabelColor
    #endif
  }

  private func resolvedColor(_ color: NSColor) -> NSColor {
    var out = color
    effectiveAppearance.performAsCurrentDrawingAppearance {
      out = color.usingColorSpace(.sRGB) ?? color
    }
    return out
  }

  private func updateGlyph(for next: SidebarItem) {
    guard next.style != .project, let name = next.icon else {
      glyphKey = nil
      glyph = nil
      return
    }
    let glyphSize: CGFloat = next.isFooter ? 13.5 : (next.style == .compose ? 13 : 14.5)
    let glyphWeight: NSFont.Weight = next.style == .compose ? .semibold : .medium
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let color: NSColor
      if let iconTint = next.iconTint {
        color = iconTint.usingColorSpace(.sRGB) ?? iconTint
      } else {
        let subdued = next.isFooter ? secondaryTextColor.withAlphaComponent(0.85) : secondaryTextColor
        let chosen = (next.style == .note && !next.isFooter) || next.selected ? next.tint : subdued
        color = chosen.usingColorSpace(.sRGB) ?? chosen
      }
      // Resolve dynamic colors before comparing across appearance changes.
      let key = GlyphKey(name: name, size: glyphSize, weight: glyphWeight, color: color)
      guard glyphKey != key else { return }
      glyph = symbol(name, glyphSize, glyphWeight)?.withSymbolConfiguration(
        NSImage.SymbolConfiguration(paletteColors: [color]))
      glyphKey = glyph == nil ? nil : key
    }
  }

  private func refreshAppearanceColors() {
    guard let item else { return }
    updateGlyph(for: item)
    icon?.contentTintColor = resolvedColor(item.iconTint ?? item.tint)
    disclosure?.contentTintColor = decorativeControlColor
    if item.editor != nil {
      trailing?.contentTintColor = resolvedColor(item.tint)
    } else if trailing?.reveal != true {
      trailing?.contentTintColor = decorativeControlColor
    }
    needsDisplay = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    let direction = userInterfaceLayoutDirection
    if direction != renderedDirection {
      renderedDirection = direction
      if let disclosure, let item, item.toggle != nil, item.editor == nil {
        disclosure.image = symbol(
          item.expanded ? "arrowtriangle.down.fill"
            : (rtl ? "arrowtriangle.left.fill" : "arrowtriangle.right.fill"), 7)
      }
      needsLayout = true
    }
    refreshAppearanceColors()
  }

  private func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: size, weight: weight))
  }

  private var font: NSFont {
    if let item, item.isFooter {
      return .systemFont(ofSize: 12.5, weight: item.style == .journal && item.selected ? .semibold : .regular)
    }
    return switch item?.style {
    case .caption, .journalHeading: .systemFont(ofSize: 10, weight: .semibold)
    case .journal: .systemFont(ofSize: 12, weight: item?.selected == true ? .semibold : .regular)
    case .compose: .systemFont(ofSize: 13, weight: .medium)
    default: .systemFont(ofSize: 13)
    }
  }

  private var iconX: CGFloat {
    row.minX + (item?.style == .note ? 8 : item?.style == .journal ? 10 : 9) + CGFloat(item?.depth ?? 0) * 15
  }
  private var titleX: CGFloat { iconX + (item?.style == .journal ? 26 : 28) }
  private var titleEnd: CGFloat {
    if item?.style == .project { return row.maxX - 31 - (disclosure == nil ? 0 : 20) }
    return row.maxX - (item?.style == .journal ? 10 : 8)
  }

  override func layout() {
    super.layout()
    guard let item else { return }
    primary?.frame = row
    let countWidth = item.count > 0 ? ceil((String(item.count) as NSString).size(
      withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)]).width) + 10 : 0
    clipped = (item.title as NSString).size(withAttributes: [.font: font]).width > titleEnd - titleX - countWidth
    icon?.frame = mirror(CGRect(x: iconX, y: row.midY - 12, width: 18, height: 24))
    if let disclosure {
      let length = ceil((item.title as NSString).size(withAttributes: [.font: font]).width)
      let x = min(titleX + length, titleEnd)
      disclosure.frame = mirror(CGRect(x: x, y: row.midY - 12, width: 20, height: 24))
    }
    if let trailing {
      let project = item.style == .project
      let width: CGFloat = project ? 24 : 22
      let right: CGFloat = project ? 5 : (item.style == .journalHeading ? 10 : 4)
      let y: CGFloat = item.style == .caption ? row.maxY - width : item.style == .journalHeading ? 0 : row.midY - 12
      trailing.frame = mirror(CGRect(x: row.maxX - width - right, y: y, width: width, height: width))
    }
    if let editor {
      let end = row.maxX - (item.style == .project ? 31 : 8)
      editor.frame = mirror(CGRect(x: titleX - 2, y: row.midY - 8.5, width: max(0, end - titleX + 2), height: 17))
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let item else { return }
    let tint = item.tint
    let project = item.style == .project
    let journal = item.style == .journal
    let shape = NSBezierPath(roundedRect: row, xRadius: 8, yRadius: 8)
    if item.selected || targeted || (hovering && !journal && !heading && item.style != .create) {
      let color: NSColor
      if journal || targeted { color = tint.withAlphaComponent(0.14) }
      else if item.selected {
        #if TASKS || NOTES || JOURNAL
        color = HaruColors.surfaceSelected
        #else
        color = NSColor.labelColor.withAlphaComponent(0.095)
        #endif
      } else {
        #if TASKS || NOTES || JOURNAL
        color = HaruColors.surfaceHover
        #else
        color = NSColor.labelColor.withAlphaComponent(0.06)
        #endif
      }
      color.setFill()
      shape.fill()
      if targeted && !(item.isFooter && (item.icon == "trash" || item.icon == "trash.fill")) {
        tint.withAlphaComponent(0.45).setStroke()
        shape.stroke()
      }
    }
    if editor != nil {
      let bg = project ? mirror(CGRect(x: titleX - 4, y: row.midY - 12,
        width: max(0, row.maxX - 1 - titleX), height: 24)) : row
      let path = NSBezierPath(roundedRect: bg, xRadius: 6, yRadius: 6)
      tint.withAlphaComponent(0.08).setFill()
      path.fill()
      if project { tint.withAlphaComponent(0.8).setStroke(); path.stroke() }
    }
    let scale = window?.backingScaleFactor ?? 2
    func label(_ text: String, at x: CGFloat, end: CGFloat, y: CGFloat, font: NSFont, color: NSColor) {
      guard end > x else { return }
      let paragraph = rtl ? Self.right : Self.left
      let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: paragraph]
      let height = ceil((text as NSString).size(withAttributes: attrs).height)
      let top = ((y - height / 2) * scale).rounded() / scale
      (text as NSString).draw(in: mirror(CGRect(x: x, y: top, width: end - x, height: height)), withAttributes: attrs)
    }
    if heading {
      let caption = item.style == .caption
      label(caption ? item.title.localizedUppercase : item.title, at: row.minX + (caption ? 9 : 10),
        end: row.maxX - (trailing == nil ? 0 : 34), y: caption ? row.maxY - 8 : 11,
        font: font, color: tertiaryTextColor)
      return
    }
    if let image = glyph {
      let x = iconX + 9 - image.size.width / 2 + 1 / scale
      let rect = mirror(CGRect(x: x, y: row.midY - image.size.height / 2,
        width: image.size.width, height: image.size.height))
      image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    guard editor == nil else { return }
    var end = titleEnd
    if item.count > 0 {
      let small = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
      let length = ceil((String(item.count) as NSString).size(withAttributes: [.font: small]).width)
      label(String(item.count), at: end - length - 2, end: end, y: row.midY, font: small, color: tertiaryTextColor)
      end -= length + 10
    }
    label(item.title, at: titleX, end: end, y: row.midY, font: font,
      color: (item.isFooter && !item.selected) || item.style == .create ? secondaryTextColor : primaryTextColor)
  }

  private func revealActions() {
    guard let trailing else { return }
    let visible = !trailing.reveal || hovering || panel != nil || window?.firstResponder === trailing
    if trailing.reveal { trailing.contentTintColor = panel != nil ? primaryTextColor : secondaryTextColor }
    trailing.alphaValue = visible ? 1 : 0
    trailing.setAccessibilityHidden(false)
  }

  func movePointer(to point: CGPoint) {
    let p = convert(point, from: nil)
    guard let item = liveItem, row.contains(p), window?.interaction.permits(.hover, self) == true else {
      clearHover()
      return
    }
    if !hovering { hovering = true; needsDisplay = true; revealActions() }
    guard let control = [trailing, disclosure, icon, primary].compactMap({ $0 }).first(where: { $0.frame.contains(p) }),
      let title = control.accessibilityLabel(), !title.isEmpty else { hideTip(); return }
    let text = control === icon ? String(localized: "Icon & color")
      : control.reveal ? String(localized: "List actions") : title
    guard text != hint else { return }
    hideTip()
    hint = text
    #if TASKS || NOTES || JOURNAL
    var tip = HaruTooltipContent(title: text)
    if control === primary {
      if let preview = item.tooltip?() {
        tip = preview
      } else if clipped {
        tip = HaruTooltipContent(title: item.title)
      } else {
        return
      }
    }
    tip.preferredPlacement = rtl ? .leading : .trailing
    _ = haruRequestTooltip(id: tipID, content: tip, in: row)
    #endif
  }
  private func hideTip() {
    guard hint != nil else { return }
    #if TASKS || NOTES || JOURNAL
    haruExitTooltip(id: tipID)
    #endif
    hint = nil
  }
  func clearHover() {
    hideTip()
    if hovering { hovering = false; needsDisplay = true; revealActions() }
  }

  private func mountEditor() {
    guard editor == nil, let input = liveItem?.editor else { return }
    let field = NSTextField(string: input.initial)
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.usesSingleLineMode = true
    field.font = .systemFont(ofSize: 13)
    field.placeholderString = input.placeholder
    field.setAccessibilityLabel(input.placeholder)
    field.delegate = self
    editor = field
    addSubview(field)
    DispatchQueue.main.async { [weak self, weak field] in
      guard let self, let field, self.editor === field else { return }
      self.window?.makeFirstResponder(field)
    }
  }
  private func discardEditor() {
    editor?.delegate = nil
    editor?.abortEditing()
    editor?.removeFromSuperview()
    editor = nil
  }
  private func finish(commit: Bool, input explicit: SidebarItem.Editor? = nil) {
    guard let editor else { return }
    let input = explicit ?? liveItem?.editor ?? item?.editor
    guard let input else { return }
    let value = editor.currentEditor()?.string ?? editor.stringValue
    discardEditor()
    input.finish(commit ? value : nil)
  }
  func controlTextDidEndEditing(_ obj: Notification) {
    if let editor, obj.object as? NSTextField === editor { finish(commit: true) }
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    if selector == #selector(NSResponder.cancelOperation(_:)) { finish(commit: false); return true }
    if selector == #selector(NSResponder.insertNewline(_:)) { finish(commit: true); return true }
    return false
  }

  override func rightMouseDown(with event: NSEvent) {
    showMenu(at: CGRect(origin: convert(event.locationInWindow, from: nil), size: CGSize(width: 1, height: 1)))
  }

  private func showMenu(at anchor: CGRect) {
    guard let menu = liveItem?.menu, window?.interaction.permits(.activate, self) == true else { return }
    if panel != nil { closeMenu(); return }
    hideTip()
    #if TASKS || NOTES || JOURNAL
    haruDismissTooltips()
    #endif
    let popover = NSPopover()
    let controller = menu { [weak self] in self?.closeMenu() }
    popover.delegate = self
    popover.animates = false
    popover.behavior = .transient
    popover.contentViewController = controller
    _ = controller.view
    popover.contentSize = controller.preferredContentSize
    panel = popover
    revealActions()
    popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
  }
  func popoverDidClose(_ notification: Notification) { closeMenu() }
  private func closeMenu() {
    panel?.delegate = nil
    panel?.close()
    panel = nil
    revealActions()
  }

  private func target(_ value: Bool) {
    if targeted == value { return }
    targeted = value
    item?.targeted?(value)
    needsDisplay = true
  }
  private func pasteboardValues(_ sender: NSDraggingInfo) -> [String] {
    sender.draggingPasteboard.pasteboardItems?.compactMap {
      $0.string(forType: .string) ?? $0.string(forType: .URL)
        ?? $0.string(forType: .init("public.plain-text")) ?? $0.string(forType: .init("public.text"))
    } ?? []
  }

  private func acceptsDrop(_ sender: NSDraggingInfo) -> Bool {
    guard window?.interaction.permits(.receiveDrop, self) == true,
      let item = liveItem, item.drop != nil else { return false }
    if let canDrop = item.canDrop {
      let values = pasteboardValues(sender)
      return !values.isEmpty && canDrop(values)
    }
    return true
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    draggingUpdated(sender)
  }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard acceptsDrop(sender) else {
      target(false)
      return []
    }
    target(true)
    return sender.draggingSourceOperationMask.contains(.move) ? .move : .copy
  }
  override func draggingExited(_ sender: NSDraggingInfo?) { target(false) }
  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard acceptsDrop(sender) else {
      target(false)
      return false
    }
    return true
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    defer { target(false) }
    guard acceptsDrop(sender) else { return false }
    let values = pasteboardValues(sender)
    return !values.isEmpty && liveItem?.drop?(values) == true
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window { refreshAppearanceColors(); WindowPointerRouter.attach(self, to: window) }
    #if TASKS
    if window != nil {
      MacDragController.shared.register(.init(view: self,
        isEnabled: { [weak self] in self?.liveItem?.drag != nil && self?.editor == nil },
        payload: { [weak self] in self?.liveItem?.drag.map { "list:" + $0.id } ?? "" },
        nativePreview: { [weak self] in
          guard let self else { return nil }
          return NativeDragPreview.snapshot(
            of: self,
            padding: 8,
            cornerRadius: DragDropTuning.previewCornerRadius,
            surface: NSColor.windowBackgroundColor.withAlphaComponent(0.95),
            outline: NSColor.labelColor.withAlphaComponent(0.08),
            shadow: true,
            scale: self.window?.backingScaleFactor,
            appearance: self.effectiveAppearance
          )
        },
        sourceView: { [weak self] in self },
        onBegin: { [weak self] in
          guard let self, let id = self.liveItem?.drag?.id else { return }
          let scope = self.window.map {
            DropPresentationID(windowID: $0.windowNumber, surface: "sidebar")
          }
          DragSessionCoordinator.shared.beginListDrag(id: id, sourceScope: scope)
        }, onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) }), for: self)
    }
    #endif
  }

  private func clear() {
    if let primary { window?.interaction.releasePress(primary) }
    #if TASKS
    MacDragController.shared.invalidatePress(for: self)
    #endif
    disclosure?.layer?.removeAnimation(forKey: "disclosure")
    closeMenu()
    clearHover()
    target(false)
    finish(commit: true, input: item?.editor)
  }
  override func viewWillMove(toWindow next: NSWindow?) {
    if let window, window !== next {
      WindowPointerRouter.detach(self, from: window)
      #if TASKS
      MacDragController.shared.unregister(for: self)
      #endif
      clear()
    }
    super.viewWillMove(toWindow: next)
  }
}
#endif
