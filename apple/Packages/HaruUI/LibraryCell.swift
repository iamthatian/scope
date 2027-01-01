#if os(macOS) && (NOTES || JOURNAL)
import AppKit
import SwiftUI

/// One native face serves both table rows and gallery tiles. Reuse does not
/// construct a hosting graph. Only an open menu builds its action content.
@MainActor final class LibraryCell: NSTableCellView, InteractionIdentity, HoverTarget, NSDraggingSource, NSPopoverDelegate {
  enum Content: Equatable {
    case heading(String), record(Row), continuation
    #if NOTES
      case card(Note)
    #endif
    var row: Row? {
      switch self {
      case .record(let row): return row
      #if NOTES
        case .card(let row): return row
      #endif
      default: return nil
      }
    }
    var gallery: Bool {
      #if NOTES
        if case .card = self { return true }
      #endif
      return false
    }
  }

  private struct Style: Equatable {
    let scheme: ColorScheme
    let locale: Locale
    let rtl: Bool
    let bold: Bool
    let scale: CGFloat
    let selecting, selected, loading: Bool
    let query, group: String
    let catalog: UUID
    let excerpt: String?
    let match: NSRange?
  }

  private struct Label {
    let text: NSAttributedString
    let rect: CGRect
  }
  private struct Symbol {
    let image: NSImage
    let rect: CGRect
  }

  override var isFlipped: Bool { true }
  override var wantsUpdateLayer: Bool { true }
  var measured: ((CGFloat) -> Void)?
  private weak var library: AppModel?
  private var environment = EnvironmentValues()
  private let tipID = UUID()
  private var open: ((Row) -> Void)?
  private var actions: ((Row) -> AnyView)?
  private(set) var panel: NSPopover?
  var interactionID: AnyHashable? { value?.row?.id }
  private var value: Content?
  private var style: Style!
  private var width: CGFloat = 0
  #if NOTES
    private var layoutDiscarded = false
  #endif
  private var labels = [Label]()
  private var symbols = [Symbol]()
  private var pills = [CGRect]()
  private var checkbox = CGRect.zero
  private var handle = CGRect.zero
  private var bodyRect = CGRect.zero
  private var accessibilityText = ""
  private var accessibilityItems: [NSAccessibilityElement]?
  private var progress: NSProgressIndicator?
  private(set) var hovered = false
  private var onCheckbox = false
  private var press: CGPoint?
  private var focusCheckbox = false
  #if JOURNAL
    private var trailingStart: CGFloat = 0
    private var textEnd: CGFloat = 0
    private var thumbnailKey: String?
    private var thumbnailRect = CGRect.zero
    private var thumbnail: NSImage?
    private var load: Task<Void, Never>?
  #endif

  func configure(_ content: Content, _ w: AppModel, _ env: EnvironmentValues, width: CGFloat,
    open: ((Row) -> Void)? = nil, actions: ((Row) -> AnyView)? = nil) {
    if value == nil {
      wantsLayer = true
      layerContentsRedrawPolicy = .onSetNeedsDisplay
      setAccessibilityElement(false)
      registerForDraggedTypes([.string, .URL, .init("public.text"), .init("public.plain-text")])
    }
    let id = content.row?.id
    if value?.row?.id != id || library !== w { reset() }
    library = w
    environment = env
    self.open = open
    self.actions = actions
    let selection = w.selecting
    let match = id.flatMap { w.searchPassage($0) }
    #if NOTES
      let group = w.group
    #else
      let group = ""
    #endif
    let next = Style(scheme: env.colorScheme, locale: env.locale, rtl: env.layoutDirection == .rightToLeft,
      bold: env.legibilityWeight == .bold, scale: env.displayScale, selecting: selection,
      selected: id.map { selection ? w.selection.contains($0) : w.selected == $0 } ?? false,
      loading: w.searchLoading, query: w.query, group: group, catalog: w.catalogRevision,
      excerpt: match?.0, match: match?.1)
    guard style != next || value != content || self.width != width else { return }
    style = next
    value = content
    arrange(width)
  }

  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    if size.width != width, value != nil { arrange(size.width) }
    if let progress { progress.setFrameOrigin(NSPoint(x: bounds.midX - 8, y: bounds.midY - 8)) }
  }

  private func arrange(_ width: CGFloat) {
    guard width > 0, let value, let library else { return }
    #if NOTES
      layoutDiscarded = false
    #endif
    self.width = width
    labels.removeAll(keepingCapacity: true)
    symbols.removeAll(keepingCapacity: true)
    pills.removeAll(keepingCapacity: true)
    checkbox = .zero
    handle = .zero
    accessibilityItems = nil
    progress?.removeFromSuperview()
    progress = nil
    let height: CGFloat
    switch value {
    case .heading(let title):
      #if NOTES
        accessibilityText = title.uppercased(with: style.locale)
        height = label(accessibilityText, x: 9, y: 14, size: 10, weight: .semibold, color: .secondaryLabelColor).maxY + 2
      #else
        accessibilityText = title
        height = label(title, x: 4, y: 8, size: 10, weight: .semibold, color: .secondaryLabelColor).maxY + 2
      #endif
    case .continuation:
      height = 40
      if style.loading {
        accessibilityText = String(localized: "Loading")
        let indicator = NSProgressIndicator(frame: CGRect(x: width / 2 - 8, y: 12, width: 16, height: 16))
        indicator.style = .spinning
        indicator.controlSize = .small
        addSubview(indicator)
        indicator.startAnimation(nil)
        progress = indicator
      } else {
        accessibilityText = String(localized: "Show more results")
        label(accessibilityText, x: 0, y: 12, size: 13, color: NSColor(library.kind.tint), centered: true)
      }
    #if NOTES
      case .record(let row), .card(let row):
        height = arrangeNote(row, gallery: value.gallery)
    #else
      case .record(let row):
        height = arrangeEntry(row)
    #endif
    }
    bodyRect = CGRect(x: 0, y: 0, width: width, height: height)
    if style.rtl {
      checkbox.origin.x = width - checkbox.maxX
      handle.origin.x = width - handle.maxX
    }
    measured?(height + (library.kind == .journal ? 6 : 2))
    needsDisplay = true
  }

  // Text and symbols use the same logical coordinate space as pointer and AX
  // targets. Round to backing pixels before deriving the next line's origin.
  private func snap(_ x: CGFloat) -> CGFloat { ceil(x * style.scale) / style.scale }

  @discardableResult private func label(_ text: String, x: CGFloat, y: CGFloat, maxWidth: CGFloat? = nil,
    size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor, lines: Int = 1,
    spacing: CGFloat = 0, centered: Bool = false, highlight: NSRange? = nil, digits: Bool = false) -> CGRect {
    let limit = max(1, maxWidth ?? (width - x))
    let effective = style.bold && weight == .regular ? NSFont.Weight.semibold : weight
    let font = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: effective)
      : NSFont.systemFont(ofSize: size, weight: effective)
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineSpacing = spacing
    paragraph.lineBreakMode = lines > 1 ? .byWordWrapping : .byTruncatingTail
    paragraph.alignment = centered ? .center : (style.rtl ? .right : .left)
    let value = NSMutableAttributedString(string: text, attributes: [
      .font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    if let highlight, NSMaxRange(highlight) <= value.length {
      value.addAttributes([.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.labelColor], range: highlight)
    }
    let single = max(size + 3, snap(font.ascender - font.descender + font.leading))
    let maxHeight = CGFloat(lines) * single + CGFloat(lines - 1) * spacing
    let size = value.boundingRect(with: CGSize(width: limit, height: maxHeight + single),
      options: [.usesLineFragmentOrigin, .usesFontLeading]).size
    let rect = CGRect(x: x, y: y, width: centered ? limit : min(limit, snap(size.width)),
      height: max(single, min(maxHeight, snap(size.height))))
    var drawRect = rect
    if lines > 1 { drawRect.size.width = limit }
    if style.rtl { drawRect.origin.x = width - drawRect.maxX }
    #if JOURNAL
      if x < trailingStart { textEnd = max(textEnd, rect.maxX) }
    #endif
    labels.append(Label(text: value, rect: drawRect))
    return rect
  }

  private func symbol(_ name: String, in rect: CGRect, size: CGFloat, color: NSColor = .labelColor) {
    let config = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
      .applying(.init(paletteColors: [color])).applying(.preferringMonochrome())
    guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return }
    let center = style.rtl ? width - rect.midX : rect.midX
    let origin = CGPoint(x: snap(center - image.size.width / 2), y: snap(rect.midY - image.size.height / 2))
    symbols.append(Symbol(image: image, rect: CGRect(origin: origin, size: image.size)))
  }

  #if NOTES
    private func arrangeNote(_ row: Note, gallery: Bool) -> CGFloat {
      let inset: CGFloat = gallery ? 10 : 11
      let end = width - inset
      var x = inset
      if style.selecting {
        checkbox = CGRect(x: x, y: inset, width: 15, height: 16)
        symbol(style.selected ? "checkmark.square.fill" : "square", in: checkbox, size: 13)
        x += 23
      }
      if row.pinned {
        symbol("pin.fill", in: CGRect(x: x, y: inset, width: 14, height: 16), size: 13, color: gallery ? .labelColor : NSColor(Kind.notes.tint))
        x += 20
      }
      handle = label(row.name, x: x, y: inset, maxWidth: end - x, size: 13, weight: .bold, lines: 2)
      var y = handle.maxY
      let preview = style.excerpt ?? row.listPreview(matching: style.query)
      if let preview {
        y = label(preview, x: inset, y: y + 6, maxWidth: end - inset, size: gallery ? 12 : 13,
          color: .secondaryLabelColor, lines: gallery ? 4 : 2,
          spacing: gallery || style.match != nil ? 0 : 2, highlight: style.match).maxY
      }
      let date = gallery ? row.modified.formatted(date: .long, time: .omitted) : row.modified.formatted(.dateTime.month().day())
      let stamp = label(date, x: inset, y: gallery ? 137 : y + 6, maxWidth: end - inset, size: 10, color: .secondaryLabelColor)
      var summary = [row.name, preview, date].compactMap { $0 }
      if row.pinned { summary.insert(String(localized: "Pinned"), at: 0) }
      if !gallery, row.collectionID != nil, style.group.isEmpty, let library {
        let folder = library.catalog.label(row.collectionID)
        let x = stamp.maxX + 8
        symbol("folder", in: CGRect(x: x, y: stamp.minY, width: 14, height: stamp.height), size: 10, color: .secondaryLabelColor)
        label(folder, x: x + 20, y: stamp.minY, maxWidth: end - x - 20, size: 10, color: .secondaryLabelColor)
        summary.append(folder)
      }
      accessibilityText = summary.joined(separator: ", ")
      return gallery ? 160 : stamp.maxY + inset
    }
  #else
    private func arrangeEntry(_ row: Entry) -> CGFloat {
      var x: CGFloat = 12
      if style.selecting {
        checkbox = CGRect(x: x, y: 14, width: 18, height: 18)
        symbol(style.selected ? "checkmark.square.fill" : "square", in: checkbox, size: 15,
          color: style.selected ? NSColor(Kind.journal.tint) : .secondaryLabelColor)
        x += 27.5
      }
      let dateColor = Calendar.current.isDateInToday(row.date) ? NSColor(Kind.journal.tint) : .secondaryLabelColor
      let weekday = label(row.date.formatted(.dateTime.weekday(.abbreviated)), x: x, y: 12, maxWidth: 32,
        size: 10, weight: .semibold, color: dateColor, centered: true)
      let day = label(row.date.formatted(.dateTime.day()), x: x, y: weekday.maxY + 2, maxWidth: 32,
        size: 15, weight: .semibold, color: dateColor, centered: true, digits: true)
      handle = weekday.union(day)
      x += 44
      let key = row.orderedAttachments.first { $0.kind == .image }?.key
      let end = width - 12 - (key == nil ? 0 : 56)
      thumbnailRect = CGRect(x: style.rtl ? 12 : width - 56, y: 12, width: 44, height: 44)
      if key != thumbnailKey {
        load?.cancel()
        load = nil
        thumbnailKey = key
        thumbnail = nil
      }
      loadThumbnail()
      let time = row.date.formatted(date: .omitted, time: .shortened)
      let length = snap((time as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)]).width)
      trailingStart = end - length
      textEnd = x
      label(time, x: end - length, y: 14, maxWidth: length, size: 10, color: .secondaryLabelColor, digits: true)
      var y = label(row.name, x: x, y: 12, maxWidth: end - length - 10 - x, size: 12, weight: .semibold).maxY
      let preview = style.excerpt ?? row.cleanPreview(matching: style.query)
      if !preview.isEmpty {
        y = label(style.match == nil ? twoLinePreview(preview) : preview, x: x, y: y + 4,
          maxWidth: end - x, size: 12, color: .secondaryLabelColor, lines: 2, highlight: style.match).maxY
      }
      let moods = row.resolvedMoods
      let place = row.primaryPlaceLabel
      if !moods.isEmpty || place != nil {
        y += 5
        for mood in moods.prefix(2) where x + 12 < end {
          let rect = label(mood.mood, x: x + 6, y: y + 2, maxWidth: end - x - 12, size: 10, weight: .medium, color: NSColor(Kind.journal.tint))
          pills.append(rect.insetBy(dx: -6, dy: -2))
          x = rect.maxX + 12
        }
        if moods.count > 2, x < end {
          x = label("+\(moods.count - 2)", x: x, y: y + 2, maxWidth: end - x, size: 10, color: .secondaryLabelColor).maxX + 6
        }
        if let place, !place.isEmpty, x + 16 < end {
          symbol("mappin", in: CGRect(x: x, y: y + 2, width: 10, height: 12), size: 10, color: .secondaryLabelColor)
          label(place, x: x + 16, y: y + 2, maxWidth: end - x - 16, size: 10, color: .secondaryLabelColor)
        }
        y += 17
      }
      if !moods.isEmpty || place != nil { textEnd = width }
      accessibilityText = ([row.date.formatted(), row.name, preview] + moods.map(\.mood) + [place ?? ""])
        .filter { !$0.isEmpty }.joined(separator: ", ")
      return max(day.maxY, y - 0.5, key == nil ? 0 : 56) + 12
    }

    private func loadThumbnail() {
      guard window != nil, load == nil, thumbnail == nil,
        let key = thumbnailKey, let id = value?.row?.id else { return }
      let scale = window?.backingScaleFactor ?? 2
      load = Task { [weak self] in
        guard let library = self?.library,
          let image = await EntryThumbnail.load(key, id: id, from: library, scale: scale),
          !Task.isCancelled, let self, self.value?.row?.id == id, self.thumbnailKey == key else { return }
        self.thumbnail = NSImage(cgImage: image, size: .zero)
        self.needsDisplay = true
      }
    }
  #endif

  override func updateLayer() {
    let scale = style?.scale ?? 1
    #if JOURNAL
      // The timeline often spans a wide window. Keep the text and trailing
      // time at native scale, stretching only a blank strip of paper between
      // them. Full-width previews and metadata always get the full surface.
      let gap = floor(trailingStart - textEnd - 40)
      if value?.row != nil, style?.rtl == false, gap > 32 {
        let painted = bounds.width - gap
        updateTaskBacking(scale: scale, paintedWidth: painted) { render(omitting: gap) }
        layer?.contentsGravity = .resize
        layer?.contentsCenter = CGRect(x: floor(textEnd + 22) / painted, y: 0, width: 1 / painted, height: 1)
        return
      }
      layer?.contentsCenter = CGRect(x: 0, y: 0, width: 1, height: 1)
    #endif
    updateTaskBacking(scale: scale) { render() }
  }

  override func draw(_ dirtyRect: NSRect) { render() }

  private func render(omitting gap: CGFloat = 0) {
    guard let value, let style else { return }
    var bodyRect = self.bodyRect
    bodyRect.size.width -= gap
    #if JOURNAL
      let thumbnailRect = self.thumbnailRect.offsetBy(dx: -gap, dy: 0)
    #endif
    func fill(_ rect: CGRect, _ radius: CGFloat, _ color: NSColor) {
      color.setFill()
      let shape = RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect)
      NSBezierPath(cgPath: shape.cgPath).fill()
    }
    if value.row != nil {
      #if NOTES
        if value.gallery {
          if hovered { fill(bodyRect, 8, NSColor(Color.primary.opacity(0.045))) }
          fill(bodyRect, 10, NSColor(style.selected ? Kind.notes.tint.opacity(0.16) : HaruColors.secondaryTone(opacity: 0.08)))
        } else if style.selected || hovered {
          fill(bodyRect, 8, NSColor(style.selected ? HaruColors.surfaceSelected : HaruColors.primaryTone(opacity: 0.06)))
        }
      #else
        if hovered { fill(bodyRect, 8, NSColor(Color.primary.opacity(0.045))) }
        fill(bodyRect, 10, NSColor(HaruColors.surfaceSidebar))
        NSColor(style.selecting && style.selected ? Kind.journal.tint.opacity(0.55) : HaruColors.primaryTone(opacity: 0.07)).setStroke()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: bodyRect).addClip()
        NSBezierPath(cgPath: RoundedRectangle(cornerRadius: 10).path(in: bodyRect).cgPath).stroke()
        NSGraphicsContext.restoreGraphicsState()
        for var rect in pills {
          if style.rtl { rect.origin.x = width - rect.maxX }
          fill(rect, rect.height / 2, NSColor(Kind.journal.tint.opacity(0.12)))
        }
        if thumbnailKey != nil {
          if let image = thumbnail, image.size.width > 0, image.size.height > 0 {
            let side = min(image.size.width, image.size.height)
            let source = CGRect(x: (image.size.width - side) / 2, y: (image.size.height - side) / 2, width: side, height: side)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: thumbnailRect, xRadius: 7, yRadius: 7).addClip()
            image.draw(in: thumbnailRect, from: source, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
          } else { fill(thumbnailRect, 7, NSColor(HaruColors.primaryTone(opacity: 0.06))) }
        }
      #endif
    }
    for label in labels {
      var rect = label.rect
      #if JOURNAL
        if rect.minX >= trailingStart { rect.origin.x -= gap }
      #endif
      label.text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
    }
    for symbol in symbols {
      symbol.image.draw(in: symbol.rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    if window?.firstResponder === self {
      NSColor.keyboardFocusIndicatorColor.setStroke()
      let rect = focusCheckbox && !checkbox.isEmpty ? checkbox : bodyRect.insetBy(dx: 1, dy: 1)
      NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).stroke()
    }
  }

  private func reset() {
    window?.interaction.releasePress(self)
    clearHover()
    environment.haruTooltipCoordinator?.invalidateTrigger(id: tipID)
    panel?.close()
    panel = nil
    press = nil
    focusCheckbox = false
    accessibilityItems = nil
    #if JOURNAL
      load?.cancel()
      load = nil
      thumbnailKey = nil
      thumbnail = nil
    #endif
  }

  override func viewWillMove(toWindow next: NSWindow?) {
    if let window, window !== next {
      window.interaction.releasePress(self)
      WindowPointerRouter.detach(self, from: window)
      clearHover()
      environment.haruTooltipCoordinator?.invalidateTrigger(id: tipID)
      panel?.close()
      press = nil
      layer?.contents = nil
      #if NOTES
        // Both reuse pools can keep detached views alive. Drop the rendered
        // text immediately, even if the cell is never dequeued again.
        labels.removeAll()
        symbols.removeAll()
        accessibilityItems = nil
        accessibilityText = ""
        layoutDiscarded = true
      #endif
      #if JOURNAL
        load?.cancel()
        load = nil
        thumbnail = nil
      #endif
    }
    super.viewWillMove(toWindow: next)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window {
      #if NOTES
        if layoutDiscarded { arrange(bounds.width) }
      #endif
      WindowPointerRouter.attach(self, to: window)
      needsDisplay = true
      #if JOURNAL
        loadThumbnail()
      #endif
    }
  }

  private var checkLabel: String {
    #if NOTES
      return style.selected ? String(localized: "Deselect") : String(localized: "Select")
    #else
      return style.selected ? String(localized: "Deselect entry") : String(localized: "Select entry")
    #endif
  }

  func movePointer(to point: CGPoint) {
    let local = convert(point, from: nil)
    guard let row = value?.row, environment.isEnabled, bodyRect.contains(local) else { clearHover(); return }
    let check = checkbox.contains(local)
    guard !hovered || onCheckbox != check else { return }
    hovered = true
    onCheckbox = check
    needsDisplay = true
    guard !check, let title = labels.first, title.text.size().width > title.rect.width else {
      haruExitTooltip(id: tipID, coordinator: environment.haruTooltipCoordinator)
      return
    }
    _ = haruRequestTooltip(id: tipID, content: HaruTooltipContent(title: row.name),
      in: title.rect, coordinator: environment.haruTooltipCoordinator)
  }

  func clearHover() {
    if hovered {
      hovered = false
      haruExitTooltip(id: tipID, coordinator: environment.haruTooltipCoordinator)
      needsDisplay = true
    }
  }

  override func rightMouseDown(with event: NSEvent) { showMenu(at: convert(event.locationInWindow, from: nil)) }

  private func showMenu(at point: CGPoint) {
    guard let row = value?.row, let actions, environment.isEnabled, window != nil else { return }
    clearHover()
    environment.haruTooltipCoordinator?.invalidateTrigger(id: tipID)
    panel?.close()
    let popover = NSPopover()
    popover.behavior = .transient
    popover.animates = false
    popover.delegate = self
    let root = HaruActionList(close: { [weak popover] in popover?.close() }) { actions(row) }
      .background(HaruColors.surfacePopover)
      .haruTooltipHost()
      .environment(\.self, environment)
    let controller = NSHostingController(rootView: root)
    controller.sizingOptions = [.preferredContentSize]
    popover.contentViewController = controller
    popover.contentSize = controller.view.fittingSize
    panel = popover
    popover.show(relativeTo: CGRect(origin: point, size: CGSize(width: 1, height: 1)), of: self, preferredEdge: .maxY)
  }

  func popoverDidClose(_ notification: Notification) {
    if notification.object as? NSPopover === panel { panel = nil }
  }

  private func activate(_ check: Bool) {
    guard let library, environment.isEnabled else { return }
    if let row = value?.row {
      if check && !checkbox.isEmpty { library.toggleSelection(row.id, in: library.visible) }
      else { open?(row) }
    } else if value == .continuation && !style.loading { library.loadMoreSearch() }
  }

  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
    guard let policy = window?.interaction, policy.permits(.activate, self) else { return }
    policy.capture(self) { [weak self] in self?.press = nil }
    press = convert(event.locationInWindow, from: nil)
  }

  override func mouseUp(with event: NSEvent) {
    guard let press else { return }
    window?.interaction.releasePress(self)
    self.press = nil
    let point = convert(event.locationInWindow, from: nil)
    guard bodyRect.contains(press), bodyRect.contains(point) else {
      if library?.selecting == true { library?.endSelection() }
      return
    }
    if checkbox.contains(press) == checkbox.contains(point) { activate(checkbox.contains(press)) }
  }

  override var acceptsFirstResponder: Bool {
    NSApp.isFullKeyboardAccessEnabled && (value?.row != nil || (value == .continuation && !style.loading))
  }
  override func becomeFirstResponder() -> Bool {
    needsDisplay = true
    focusCheckbox = false
    return true
  }
  override func resignFirstResponder() -> Bool { needsDisplay = true; return true }
  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 36, 49, 76: activate(focusCheckbox)
    case 48 where !checkbox.isEmpty && event.modifierFlags.contains(.shift) == focusCheckbox:
      focusCheckbox.toggle()
      needsDisplay = true
    default: super.keyDown(with: event)
    }
  }

  private final class CellAction: NSAccessibilityElement {
    var action: (() -> Void)?
    var menu: (() -> Void)?
    override func accessibilityPerformPress() -> Bool {
      guard let action else { return false }
      action()
      return true
    }
    override func accessibilityPerformShowMenu() -> Bool {
      guard let menu else { return false }
      menu()
      return true
    }
  }

  override func accessibilityChildren() -> [Any]? {
    if let accessibilityItems { return accessibilityItems }
    guard let value else { return [] }
    if let progress { return [progress] }
    let id = value.row?.id
    let enabled = id != nil || value == .continuation
    var result = [CellAction]()
    for check in (checkbox.isEmpty ? [false] : [true, false]) {
      let element = CellAction()
      element.setAccessibilityParent(self)
      element.setAccessibilityRole(check ? .checkBox : (enabled ? .button : NSAccessibility.Role(rawValue: "AXHeading")))
      element.setAccessibilityEnabled(environment.isEnabled)
      if check { element.setAccessibilityValue(style.selected) }
      else if id != nil { element.setAccessibilitySelected(style.selected) }
      element.setAccessibilityLabel(check ? checkLabel : accessibilityText)
      element.setAccessibilityFrameInParentSpace(check ? checkbox : bodyRect)
      if enabled {
        element.action = { [weak self] in
          guard let self, self.value?.row?.id == id else { return }
          self.activate(check)
        }
      }
      if actions != nil {
        element.menu = { [weak self] in
          guard let self, self.value?.row?.id == id else { return }
          let visible = self.visibleRect.intersection(self.bodyRect)
          guard !visible.isEmpty else { return }
          self.showMenu(at: CGPoint(x: visible.midX, y: visible.midY))
        }
      }
      result.append(element)
    }
    accessibilityItems = result
    return result
  }

  override func mouseDragged(with event: NSEvent) {
    guard let press else { return }
    window?.interaction.releasePress(self)
    let point = convert(event.locationInWindow, from: nil)
    guard hypot(point.x - press.x, point.y - press.y) >= DragDropTuning.activationDistance else { return }
    self.press = nil
    guard let row = value?.row, handle.contains(press) else { return }
    guard let item = makeReferenceItem() else { return }
    let scope = window.map { DropPresentationID(windowID: $0.windowNumber, surface: "library") }
    DragSessionCoordinator.shared.beginReferenceDrag(payload: row.referenceText, sourceScope: scope)
    DragSessionCoordinator.shared.beginDragging()
    let session = beginDraggingSession(with: [item], event: event, source: self)
    session.draggingFormation = .none
  }

  func makeReferenceItem() -> NSDraggingItem? {
    guard let row = value?.row, window != nil, environment.isEnabled else { return nil }
    #if NOTES
      let source = bodyRect.intersection(bounds)
    #else
      let source = handle
    #endif
    guard !source.isEmpty else { return nil }
    let padding: CGFloat = 6
    let image: NSImage
    let draggingRect: NSRect
    if let snap = NativeDragPreview.snapshot(
      of: self,
      rect: source,
      padding: padding,
      cornerRadius: DragDropTuning.previewCornerRadius,
      surface: NSColor.windowBackgroundColor,
      outline: NSColor.labelColor.withAlphaComponent(0.08),
      shadow: true,
      scale: window?.backingScaleFactor,
      appearance: effectiveAppearance
    ) {
      image = snap
      draggingRect = source.insetBy(dx: -padding, dy: -padding)
    } else if let bitmap = bitmapImageRepForCachingDisplay(in: source) {
      cacheDisplay(in: source, to: bitmap)
      let fallback = NSImage(size: source.size)
      fallback.addRepresentation(bitmap)
      image = fallback
      draggingRect = source
    } else {
      return nil
    }
    let item = NSDraggingItem(pasteboardWriter: row.referenceText as NSString)
    item.setDraggingFrame(draggingRect, contents: image)
    return item
  }

  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    .copy
  }

  func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    DragSessionCoordinator.shared.endDrag(committed: operation != [])
  }

  private func reference(_ sender: NSDraggingInfo) -> String? {
    guard let row = value?.row, !row.trashed, row.revision > 0,
      let items = sender.draggingPasteboard.pasteboardItems, items.count == 1, let item = items.first,
      let type = item.availableType(from: [.string, .URL, .init("public.text"), .init("public.plain-text")]),
      let text = item.string(forType: type), let ref = EntityRef.parse(text),
      ref != EntityRef(domain: Row.domain, id: row.id) else { return nil }
    return text
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { reference(sender) == nil ? [] : .copy }
  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { reference(sender) != nil }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard let text = reference(sender), let row = value?.row else { return false }
    return library?.linkDropped([text], to: row) == true
  }
}
#endif
