#if TASKS
import Combine
#if os(macOS)
import AppKit

// MARK: - Native Composer Layout Primitives

private final class ComposerFlippedView: NSView {
  override var isFlipped: Bool { true }
}

/// Wrapping property flow with a cached measurement pass, restored from the
/// pre-migration `TaskPropertyFlowLayout`. Chips keep their identity so an open
/// picker anchored to a chip is not invalidated while editing that property.
@MainActor final class ComposerFlowView: NSView {
  private var items: [(key: String, view: NSView)] = []
  private var measuredSizes: [CGSize] = []
  private var positions: [CGPoint] = []
  private var cachedWidth: CGFloat = -1
  private var cachedSize: CGSize = .zero
  private var needsMeasurement = true
  let spacing: CGFloat
  let lineSpacing: CGFloat

  init(spacing: CGFloat = 6, lineSpacing: CGFloat = 6) {
    self.spacing = spacing
    self.lineSpacing = lineSpacing
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isFlipped: Bool { true }

  func setItems(_ next: [(key: String, view: NSView)]) {
    let same = next.count == items.count
      && zip(items, next).allSatisfy { pair in
        pair.0.key == pair.1.key && pair.0.view === pair.1.view
      }
    for (key, view) in items where !next.contains(where: { $0.key == key && $0.view === view }) {
      view.removeFromSuperview()
    }
    items = next
    for (_, view) in next where view.superview !== self {
      addSubview(view)
    }
    if !same {
      needsMeasurement = true
      cachedWidth = -1
      invalidateIntrinsicContentSize()
      needsLayout = true
    }
  }

  func invalidateSizes() {
    needsMeasurement = true
    cachedWidth = -1
    invalidateIntrinsicContentSize()
    needsLayout = true
  }

  private func size(of view: NSView) -> CGSize {
    let intrinsic = view.intrinsicContentSize
    if intrinsic.width != NSView.noIntrinsicMetric, intrinsic.width > 0,
      intrinsic.height != NSView.noIntrinsicMetric, intrinsic.height > 0
    {
      return CGSize(width: ceil(intrinsic.width), height: ceil(intrinsic.height))
    }
    view.layoutSubtreeIfNeeded()
    let fitting = view.fittingSize
    if fitting.width > 0, fitting.height > 0 {
      return CGSize(width: ceil(fitting.width), height: ceil(fitting.height))
    }
    if view.bounds.width > 0, view.bounds.height > 0 {
      return CGSize(width: ceil(view.bounds.width), height: ceil(view.bounds.height))
    }
    return CGSize(width: 24, height: 24)
  }

  @discardableResult
  func arrange(width: CGFloat) -> CGSize {
    let usable = max(0, width)
    guard usable > 0 else { return CGSize(width: 0, height: cachedSize.height) }
    if !needsMeasurement, cachedWidth == usable {
      return cachedSize
    }
    if needsMeasurement || measuredSizes.count != items.count {
      measuredSizes = items.map { size(of: $0.view) }
      needsMeasurement = false
    }
    positions = Array(repeating: .zero, count: items.count)
    cachedWidth = usable
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    var first = 0
    var y: CGFloat = 0
    var widest: CGFloat = 0
    while first < items.count {
      var last = first
      var x: CGFloat = 0
      var height: CGFloat = 0
      while last < items.count {
        let item = measuredSizes[last]
        let start = last == first ? 0 : x + spacing
        if last > first, start + item.width > usable { break }
        let drawX = rtl ? usable - start - item.width : start
        positions[last] = CGPoint(x: drawX, y: y)
        x = start + item.width
        height = max(height, item.height)
        last += 1
      }
      for i in first..<last {
        positions[i].y = y + (height - measuredSizes[i].height) / 2
      }
      widest = max(widest, x)
      y += height
      if last < items.count { y += lineSpacing }
      first = last
    }
    cachedSize = CGSize(width: min(usable, widest), height: y)
    for (index, item) in items.enumerated() where index < positions.count {
      let size = measuredSizes[index]
      item.view.frame = CGRect(origin: positions[index], size: size)
    }
    return cachedSize
  }

  override func layout() {
    super.layout()
    _ = arrange(width: bounds.width)
  }

  override var intrinsicContentSize: NSSize {
    let size = arrange(width: max(1, bounds.width))
    return NSSize(width: NSView.noIntrinsicMetric, height: size.height)
  }
}

/// Native property/action chip restored from the former SwiftUI composer chips.
@MainActor final class ComposerChipButton: HaruTooltipNSButton {
  struct Capsule {
    let title: String
    let color: String?
  }

  var onClick: () -> Void = {}
  private var displayTitle = ""
  private var symbolName: String?
  private var symbolTint: NSColor?
  private var titleColor: NSColor = HaruColors.textSecondary
  private var backgroundColor: NSColor?
  private var cornerRadius: CGFloat = 7
  private var glyph: TaskPriorityGlyph?
  private var capsules: [Capsule] = []
  private var overflowCount = 0
  private var horizontalPadding: CGFloat = 8
  private var verticalPadding: CGFloat = 4.5
  private var fontSize: CGFloat = 12.5
  private var fontWeight: NSFont.Weight = .medium
  private var maxTitleWidth: CGFloat?
  private var accessibilityText = ""

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    isBordered = false
    target = self
    action = #selector(activate)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isFlipped: Bool { true }

  override var isHighlighted: Bool {
    didSet { needsDisplay = true }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  func configure(
    title: String,
    symbol: String? = nil,
    symbolTint: NSColor? = nil,
    titleColor: NSColor = HaruColors.textSecondary,
    background: NSColor? = nil,
    glyph: TaskPriorityGlyph? = nil,
    capsules: [Capsule] = [],
    overflow: Int = 0,
    accessibility: String,
    tooltip: HaruTooltipContent? = nil,
    horizontalPadding: CGFloat = 8,
    verticalPadding: CGFloat = 4.5,
    fontSize: CGFloat = 12.5,
    fontWeight: NSFont.Weight = .medium,
    maxTitleWidth: CGFloat? = nil,
    cornerRadius: CGFloat = 7
  ) {
    displayTitle = title
    symbolName = symbol
    self.symbolTint = symbolTint
    self.titleColor = titleColor
    backgroundColor = background
    self.glyph = glyph
    self.capsules = capsules
    overflowCount = overflow
    accessibilityText = accessibility
    self.horizontalPadding = horizontalPadding
    self.verticalPadding = verticalPadding
    self.fontSize = fontSize
    self.fontWeight = fontWeight
    self.maxTitleWidth = maxTitleWidth
    self.cornerRadius = cornerRadius
    self.title = title.isEmpty ? accessibility : title
    setAccessibilityLabel(accessibility)
    haruTip = tooltip
    needsDisplay = true
    invalidateIntrinsicContentSize()
  }

  @objc private func activate() {
    guard isEnabled, window?.interaction.permits(.activate, self) != false else { return }
    onClick()
  }

  private func titleFont() -> NSFont { .systemFont(ofSize: fontSize, weight: fontWeight) }
  nonisolated private func capsuleFont() -> NSFont { .systemFont(ofSize: 11.5, weight: .regular) }

  private func titleWidth() -> CGFloat {
    guard !displayTitle.isEmpty else { return 0 }
    let width = ceil((displayTitle as NSString).size(withAttributes: [.font: titleFont()]).width)
    if let maxTitleWidth { return min(width, maxTitleWidth) }
    return width
  }

  nonisolated private func capsuleSize(_ title: String) -> CGSize {
    let width = ceil((title as NSString).size(withAttributes: [.font: capsuleFont()]).width)
    return CGSize(width: width + 12, height: 17)
  }

  private func innerSize() -> CGSize {
    var width: CGFloat = 0
    var height: CGFloat = 0
    var hasComponent = false
    func append(_ component: CGFloat, _ componentHeight: CGFloat) {
      if hasComponent { width += 4.5 }
      width += component
      height = max(height, componentHeight)
      hasComponent = true
    }
    if glyph != nil {
      append(12, 12)
    } else if symbolName != nil {
      append(12, 12)
    }
    let textWidth = titleWidth()
    if textWidth > 0 {
      let textHeight = ceil((displayTitle as NSString).size(withAttributes: [.font: titleFont()]).height)
      append(textWidth, textHeight)
    }
    if !capsules.isEmpty || overflowCount > 0 {
      var first = true
      for capsule in capsules.prefix(3) {
        let size = capsuleSize(capsule.title)
        if !first { width += 4 }
        width += size.width
        height = max(height, size.height)
        first = false
      }
      if overflowCount > 0 {
        let size = capsuleSize("+\(overflowCount)")
        if !first { width += 4 }
        width += size.width
        height = max(height, size.height)
      }
    }
    return CGSize(width: width, height: height)
  }

  override var intrinsicContentSize: NSSize {
    let inner = innerSize()
    return NSSize(
      width: ceil(inner.width + 2 * horizontalPadding),
      height: ceil(max(24, inner.height + 2 * verticalPadding)))
  }

  override func draw(_ dirtyRect: NSRect) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      if let background = backgroundColor {
        let fill = isHighlighted ? background.withAlphaComponent(min(1, background.alphaComponent + 0.08)) : background
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
      }
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let inner = innerSize()
      var x = rtl ? bounds.width - horizontalPadding - inner.width : horizontalPadding
      let midY = bounds.midY
      if let glyph {
        let image = TaskGlyphImages.priority(glyph, size: 12)
        image.draw(
          in: CGRect(x: x, y: midY - 6, width: 12, height: 12), from: .zero,
          operation: .sourceOver, fraction: isEnabled ? 1 : 0.4, respectFlipped: true, hints: nil)
        x += 12 + 4.5
      } else if let symbolName {
        let config = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
          .applying(.init(paletteColors: [symbolTint ?? titleColor]))
        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
          .withSymbolConfiguration(config)
        {
          let size = image.size
          image.draw(
            in: CGRect(x: x + (12 - size.width) / 2, y: midY - size.height / 2,
              width: size.width, height: size.height),
            from: .zero, operation: .sourceOver, fraction: isEnabled ? 1 : 0.4, respectFlipped: true, hints: nil)
        }
        x += 12 + 4.5
      }
      let textWidth = titleWidth()
      if textWidth > 0 {
        let font = self.titleFont()
        let height = ceil(font.ascender - font.descender + font.leading)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = rtl ? .right : .left
        let attrs: [NSAttributedString.Key: Any] = [
          .font: font,
          .foregroundColor: isEnabled ? titleColor : titleColor.withAlphaComponent(0.45),
          .paragraphStyle: paragraph,
        ]
        let rawHeight = ceil((displayTitle as NSString).size(withAttributes: [.font: font]).height)
        let rect = CGRect(
          x: rtl ? x + textWidth - textWidth : x,
          y: round(midY - rawHeight / 2), width: textWidth, height: rawHeight)
        (displayTitle as NSString).draw(
          in: rect, withAttributes: attrs)
        x += textWidth + 4.5
        _ = height
      }
      if !capsules.isEmpty || overflowCount > 0 {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        func drawCapsule(_ title: String, color: String?, at origin: inout CGPoint) {
          let size = capsuleSize(title)
          let base = TagColor.resolved(color) ?? HaruColors.textSecondary
          let rounded = CGRect(x: origin.x, y: round(midY - size.height / 2), width: size.width, height: size.height)
          if color != nil {
            base.withAlphaComponent(LabelAppearance.opacity(dark: dark, active: false)).setFill()
          } else {
            HaruColors.primaryTone(opacity: 0.06).setFill()
          }
          NSBezierPath(roundedRect: rounded, xRadius: 5, yRadius: 5).fill()
          let ink = color != nil ? LabelAppearance.ink(base, dark: dark, contrast: contrast) : HaruColors.textSecondary
          let attrs: [NSAttributedString.Key: Any] = [.font: capsuleFont(), .foregroundColor: ink]
          let textHeight = ceil((title as NSString).size(withAttributes: [.font: capsuleFont()]).height)
          (title as NSString).draw(
            in: CGRect(x: rounded.minX + 6, y: round(rounded.midY - textHeight / 2),
              width: rounded.width - 12, height: textHeight),
            withAttributes: attrs)
          origin.x += size.width + 4
        }
        var origin = CGPoint(x: x, y: 0)
        for capsule in capsules.prefix(3) {
          drawCapsule(capsule.title, color: capsule.color, at: &origin)
        }
        if overflowCount > 0 {
          drawCapsule("+\(overflowCount)", color: nil, at: &origin)
        }
      }
    }
  }
}

private final class ComposerSmallButton: HaruTooltipNSButton {
  private var onClick: () -> Void = {}

  init(symbol: String, label: String, tint: NSColor = HaruColors.textSecondary, onClick: @escaping () -> Void) {
    self.onClick = onClick
    super.init(frame: .zero)
    isBordered = false
    imagePosition = .imageOnly
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
    contentTintColor = tint
    setAccessibilityLabel(label)
    haruTip = HaruTooltipContent(title: label)
    target = self
    action = #selector(activate)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  @objc private func activate() {
    guard window?.interaction.permits(.activate, self) != false else { return }
    onClick()
  }
}

private final class ComposerTextInput: NSTextField, NSTextFieldDelegate {
  var onChange: ((String) -> Void)?
  var onSubmit: (() -> Void)?

  init(placeholder: String, font: NSFont, accessibilityLabel: String) {
    super.init(frame: .zero)
    isBordered = false
    isBezeled = false
    drawsBackground = false
    focusRingType = .none
    self.font = font
    placeholderString = placeholder
    setAccessibilityLabel(accessibilityLabel)
    delegate = self
    usesSingleLineMode = true
    cell?.isScrollable = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func controlTextDidChange(_ obj: Notification) {
    guard (currentEditor() as? NSTextView)?.hasMarkedText() != true else { return }
    onChange?(stringValue)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    if commandSelector == #selector(NSResponder.insertNewline(_:)) {
      onSubmit?()
      return true
    }
    return false
  }
}

// MARK: - Subtasks

@MainActor final class ComposerSubtasksView: NSView {
  private let w: TaskList
  private weak var coordinator: TaskComposerCoordinator?
  private let plusIcon = NSImageView()
  private let addField: ComposerTextInput
  private var rowIcons: [NSImageView] = []
  private var rowLabels: [NSTextField] = []
  private var rowRemoves: [ComposerSmallButton] = []
  private var canAdd = true

  init(w: TaskList, coordinator: TaskComposerCoordinator) {
    self.w = w
    self.coordinator = coordinator
    addField = ComposerTextInput(
      placeholder: String(localized: "Add subtask…"),
      font: .systemFont(ofSize: 13),
      accessibilityLabel: String(localized: "Add subtask…"))
    super.init(frame: .zero)
    plusIcon.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 11, weight: .medium))
    plusIcon.contentTintColor = HaruColors.textSecondary
    addSubview(plusIcon)
    addSubview(addField)
    addField.onChange = { [weak self] value in self?.coordinator?.pendingSubtaskText = value }
    addField.onSubmit = { [weak self] in self?.commit() }
    reload()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isFlipped: Bool { true }

  private var subtasks: [String] { coordinator?.draft.subtasks ?? [] }

  var canAddDraftChild: Bool {
    guard let coordinator else { return false }
    guard let parent = coordinator.effectiveParentID.flatMap(UUID.init(uuidString:)) else { return true }
    return w.canAddSubtask(to: parent, additionalDepth: 1)
  }

  func reload() {
    let titles = subtasks
    for view in rowIcons { view.removeFromSuperview() }
    for view in rowLabels { view.removeFromSuperview() }
    for view in rowRemoves { view.removeFromSuperview() }
    rowIcons.removeAll()
    rowLabels.removeAll()
    rowRemoves.removeAll()
    canAdd = canAddDraftChild
    for (index, title) in titles.enumerated() {
      let icon = NSImageView()
      icon.image = NSImage(systemSymbolName: "circle", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
      icon.contentTintColor = HaruColors.textTertiary
      addSubview(icon)
      rowIcons.append(icon)
      let label = NSTextField(labelWithString: title)
      label.font = .systemFont(ofSize: 13)
      label.textColor = HaruColors.textPrimary
      label.lineBreakMode = .byTruncatingTail
      addSubview(label)
      rowLabels.append(label)
      let remove = ComposerSmallButton(
        symbol: "xmark",
        label: String(localized: "Remove subtask \(title)"))
      { [weak self] in
        guard let self else { return }
        guard self.coordinator?.draft.subtasks.indices.contains(index) == true else { return }
        self.coordinator?.draft.subtasks.remove(at: index)
      }
      addSubview(remove)
      rowRemoves.append(remove)
    }
    plusIcon.isHidden = !canAdd
    addField.isHidden = !canAdd
    needsLayout = true
  }

  func syncPendingText() {
    let pending = coordinator?.pendingSubtaskText ?? ""
    if addField.stringValue != pending { addField.stringValue = pending }
  }

  func focusAddField() {
    guard canAdd, addField.window != nil else { return }
    addField.window?.makeFirstResponder(addField)
  }

  private func commit() {
    let trimmed = addField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    coordinator?.draft.subtasks.append(trimmed)
    coordinator?.pendingSubtaskText = ""
    addField.stringValue = ""
  }

  private var rowHeight: CGFloat = 22
  private var rowSpacing: CGFloat = 4
  private var addRowHeight: CGFloat = 24
  private let topInset: CGFloat = 2

  func height(forWidth width: CGFloat) -> CGFloat {
    let count = subtasks.count
    guard count > 0 || canAdd else { return 0 }
    var height = topInset
    if count > 0 {
      height += CGFloat(count) * rowHeight + CGFloat(count - 1) * rowSpacing
    }
    if count > 0, canAdd { height += rowSpacing }
    if canAdd { height += addRowHeight }
    return height
  }

  override func layout() {
    super.layout()
    let width = bounds.width
    var y = topInset
    for index in rowLabels.indices {
      if index > 0 { y += rowSpacing }
      rowIcons[index].frame = CGRect(x: 0, y: y + 5, width: 12, height: 12)
      let labelWidth = max(20, width - 18 - 26)
      rowLabels[index].frame = CGRect(x: 18, y: y + 2, width: labelWidth, height: 18)
      rowRemoves[index].frame = CGRect(x: width - 22, y: y + 1, width: 20, height: 20)
      y += rowHeight
    }
    if canAdd {
      if !rowLabels.isEmpty { y += rowSpacing }
      plusIcon.frame = CGRect(x: 0, y: y + 6, width: 12, height: 12)
      addField.frame = CGRect(x: 18, y: y + 1, width: max(20, width - 18), height: 22)
    }
  }
}

// MARK: - Validation / Revalidation Notices

@MainActor final class ComposerNoticeView: NSView {
  private let icon = NSImageView()
  private let label = NSTextField(wrappingLabelWithString: "")
  private var dismissButton: ComposerSmallButton?
  private var text: String = ""
  private var isError = false
  private var onDismiss: (() -> Void)?

  init() {
    super.init(frame: .zero)
    icon.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 11.5, weight: .regular))
    addSubview(icon)
    label.font = .systemFont(ofSize: 12)
    label.maximumNumberOfLines = 0
    label.setAccessibilityRole(.staticText)
    addSubview(label)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isFlipped: Bool { true }

  func configure(text: String, isError: Bool, onDismiss: (() -> Void)? = nil) {
    self.text = text
    self.isError = isError
    self.onDismiss = onDismiss
    label.stringValue = text
    label.setAccessibilityLabel(text)
    icon.image = NSImage(
      systemSymbolName: isError ? "exclamationmark.triangle.fill" : "info.circle",
      accessibilityDescription: nil
    )?.withSymbolConfiguration(.init(pointSize: 11.5, weight: isError ? .medium : .regular))
    let tint = isError ? HaruColors.validationError : HaruColors.textSecondary
    icon.contentTintColor = tint
    label.textColor = tint
    label.maximumNumberOfLines = isError ? 2 : 0
    if let onDismiss {
      if dismissButton == nil {
        let button = ComposerSmallButton(
          symbol: "xmark", label: String(localized: "Dismiss"), tint: HaruColors.textSecondary
        ) { [weak self] in self?.onDismiss?() }
        addSubview(button)
        dismissButton = button
      }
      dismissButton?.isHidden = false
    } else {
      dismissButton?.isHidden = true
    }
    needsLayout = true
  }

  func height(forWidth width: CGFloat) -> CGFloat {
    let font = label.font ?? .systemFont(ofSize: 12)
    let reserved: CGFloat = 18 + (dismissButton?.isHidden == false ? 22 : 0)
    let textWidth = max(20, width - reserved)
    let rect = (text as NSString).boundingRect(
      with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: font])
    let line = ceil(font.ascender - font.descender + font.leading)
    var measured = max(line, ceil(rect.height))
    if isError { measured = min(measured, line * 2 + 2) }
    return max(18, measured)
  }

  override func layout() {
    super.layout()
    let height = bounds.height
    icon.frame = CGRect(x: 0, y: 2, width: 14, height: 14)
    let reserved: CGFloat = (dismissButton?.isHidden == false) ? 22 : 0
    label.frame = CGRect(x: 18, y: 0, width: max(20, bounds.width - 18 - reserved), height: height)
    dismissButton?.frame = CGRect(x: bounds.width - 20, y: 0, width: 20, height: 20)
  }

  override func mouseDown(with event: NSEvent) {
    if let dismissButton, !dismissButton.isHidden, dismissButton.frame.contains(convert(event.locationInWindow, from: nil)) {
      onDismiss?()
      return
    }
    super.mouseDown(with: event)
  }
}

// MARK: - Composer Root View

// MARK: - Validation Inline Notice

/// Hosts the shared `InlineNotice` inside the manual composer layout, keeping
/// validation presentation aligned with the rest of the app.
@MainActor final class ComposerValidationNoticeView: NSView {
  private var notice: InlineNotice?
  private var item: FeedbackItem?

  override var isFlipped: Bool { true }

  func configure(item: FeedbackItem) {
    self.item = item
    if let notice {
      notice.update(item)
    } else {
      let created = InlineNotice(item: item)
      created.translatesAutoresizingMaskIntoConstraints = true
      addSubview(created)
      notice = created
    }
    needsLayout = true
  }

  func height(forWidth width: CGFloat) -> CGFloat {
    guard let item else { return 0 }
    let padH = ToastStyle.noticeHorizontalPadding
    let padV = ToastStyle.noticeVerticalPadding
    // InlineNotice lays out a 16pt icon with 9pt spacing before its text column.
    let textWidth = max(20, width - 2 * padH - 16 - 9)
    func measure(_ text: String, font: NSFont) -> CGFloat {
      let rect = (text as NSString).boundingRect(
        with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: font])
      return max(ceil(font.ascender - font.descender + font.leading), ceil(rect.height))
    }
    var content = measure(item.title, font: .systemFont(ofSize: 13, weight: .medium))
    if let detail = item.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
      content += 3 + measure(detail, font: .systemFont(ofSize: 12))
    }
    return ceil(2 * padV + max(16, content))
  }

  override func layout() {
    super.layout()
    notice?.frame = bounds
  }
}


@MainActor final class ComposerPanelRootView: NSView, NativePresentationSized, NativePresentationHosted {
  var sizing: ((CGFloat, CGFloat) -> CGSize)?
  var onLayout: (() -> Void)?
  var onWindowChanged: ((NSWindow?) -> Void)?
  var onCancel: (() -> Void)?
  var onContinueReturn: (() -> Bool)?
  var isHostedInNativePresentation = false {
    didSet {
      guard oldValue != isHostedInNativePresentation else { return }
      needsDisplay = true
    }
  }

  override var isFlipped: Bool { true }
  override var isOpaque: Bool { !isHostedInNativePresentation }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    guard !isHostedInNativePresentation else { return }
    HaruColors.surfaceBase.setFill()
    bounds.fill()
  }

  override func layout() {
    super.layout()
    onLayout?()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    onWindowChanged?(window)
  }

  override var acceptsFirstResponder: Bool { true }

  override func cancelOperation(_ sender: Any?) {
    onCancel?()
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76 {
      let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
      if mods == [.command, .shift],
        let textView = window?.firstResponder as? NSTextView,
        !textView.isFieldEditor, !textView.hasMarkedText(),
        onContinueReturn?() == true
      {
        return true
      }
    }
    return super.performKeyEquivalent(with: event)
  }

  func presentationSize(forWidth width: CGFloat, maxHeight: CGFloat) -> CGSize {
    sizing?(width, maxHeight) ?? CGSize(width: width, height: 120)
  }
}

// MARK: - Title Completion Forwarder

@MainActor final class ComposerTitleCompletionAdapter: TaskTitleCompletionDelegate {
  let completion: TaskCompletionController
  weak var coordinator: TaskComposerCoordinator?

  init(completion: TaskCompletionController, coordinator: TaskComposerCoordinator) {
    self.completion = completion
    self.coordinator = coordinator
  }

  func titleFieldDidChange(
    text: String,
    selection: NSRange,
    isComposing: Bool,
    anchorRect: CGRect,
    in hostView: TitleCompletionHostView,
    editor: TaskTitleEditorAdapter
  ) {
    coordinator?.isComposingIME = isComposing
    coordinator?.caretOffset = selection.location
    guard coordinator?.draft.habitGoal == nil else { return }
    completion.titleFieldDidChange(
      text: text, selection: selection, isComposing: isComposing, anchorRect: anchorRect,
      in: hostView, editor: editor)
  }

  func titleFieldSelectionDidChange(text: String, selection: NSRange, isComposing: Bool) {
    coordinator?.isComposingIME = isComposing
    coordinator?.caretOffset = selection.location
    guard coordinator?.draft.habitGoal == nil else { return }
    completion.titleFieldSelectionDidChange(text: text, selection: selection, isComposing: isComposing)
  }

  func titleFieldViewportDidChange(anchorRect: CGRect, in hostView: TitleCompletionHostView) {
    guard coordinator?.draft.habitGoal == nil else { return }
    completion.titleFieldViewportDidChange(anchorRect: anchorRect, in: hostView)
  }

  func titleFieldHandleKey(_ key: TitleCompletionKey) -> Bool {
    guard coordinator?.draft.habitGoal == nil else { return false }
    if key == .enter {
      let flags =
        NSApp.currentEvent?.modifierFlags.intersection([.command, .shift, .option, .control]) ?? []
      if flags.contains(.command) { return false }
    }
    return completion.titleFieldHandleKey(key)
  }

  func titleFieldDidEndEditing() {
    coordinator?.isComposingIME = false
    completion.titleFieldDidEndEditing()
  }
}

// MARK: - Discard Confirmation (Compact Presentation State)

@MainActor final class TaskDraftConfirmationView: NSView, NativePresentationSized {
  private let w: TaskList
  private let coordinator: TaskComposerCoordinator
  private let titleLabel = NSTextField(wrappingLabelWithString: "")
  private let messageLabel = NSTextField(wrappingLabelWithString: "")
  private let discardButton: HaruButton
  private let cancelButton: HaruButton
  private let primaryButton: HaruButton?

  var initialFocusView: NSView? { cancelButton }

  init(prompt: TaskComposerDiscardPrompt, w: TaskList, coordinator: TaskComposerCoordinator) {
    self.w = w
    self.coordinator = coordinator
    switch prompt {
    case .dismissWithChanges:
      discardButton = HaruButton(
        String(localized: "Discard"), variant: .destructive, scale: .compact
      ) { coordinator.confirmDiscardDraft() }
      cancelButton = HaruButton(
        String(localized: "Keep Editing"), variant: .secondary, scale: .compact
      ) { coordinator.cancelDiscardPrompt() }
      primaryButton = HaruButton(
        String(localized: "Save Draft"), variant: .primary, scale: .compact
      ) { coordinator.confirmSaveDraftAndDismiss() }
    case .explicitDiscard:
      discardButton = HaruButton(
        String(localized: "Discard"), variant: .destructive, scale: .compact
      ) { coordinator.confirmDiscardDraft() }
      cancelButton = HaruButton(
        String(localized: "Keep Editing"), variant: .secondary, scale: .compact
      ) { coordinator.cancelDiscardPrompt() }
      primaryButton = nil
    case .replaceRetainedDraft(let context, _):
      discardButton = HaruButton(
        String(localized: "Discard & Start New"), variant: .destructive, scale: .compact
      ) { coordinator.confirmReplaceRetainedDraft(with: context, in: w) }
      cancelButton = HaruButton(
        String(localized: "Cancel"), variant: .secondary, scale: .compact
      ) { coordinator.cancelDiscardPrompt() }
      primaryButton = HaruButton(
        String(localized: "Resume Draft"), variant: .primary, scale: .compact
      ) { coordinator.resumeRetainedDraft(in: w) }
    }
    super.init(frame: .zero)
    titleLabel.stringValue = prompt.title
    titleLabel.font = HaruTypography.inlineTitle
    titleLabel.textColor = HaruColors.textPrimary
    titleLabel.maximumNumberOfLines = 0
    titleLabel.setAccessibilityRole(.staticText)
    addSubview(titleLabel)
    messageLabel.stringValue = prompt.message
    messageLabel.font = HaruTypography.body
    messageLabel.textColor = HaruColors.textSecondary
    messageLabel.maximumNumberOfLines = 0
    messageLabel.setAccessibilityRole(.staticText)
    addSubview(messageLabel)
    for button in [discardButton, cancelButton] + (primaryButton.map { [$0] } ?? []) {
      button.translatesAutoresizingMaskIntoConstraints = true
      addSubview(button)
    }
    cancelButton.keyEquivalent = "\u{1b}"
    cancelButton.keyEquivalentModifierMask = []
    setAccessibilityRole(.group)
    setAccessibilityLabel(prompt.title)
    setAccessibilityModal(true)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isFlipped: Bool { true }

  override func cancelOperation(_ sender: Any?) {
    coordinator.cancelDiscardPrompt()
  }

  func presentationSize(forWidth width: CGFloat, maxHeight: CGFloat) -> CGSize {
    CGSize(width: width, height: min(maxHeight, measure(width: width).height))
  }

  override func layout() {
    super.layout()
    apply(width: bounds.width)
  }

  private struct Metrics {
    let titleHeight: CGFloat
    let messageHeight: CGFloat
    let horizontal: Bool
    let buttonHeight: CGFloat
    let height: CGFloat
  }

  private func measure(width: CGFloat) -> Metrics {
    let pad: CGFloat = 20
    let contentWidth = max(1, width - 2 * pad)
    let titleHeight = ceil(textHeight(titleLabel.stringValue, font: HaruTypography.inlineTitle, width: contentWidth))
    let messageHeight = ceil(textHeight(messageLabel.stringValue, font: HaruTypography.body, width: contentWidth))
    var buttons: [NSButton] = [discardButton, cancelButton]
    if let primaryButton { buttons.append(primaryButton) }
    let gap: CGFloat = 8
    let needed = buttons.reduce(0) { $0 + $1.intrinsicContentSize.width }
      + CGFloat(max(0, buttons.count - 1)) * gap
    let horizontal = needed <= contentWidth
    let rowHeight: CGFloat
    if horizontal {
      rowHeight = buttons.map { $0.intrinsicContentSize.height }.max() ?? 0
    } else {
      let heights = buttons.map { $0.intrinsicContentSize.height }
      rowHeight = heights.reduce(0, +) + CGFloat(max(0, heights.count - 1)) * gap
    }
    let height = pad + titleHeight + 8 + messageHeight + 20 + rowHeight + pad
    return Metrics(
      titleHeight: titleHeight, messageHeight: messageHeight, horizontal: horizontal,
      buttonHeight: rowHeight, height: height)
  }

  private func apply(width: CGFloat) {
    guard width > 0 else { return }
    let metrics = measure(width: width)
    let pad: CGFloat = 20
    let contentWidth = max(1, width - 2 * pad)
    let gap: CGFloat = 8
    var y = pad
    titleLabel.frame = CGRect(x: pad, y: y, width: contentWidth, height: metrics.titleHeight)
    y += metrics.titleHeight + 8
    messageLabel.frame = CGRect(x: pad, y: y, width: contentWidth, height: metrics.messageHeight)
    y += metrics.messageHeight + 20
    if metrics.horizontal {
      let buttonY = y
      discardButton.frame = CGRect(
        x: pad, y: buttonY, width: discardButton.intrinsicContentSize.width,
        height: discardButton.intrinsicContentSize.height)
      var trailingX = width - pad
      if let primaryButton {
        let size = primaryButton.intrinsicContentSize
        trailingX -= size.width
        primaryButton.frame = CGRect(x: trailingX, y: buttonY, width: size.width, height: size.height)
        trailingX -= gap
      }
      let cancelSize = cancelButton.intrinsicContentSize
      trailingX -= cancelSize.width
      cancelButton.frame = CGRect(x: trailingX, y: buttonY, width: cancelSize.width, height: cancelSize.height)
    } else {
      var rowY = y
      var buttons: [NSButton] = []
      if let primaryButton { buttons.append(primaryButton) }
      buttons.append(cancelButton)
      buttons.append(discardButton)
      for button in buttons {
        let height = button.intrinsicContentSize.height
        button.frame = CGRect(x: pad, y: rowY, width: contentWidth, height: height)
        rowY += height + gap
      }
    }
  }

  private func textHeight(_ value: String, font: NSFont, width: CGFloat) -> CGFloat {
    let rect = (value as NSString).boundingRect(
      with: CGSize(width: width, height: .greatestFiniteMagnitude),
      options: [.usesLineFragmentOrigin, .usesFontLeading],
      attributes: [.font: font])
    let line = ceil(font.ascender - font.descender + font.leading)
    return max(line, ceil(rect.height))
  }
}

// MARK: - Task Composer View (macOS)

@MainActor final class TaskComposerView: NSViewController, NSPopoverDelegate {
  private let w: TaskList
  private let coordinator: TaskComposerCoordinator
  let maxHeight: CGFloat
  let inline: Bool

  private var rootView: ComposerPanelRootView?
  private var titleField: TaskTitleField?
  private var titleCompletion: TaskCompletionController!
  private var titleAdapter: ComposerTitleCompletionAdapter!
  private var editor = DraftEditor()
  private var writingView: DraftWritingView?
  private let bodyScroll = NSScrollView()
  private let bodyDocument = ComposerFlippedView()
  private var subtasksView: ComposerSubtasksView!
  private var flowView: ComposerFlowView!
  private var submitButton: DesktopButton!
  private var cancelButton: HaruButton?
  private let advisoryButton = HaruTooltipNSButton(frame: .zero)
  private var revalidationNoticeView: ComposerNoticeView?
  private var validationNoticeView: ComposerValidationNoticeView?
  private var chipViews: [String: ComposerChipButton] = [:]
  private var attachmentsControl: DraftPaperclip?
  private var habitGoalControl: HabitGoalControl?
  private var habitListControl: HabitListControl?
  private var habitReminderControl: HabitTimeControlView?

  private let promptHost = NativeModalHost()
  private var promptView: TaskDraftConfirmationView?
  private weak var promptWindow: NSWindow?
  private var mountedPrompt: TaskComposerDiscardPrompt?
  private weak var promptRestoreView: NSView?
  private var promptRestoreSelection: NSRange?
  private var promptRestoreWasFieldEditor = false

  private var activePanel: BoardPanel?
  private var activePopover: NSPopover?
  private let popoverHandle = WindowPopoverHandle(peerID: "taskComposer")

  private var subscriptions = Set<AnyCancellable>()
  private var presentationScheduled = false
  private var layoutScheduled = false
  private var refreshScheduled = false
  private var composerVisible = true
  private var needsComposerReset = false
  private var builtHabitMode = false
  private var showSubtasks = false
  private var subtasksVisible = false
  private var didInitialFocus = false
  private var isClosing = false
  private var isSheetPresentation = false
  private var currentMaxHeight: CGFloat
  private var lastSignature: DraftSignature?
  private var advisoryVisible = false

  private struct DraftSignature: Equatable {
    let habit: Bool
    let habitGoal: HabitGoal?
    let habitReminder: Int?
    let projectID: DraftProperty<String>
    let statusID: DraftProperty<String>
    let taskDate: DraftProperty<TaskDate>
    let priority: DraftProperty<Int>
    let tagIDs: DraftProperty<[String]>
    let recurrence: DraftProperty<RepeatRule>
    let estimate: DraftProperty<Int>
    let reminder: DraftProperty<Date>
    let parentID: DraftProperty<String>
    let subtasks: [String]
    let validationError: String?
    let revalidationNotice: String?
    let hasTitle: Bool
    let duplicateCount: Int
  }

  init(w: TaskList, coordinator: TaskComposerCoordinator, maxHeight: CGFloat = 520, inline: Bool = false) {
    self.w = w
    self.coordinator = coordinator
    self.maxHeight = maxHeight
    self.inline = inline
    self.currentMaxHeight = maxHeight
    if coordinator.draft.habitGoal != nil { builtHabitMode = true }
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  // MARK: Setup

  override func loadView() {
    let root = ComposerPanelRootView()
    root.sizing = { [weak self] width, maxHeight in
      self?.desiredSize(width: width, maxHeight: maxHeight)
        ?? CGSize(width: width, height: 120)
    }
    root.onLayout = { [weak self] in self?.layoutContent() }
    root.onWindowChanged = { [weak self] window in self?.windowChanged(window) }
    root.onCancel = { [weak self] in self?.handleEscape() }
    root.onContinueReturn = { [weak self] in
      guard let self else { return false }
      self.save(true)
      return true
    }
    rootView = root
    view = root

    setupViews()
    setupSubscriptions()

    composerVisible = coordinator.isPresented
    needsComposerReset = !coordinator.isPresented && coordinator.pendingDiscardPrompt != nil
    builtHabitMode = coordinator.draft.habitGoal != nil
    refreshFromCoordinator(force: true)
    applyPresentationNow()
    updatePreferredSize()
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    guard let window = view.window else { return }
    let sheet = window.sheetParent != nil
    if isSheetPresentation != sheet {
      isSheetPresentation = sheet
      updateSubtreeVisibility()
    }
    applyPresentationNow()
    updatePreferredSize()
    resizeWindowIfNeeded(to: preferredContentSize)
    if coordinator.isPresented, coordinator.pendingDiscardPrompt == nil {
      focusTitleField()
    }
  }

  private func setupViews() {
    let layoutHeight = maxHeight
    currentMaxHeight = layoutHeight

    titleCompletion = TaskCompletionController()
    configureTitleCompletion()
    titleAdapter = ComposerTitleCompletionAdapter(completion: titleCompletion, coordinator: coordinator)

    let field = makeTitleField()
    titleField = field
    rootView?.addSubview(field)

    bodyScroll.drawsBackground = false
    bodyScroll.hasVerticalScroller = false
    bodyScroll.scrollerStyle = .overlay
    bodyScroll.autohidesScrollers = true
    bodyScroll.borderType = .noBorder
    bodyScroll.contentView.drawsBackground = false
    bodyScroll.documentView = bodyDocument
    rootView?.addSubview(bodyScroll)

    subtasksView = ComposerSubtasksView(w: w, coordinator: coordinator)
    bodyDocument.addSubview(subtasksView)
    buildWritingView()

    let revalidation = ComposerNoticeView()
    revalidation.isHidden = true
    rootView?.addSubview(revalidation)
    revalidationNoticeView = revalidation
    let validation = ComposerValidationNoticeView()
    validation.isHidden = true
    rootView?.addSubview(validation)
    validationNoticeView = validation

    flowView = ComposerFlowView(spacing: 6, lineSpacing: 6)
    rootView?.addSubview(flowView)

    let cancel = HaruButton(String(localized: "Cancel"), variant: .ghost, scale: .compact) { [weak self] in
      self?.cancelDraft()
    }
    cancel.translatesAutoresizingMaskIntoConstraints = true
    cancel.isHidden = true
    cancelButton = cancel
    rootView?.addSubview(cancel)

    let submit = DesktopButton(
      "arrow.up.circle.fill", label: String(localized: "Create task"), tint: Kind.tasks.tint
    ) { [weak self] in
      guard let self else { return }
      let more = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
      self.save(more)
    }
    submit.translatesAutoresizingMaskIntoConstraints = true
    submitButton = submit
    rootView?.addSubview(submit)

    advisoryButton.isBordered = false
    advisoryButton.font = .systemFont(ofSize: 11.5)
    advisoryButton.contentTintColor = HaruColors.textSecondary
    advisoryButton.target = self
    advisoryButton.action = #selector(advisoryPressed)
    advisoryButton.isHidden = true
    rootView?.addSubview(advisoryButton)
  }

  private func configureTitleCompletion() {
    let habit = coordinator.draft.habitGoal != nil
    titleCompletion.configure(
      library: w,
      excludingTaskID: nil,
      enableDuplicates: !habit
    ) { [weak self] action in
      guard let self else { return nil }
      return self.coordinator.prepareCompletionAction(action, in: self.w)
    }
  }

  private func makeTitleField() -> TaskTitleField {
    let habit = coordinator.draft.habitGoal != nil
    let placeholder =
      habit
      ? String(localized: "Habit name")
      : (inline ? String(localized: "Subtask title") : String(localized: "What needs to be done?"))
    let label =
      habit
      ? String(localized: "Habit name")
      : (inline ? String(localized: "Subtask title") : String(localized: "Task title"))
    let field = TaskTitleField(
      value: coordinator.draft.title,
      placeholder: placeholder,
      size: 18,
      multiline: false,
      label: label
    ) { [weak self] value in
      guard let self else { return }
      if self.coordinator.draft.title != value { self.coordinator.draft.title = value }
      if self.coordinator.validationError != nil { self.coordinator.validationError = nil }
    }
    field.translatesAutoresizingMaskIntoConstraints = true
    field.field.usesSingleLineMode = true
    field.field.maximumNumberOfLines = 1
    field.field.lineBreakMode = .byTruncatingTail
    field.field.cell?.isScrollable = true
    field.field.cell?.wraps = false
    field.submit = { [weak self] in self?.titleSubmitted() }
    field.completion = titleAdapter
    return field
  }

  private func buildWritingView() {
    writingView?.removeFromSuperview()
    let writing = DraftWritingView(
      w: w,
      editor: editor,
      text: coordinator.draft.description,
      media: coordinator.draft.media,
      files: coordinator.draft.files,
      placeholder: String(localized: "Description…")
    ) { [weak self] text, media, files in
      guard let self else { return }
      if self.coordinator.draft.description != text { self.coordinator.draft.description = text }
      if self.coordinator.draft.media != media { self.coordinator.draft.media = media }
      if self.coordinator.draft.files != files { self.coordinator.draft.files = files }
    }
    writing.translatesAutoresizingMaskIntoConstraints = true
    writingView = writing
    bodyDocument.addSubview(writing)
    editor.owner.view.unifiedGutterEnabled = false
    editor.owner.view.textContainerInset = NSSize(width: 0, height: 2)
    editor.owner.view.submitDraft = { [weak self] in self?.save(false) }
  }

  private func resetComposerContent() {
    builtHabitMode = coordinator.draft.habitGoal != nil
    configureTitleCompletion()
    titleField?.removeFromSuperview()
    let field = makeTitleField()
    titleField = field
    rootView?.addSubview(field)
    editor = DraftEditor()
    buildWritingView()
    subtasksView.reload()
    subtasksView.syncPendingText()
    lastSignature = nil
    refreshFromCoordinator(force: true)
    scheduleLayout()
  }

  private func setupSubscriptions() {
    let c = coordinator
    c.$draft.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
    c.$validationError.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
    c.$revalidationNotice.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
    titleCompletion.$duplicateMatches.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
    c.$focusTitleNonce.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self else { return }
      guard self.coordinator.isPresented, self.coordinator.pendingDiscardPrompt == nil else { return }
      self.focusTitleField(caretAtEnd: true)
    }.store(in: &subscriptions)
    c.$focusDescriptionNonce.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self else { return }
      guard self.coordinator.isPresented, self.coordinator.pendingDiscardPrompt == nil else { return }
      self.focusDescription()
    }.store(in: &subscriptions)
    Publishers.CombineLatest(c.$isPresented, c.$pendingDiscardPrompt)
      .sink { [weak self] _ in self?.schedulePresentationUpdate() }
      .store(in: &subscriptions)
  }

  // MARK: Scheduling

  private func scheduleRefresh() {
    guard !refreshScheduled else { return }
    refreshScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.refreshScheduled = false
      self.refreshFromCoordinator(force: false)
    }
  }

  private func schedulePresentationUpdate() {
    guard !presentationScheduled else { return }
    presentationScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.presentationScheduled = false
      self.applyPresentationNow()
    }
  }

  private func scheduleLayout() {
    guard !layoutScheduled else { return }
    layoutScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.layoutScheduled = false
      self.updatePreferredSize()
      self.rootView?.needsLayout = true
      self.rootView?.layoutSubtreeIfNeeded()
    }
  }

  // MARK: Presentation / Window Lifecycle

  private func windowChanged(_ window: NSWindow?) {
    guard let root = rootView else { return }
    if window == nil {
      dismissActivePicker()
      titleCompletion.dismiss()
      coordinator.resolveValidationFeedback(in: w)
      promptHost.dismiss()
      mountedPrompt = nil
      promptView = nil
      promptWindow = nil
      return
    }
    let sheet = window?.sheetParent != nil
    if isSheetPresentation != sheet {
      isSheetPresentation = sheet
      scheduleLayout()
    }
    applyPresentationNow()
    updatePreferredSize()
    resizeWindowIfNeeded(to: preferredContentSize)
    root.needsLayout = true
    root.layoutSubtreeIfNeeded()
    if !didInitialFocus {
      didInitialFocus = true
      DispatchQueue.main.async { [weak self] in
        guard let self, self.coordinator.isPresented, self.view.window != nil else { return }
        self.focusTitleField()
      }
    }
  }

  private func applyPresentationNow() {
    let presented = coordinator.isPresented
    let prompt = coordinator.pendingDiscardPrompt
    if presented && needsComposerReset {
      needsComposerReset = false
      resetComposerContent()
    }
    if (coordinator.draft.habitGoal != nil) != builtHabitMode {
      needsComposerReset = true
      if presented {
        needsComposerReset = false
        resetComposerContent()
      }
    }
    let becameVisible = presented && !composerVisible
    composerVisible = presented
    if !presented {
      dismissActivePicker()
      titleCompletion.dismiss()
      coordinator.resolveValidationFeedback(in: w)
    }
    updatePrompt(prompt)
    if !presented, prompt == nil, view.window != nil {
      closeIfNeeded()
    }
    updateSubtreeVisibility()
    if presented && becameVisible && didInitialFocus {
      focusTitleField()
    }
    scheduleLayout()
  }

  private var showsCancelButton: Bool {
    inline || isSheetPresentation
  }

  private var advisoryButtonVisible: Bool {
    composerVisible && advisoryVisible
  }

  private func updateSubtreeVisibility() {
    let visible = composerVisible
    titleField?.isHidden = !visible
    bodyScroll.isHidden = !visible
    flowView?.isHidden = !visible
    submitButton?.isHidden = !visible
    cancelButton?.isHidden = !(visible && showsCancelButton)
    let hasRevalidation = !(coordinator.revalidationNotice ?? "").isEmpty
    let hasValidation = !(coordinator.validationError ?? "").isEmpty
    revalidationNoticeView?.isHidden = !(visible && hasRevalidation)
    validationNoticeView?.isHidden = !(visible && hasValidation)
    advisoryButton.isHidden = !advisoryButtonVisible
  }

  private func updatePrompt(_ prompt: TaskComposerDiscardPrompt?) {
    guard let window = view.window else {
      if prompt == nil {
        promptHost.dismissOverlay()
        promptView = nil
        promptWindow = nil
        mountedPrompt = nil
      }
      return
    }
    if let promptWindow, promptWindow !== window {
      promptHost.dismissOverlay()
      promptView = nil
      mountedPrompt = nil
    }
    guard let prompt else {
      if mountedPrompt != nil || promptView != nil || promptHost.isPresented {
        promptHost.dismissOverlay()
      }
      mountedPrompt = nil
      promptView = nil
      promptWindow = nil
      return
    }
    if mountedPrompt == prompt, promptWindow === window, promptView != nil { return }
    if promptView == nil && mountedPrompt == nil { capturePromptFocus(in: window) }
    let confirmation = TaskDraftConfirmationView(prompt: prompt, w: w, coordinator: coordinator)
    mountedPrompt = prompt
    promptView = confirmation
    promptWindow = window
    promptHost.presentOverlay(
      confirmation,
      in: window,
      configuration: .confirmation,
      onDismiss: { [weak self] in
        guard let self else { return }
        self.promptView = nil
        self.promptWindow = nil
        self.mountedPrompt = nil
        DispatchQueue.main.async { [weak self] in self?.restorePromptFocus() }
      },
      onEscape: { [weak self] in self?.coordinator.cancelDiscardPrompt() },
      onOutsideClick: { [weak self] in self?.coordinator.cancelDiscardPrompt() }
    )
    DispatchQueue.main.async { [weak self, weak confirmation] in
      guard let self, let confirmation, self.coordinator.pendingDiscardPrompt != nil else { return }
      window.makeFirstResponder(confirmation.initialFocusView)
    }
  }

  private func capturePromptFocus(in window: NSWindow) {
    promptRestoreView = nil
    promptRestoreSelection = nil
    promptRestoreWasFieldEditor = false
    guard let responder = window.firstResponder else { return }
    if let editor = responder as? NSTextView {
      promptRestoreSelection = editor.selectedRange()
      if editor.isFieldEditor, let field = editor.delegate as? NSView {
        promptRestoreView = field
        promptRestoreWasFieldEditor = true
      } else if let view = responder as? NSView {
        promptRestoreView = view
      }
    } else if let view = responder as? NSView {
      promptRestoreView = view
    }
  }

  private func restorePromptFocus() {
    guard coordinator.isPresented, composerVisible, coordinator.pendingDiscardPrompt == nil,
      let view = promptRestoreView, let window = view.window
    else {
      promptRestoreView = nil
      promptRestoreSelection = nil
      promptRestoreWasFieldEditor = false
      return
    }
    window.makeFirstResponder(view)
    if let selection = promptRestoreSelection {
      if promptRestoreWasFieldEditor, let field = view as? NSTextField,
        let editor = field.currentEditor() as? NSTextView
      {
        let length = (editor.string as NSString).length
        let location = min(selection.location, length)
        let safeLength = min(selection.length, max(0, length - location))
        editor.setSelectedRange(NSRange(location: location, length: safeLength))
      } else if let editor = view as? NSTextView {
        let length = (editor.string as NSString).length
        let location = min(selection.location, length)
        let safeLength = min(selection.length, max(0, length - location))
        editor.setSelectedRange(NSRange(location: location, length: safeLength))
      }
    }
    promptRestoreView = nil
    promptRestoreSelection = nil
    promptRestoreWasFieldEditor = false
  }

  private func closeIfNeeded() {
    guard !isClosing, !coordinator.isPresented, coordinator.pendingDiscardPrompt == nil else { return }
    guard let window = view.window else { return }
    if let parent = window.sheetParent {
      isClosing = true
      promptHost.dismiss()
      parent.endSheet(window)
    } else if presentingViewController != nil {
      isClosing = true
      promptHost.dismiss()
      dismiss(nil)
    }
  }

  private func focusTitleField(caretAtEnd: Bool = false) {
    guard composerVisible, coordinator.pendingDiscardPrompt == nil,
      let window = view.window, let field = titleField, !field.isHiddenOrHasHiddenAncestor
    else { return }
    window.makeFirstResponder(field.field)
    if caretAtEnd, let editor = field.field.currentEditor() as? NSTextView {
      let length = (editor.string as NSString).length
      editor.setSelectedRange(NSRange(location: length, length: 0))
    }
  }

  private func focusDescription() {
    guard composerVisible, coordinator.pendingDiscardPrompt == nil, let window = view.window else { return }
    let textView = editor.owner.view
    window.makeFirstResponder(textView)
    let length = (textView.string as NSString).length
    textView.setSelectedRange(NSRange(location: length, length: 0))
  }

  // MARK: Refresh

  private func currentSignature() -> DraftSignature {
    let draft = coordinator.draft
    return DraftSignature(
      habit: draft.habitGoal != nil,
      habitGoal: draft.habitGoal,
      habitReminder: draft.habitReminder,
      projectID: draft.projectID,
      statusID: draft.statusID,
      taskDate: draft.taskDate,
      priority: draft.priority,
      tagIDs: draft.tagIDs,
      recurrence: draft.recurrence,
      estimate: draft.estimate,
      reminder: draft.reminder,
      parentID: draft.parentID,
      subtasks: draft.subtasks,
      validationError: coordinator.validationError,
      revalidationNotice: coordinator.revalidationNotice,
      hasTitle: !coordinator.normalizedTitle.isEmpty,
      duplicateCount: titleCompletion?.duplicateMatches.count ?? 0
    )
  }

  private func refreshFromCoordinator(force: Bool) {
    let signature = currentSignature()
    if !force, signature == lastSignature {
      return
    }
    let previousHabit = lastSignature?.habit
    lastSignature = signature
    let habit = signature.habit
    if previousHabit != nil, previousHabit != habit, composerVisible {
      resetComposerContent()
      return
    }
    refreshAdvisory()
    refreshSubmitButton()
    refreshSubtasks(force: force)
    refreshProperties()
    refreshNotices()
    updateSubtreeVisibility()
    scheduleLayout()
  }

  private var advisoryText: String {
    let count = titleCompletion?.duplicateMatches.count ?? 0
    if count == 1 { return String(localized: "1 similar task") }
    return String(localized: "\(count) similar tasks")
  }

  private func refreshAdvisory() {
    let count = titleCompletion?.duplicateMatches.count ?? 0
    advisoryVisible = count > 0
    advisoryButton.title = advisoryText
    advisoryButton.setAccessibilityLabel(advisoryText)
    advisoryButton.isHidden = !advisoryButtonVisible
  }

  private func refreshSubmitButton() {
    let habit = coordinator.draft.habitGoal != nil
    let label = habit ? String(localized: "Create habit") : String(localized: "Create task")
    let canSubmit = coordinator.canSubmit
    let tint = canSubmit ? Kind.tasks.tint : HaruColors.secondaryTone(opacity: 0.35)
    submitButton?.configure("arrow.up.circle.fill", label: label, tint: tint)
    submitButton?.image = submitButton?.image?.withSymbolConfiguration(
      .init(pointSize: 22, weight: .regular))
    submitButton?.isEnabled = canSubmit
    submitButton?.haruTip = HaruTooltipContent(
      title: label,
      description: String(localized: "Press ⇧⌘Return to add another."))
  }

  private func refreshSubtasks(force: Bool) {
    subtasksView.reload()
    let visible = showSubtasks || !coordinator.draft.subtasks.isEmpty
    if subtasksVisible != visible || force {
      subtasksVisible = visible
    }
    subtasksView.isHidden = !visible
  }

  private func refreshNotices() {
    if let notice = coordinator.revalidationNotice, !notice.isEmpty {
      revalidationNoticeView?.configure(text: notice, isError: false) { [weak self] in
        self?.coordinator.revalidationNotice = nil
      }
      revalidationNoticeView?.isHidden = !composerVisible
    } else {
      revalidationNoticeView?.isHidden = true
    }
    if let error = coordinator.validationError, !error.isEmpty {
      let documentID = coordinator.draft.operationID
      let item =
        w.feedback.inlineNotice(for: .document(documentID))
        ?? FeedbackPolicy.resolve(
          .invalidPropertyInput(documentID: documentID, field: nil, message: error))
        ?? FeedbackItem(
          dedupeKey: FeedbackPolicy.inlinePropertyKey(documentID: documentID, field: nil),
          presentation: .inline,
          severity: .error,
          scope: .document(documentID),
          lifetime: .persistent,
          symbol: "exclamationmark.circle",
          title: String(localized: "Check this value"),
          detail: error,
          dismissible: false)
      validationNoticeView?.configure(item: item)
      validationNoticeView?.isHidden = !composerVisible
    } else {
      validationNoticeView?.isHidden = true
      coordinator.resolveValidationFeedback(in: w)
    }
  }

  // MARK: Property Flow

  private func chip(_ key: String) -> ComposerChipButton {
    if let existing = chipViews[key] { return existing }
    let button = ComposerChipButton()
    button.translatesAutoresizingMaskIntoConstraints = true
    chipViews[key] = button
    return button
  }

  private func refreshProperties() {
    var items: [(String, NSView)] = []
    if coordinator.draft.habitGoal != nil {
      items = habitFlowItems()
    } else {
      items = taskFlowItems()
    }
    flowView.setItems(items)
    flowView.invalidateSizes()
  }

  private func taskFlowItems() -> [(String, NSView)] {
    let c = coordinator
    var items: [(String, NSView)] = []

    let destination = chip("destination")
    let project = c.effectiveProjectID.flatMap(w.catalog.activeGroup)
    let destinationLabel = project?.name ?? String(localized: "Inbox")
    destination.configure(
      title: destinationLabel,
      symbol: project?.listIconName ?? "tray",
      symbolTint: project?.listTintColor ?? HaruColors.textSecondary,
      titleColor: project != nil ? HaruColors.textPrimary : HaruColors.textSecondary,
      background: project != nil ? Kind.tasks.tint.withAlphaComponent(0.10) : HaruColors.primaryTone(opacity: 0.045),
      accessibility: String(localized: "Destination: \(destinationLabel)"),
      tooltip: HaruTooltipContent(
        title: String(localized: "Move to project or Inbox"), description: destinationLabel)
    )
    destination.onClick = { [weak self, weak destination] in
      guard let self, let destination else { return }
      self.showDestinationPicker(from: destination)
    }
    items.append(("destination", destination))

    if attachmentsControl == nil {
      let control = DraftPaperclip(w: w, editor: editor)
      control.translatesAutoresizingMaskIntoConstraints = true
      attachmentsControl = control
    }
    if let attachmentsControl {
      items.append(("attachments", attachmentsControl))
    }

    let schedule = chip("schedule")
    let planned = c.effectiveTaskDate
    let plannedLabel = planned?.label
    schedule.configure(
      title: plannedLabel ?? "",
      symbol: "calendar",
      symbolTint: planned != nil ? Kind.tasks.tint : HaruColors.textSecondary,
      titleColor: Kind.tasks.tint,
      background: planned != nil ? Kind.tasks.tint.withAlphaComponent(0.10) : nil,
      accessibility: plannedLabel.map { String(localized: "Scheduled \($0)") } ?? String(localized: "Schedule"),
      tooltip: HaruTooltipContent(title: String(localized: "Due date"), description: plannedLabel),
      horizontalPadding: plannedLabel == nil ? 6.5 : 8
    )
    schedule.onClick = { [weak self, weak schedule] in
      guard let self, let schedule else { return }
      self.showSchedulePicker(from: schedule)
    }
    items.append(("schedule", schedule))

    let stages = availableStages()
    let defaultStageID = defaultStatusID(stages)
    if let stageID = c.effectiveStatusID, let stage = stages.first(where: { $0.id == stageID }) {
      let status = chip("status")
      status.configure(
        title: stage.name,
        symbol: stage.symbol,
        symbolTint: stage.tint,
        titleColor: stage.tint,
        background: stage.tint.withAlphaComponent(0.10),
        accessibility: String(localized: "Status: \(stage.name)"),
        tooltip: HaruTooltipContent(title: String(localized: "Status"), description: stage.name)
      )
      status.onClick = { [weak self, weak status] in
        guard let self, let status else { return }
        self.showStatusPicker(from: status)
      }
      items.append(("status", status))
    }

    if let value = c.effectivePriority {
      let priority = chip("priority")
      let glyph = TaskPriorityGlyph(priority: value)
      let color: NSColor =
        value == 3 ? HaruColors.priorityHigh : value == 2 ? HaruColors.priorityMedium : HaruColors.priorityLow
      priority.configure(
        title: glyph.title,
        titleColor: color,
        background: color.withAlphaComponent(0.10),
        glyph: glyph,
        accessibility: String(localized: "Priority: \(glyph.title)"),
        tooltip: HaruTooltipContent(title: String(localized: "Priority"), description: glyph.title)
      )
      priority.onClick = { [weak self, weak priority] in
        guard let self, let priority else { return }
        self.showPriorityPicker(from: priority)
      }
      items.append(("priority", priority))
    }

    let assignedTags = assignedTags()
    if !assignedTags.isEmpty {
      let tags = chip("tags")
      tags.configure(
        title: "",
        titleColor: HaruColors.textSecondary,
        background: HaruColors.primaryTone(opacity: 0.055),
        capsules: assignedTags.prefix(3).map {
          ComposerChipButton.Capsule(title: $0.name, color: $0.color)
        },
        overflow: max(0, assignedTags.count - 3),
        accessibility: String(localized: "Labels: \(assignedTags.map(\.name).joined(separator: ", "))"),
        tooltip: HaruTooltipContent(title: String(localized: "Edit labels")),
        horizontalPadding: 3,
        verticalPadding: 2
      )
      tags.onClick = { [weak self, weak tags] in
        guard let self, let tags else { return }
        self.showTagPicker(from: tags)
      }
      items.append(("tags", tags))
    }

    if let rule = c.effectiveRecurrence {
      let recurrence = chip("recurrence")
      let summary = formatRecurrence(rule)
      recurrence.configure(
        title: summary,
        symbol: "repeat",
        symbolTint: HaruColors.textSecondary,
        titleColor: HaruColors.textSecondary,
        background: HaruColors.primaryTone(opacity: 0.055),
        accessibility: String(localized: "Recurrence: \(summary)"),
        tooltip: HaruTooltipContent(title: String(localized: "Recurrence"), description: summary)
      )
      recurrence.onClick = { [weak self, weak recurrence] in
        guard let self, let recurrence else { return }
        self.showRecurrencePicker(from: recurrence)
      }
      items.append(("recurrence", recurrence))
    }

    if !inline, let parentID = c.effectiveParentID, let uuid = UUID(uuidString: parentID),
      let parent = w.item(uuid)
    {
      let parentChip = chip("parent")
      parentChip.configure(
        title: parent.name,
        symbol: "arrow.turn.down.right",
        symbolTint: HaruColors.textSecondary,
        titleColor: HaruColors.textSecondary,
        background: HaruColors.primaryTone(opacity: 0.055),
        accessibility: String(localized: "Parent task: \(parent.name)"),
        tooltip: HaruTooltipContent(title: String(localized: "Parent task"), description: parent.name),
        maxTitleWidth: 130
      )
      parentChip.onClick = { [weak self, weak parentChip] in
        guard let self, let parentChip else { return }
        self.showParentPicker(from: parentChip)
      }
      items.append(("parent", parentChip))
    }

    if let minutes = c.effectiveDuration {
      let duration = chip("duration")
      duration.configure(
        title: "\(minutes)m",
        symbol: "clock",
        symbolTint: HaruColors.textSecondary,
        titleColor: HaruColors.textSecondary,
        background: HaruColors.primaryTone(opacity: 0.055),
        accessibility: String(localized: "Estimate: \(minutes) minutes"),
        tooltip: HaruTooltipContent(
          title: String(localized: "Estimate"), description: String(localized: "\(minutes) minutes"))
      )
      duration.onClick = { [weak self, weak duration] in
        guard let self, let duration else { return }
        self.showDurationPicker(from: duration)
      }
      items.append(("duration", duration))
    }

    if let reminder = c.effectiveReminder {
      let reminderChip = chip("reminder")
      let label = formatSchedule(reminder, hasTime: true)
      reminderChip.configure(
        title: label,
        symbol: "bell.fill",
        symbolTint: HaruColors.textSecondary,
        titleColor: HaruColors.textSecondary,
        background: HaruColors.primaryTone(opacity: 0.055),
        accessibility: String(localized: "Reminder: \(label)"),
        tooltip: HaruTooltipContent(title: String(localized: "Reminder"), description: label)
      )
      reminderChip.onClick = { [weak self, weak reminderChip] in
        guard let self, let reminderChip else { return }
        self.showReminderPicker(from: reminderChip)
      }
      items.append(("reminder", reminderChip))
    }

    let add = chip("add")
    add.configure(
      title: "",
      symbol: "plus",
      symbolTint: HaruColors.textSecondary,
      titleColor: HaruColors.textSecondary,
      accessibility: String(localized: "Add property"),
      tooltip: HaruTooltipContent(title: String(localized: "Add property")),
      horizontalPadding: 6.5,
      verticalPadding: 3
    )
    add.onClick = { [weak self, weak add] in
      guard let self, let add else { return }
      self.showAddMenu(from: add)
    }
    items.append(("add", add))
    return items
  }

  private func habitFlowItems() -> [(String, NSView)] {
    let c = coordinator
    var items: [(String, NSView)] = []
    if habitGoalControl == nil {
      let goal = c.draft.habitGoal ?? HabitGoal()
      let control = HabitGoalControl(goal: goal, creating: true, onChange: { [weak self] updated in
        guard let self, self.coordinator.draft.habitGoal != nil else { return }
        self.coordinator.draft.habitGoal = updated
      })
      control.translatesAutoresizingMaskIntoConstraints = true
      habitGoalControl = control
    }
    if let goal = c.draft.habitGoal, let control = habitGoalControl {
      control.update(goal)
      items.append(("habitGoal", control))
    }
    if habitListControl == nil {
      let control = HabitListControl(catalog: w.catalog, selection: c.draft.projectID.value) { [weak self] id in
        guard let self else { return }
        self.coordinator.selectDestination(id, in: self.w)
      }
      control.translatesAutoresizingMaskIntoConstraints = true
      habitListControl = control
    }
    if let control = habitListControl {
      control.update(catalog: w.catalog, selection: c.draft.projectID.value)
      items.append(("habitList", control))
    }
    if habitReminderControl == nil {
      let control = HabitTimeControlView(
        title: String(localized: "Reminder"), minute: c.draft.habitReminder
      ) { [weak self] minute in
        self?.coordinator.draft.habitReminder = minute
      }
      control.translatesAutoresizingMaskIntoConstraints = true
      habitReminderControl = control
    }
    if let control = habitReminderControl {
      control.update(minute: c.draft.habitReminder)
      items.append(("habitReminder", control))
    }
    return items
  }

  private func availableStages() -> [Stage] {
    ((w.catalog.effectiveWorkflowStages(for: coordinator.effectiveProjectID) ?? [])
      .filter { $0.category != "done" && $0.category != "canceled" })
  }

  private func defaultStatusID(_ stages: [Stage]) -> String {
    stages.first(where: { $0.category == "ready" })?.id ?? stages.first?.id ?? "ready"
  }

  private func assignedTags() -> [CollectionRecord] {
    let byID = Dictionary(uniqueKeysWithValues: w.catalog.labels().map { ($0.id, $0) })
    return coordinator.effectiveTagIDs.compactMap { byID[$0] }
  }

  // MARK: Layout



  private struct ComposerMetrics {
    let titleFrame: CGRect
    let advisoryFrame: CGRect?
    let bodyScrollFrame: CGRect
    let naturalBodyHeight: CGFloat
    let descriptionHeight: CGFloat
    let subtasksHeight: CGFloat
    let noticeLayouts: [(view: NSView, height: CGFloat)]
    let flowWidth: CGFloat
    let barHeight: CGFloat
    let flowFrame: CGRect
    let submitFrame: CGRect
    let cancelFrame: CGRect?
    let totalHeight: CGFloat
    let contentWidth: CGFloat
  }

  private func metrics(width: CGFloat, maxHeight: CGFloat) -> ComposerMetrics {
    let padH: CGFloat = 16
    let contentWidth = max(1, width - 2 * padH)
    let top: CGFloat = 16
    let titleHeight: CGFloat = 26
    let advisoryW: CGFloat = 118
    let titleWidth = max(1, contentWidth - (advisoryVisible ? advisoryW : 0))
    let titleFrame = CGRect(x: padH, y: top, width: titleWidth, height: titleHeight)
    var advisoryFrame: CGRect?
    if advisoryVisible {
      let widthFit = ceil((advisoryText as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5)]).width) + 4
      advisoryFrame = CGRect(x: width - padH - widthFit, y: top + 1, width: widthFit, height: 16)
    }
    let bodyTop = top + titleHeight + 10

    let descriptionWidth = contentWidth
    let measured = writingView?.measure(width: descriptionWidth)?.height ?? writingView?.intrinsicContentSize.height ?? 44
    let descriptionHeight = max(44, ceil(measured))
    let subtasksHeight: CGFloat = subtasksVisible ? subtasksView.height(forWidth: contentWidth) : 0
    let naturalBody = descriptionHeight + (subtasksVisible ? 8 + subtasksHeight : 0)

    let barPadH: CGFloat = 14
    let submitSize = submitButton?.intrinsicContentSize ?? CGSize(width: 26, height: 26)
    let cancelSize: CGSize = showsCancelButton ? (cancelButton?.intrinsicContentSize ?? CGSize.zero) : CGSize.zero
    let flowWidth = max(
      1,
      width - 2 * barPadH - submitSize.width - (showsCancelButton ? cancelSize.width + 8 : 0) - 8)
    let flowHeight = flowView.arrange(width: flowWidth).height
    let barHeight = max(flowHeight, submitSize.height, showsCancelButton ? cancelSize.height : 0)
    let bottomPad: CGFloat = 12
    let barGap: CGFloat = 10 + 2

    var noticeLayouts: [(view: NSView, height: CGFloat)] = []
    if composerVisible {
      if let revalidationNoticeView, !revalidationNoticeView.isHidden {
        let height = revalidationNoticeView.height(forWidth: contentWidth)
        noticeLayouts.append((view: revalidationNoticeView, height: height))
      }
      if let validationNoticeView, !validationNoticeView.isHidden {
        let height = validationNoticeView.height(forWidth: contentWidth)
        noticeLayouts.append((view: validationNoticeView, height: height))
      }
    }
    let noticeHeight = noticeLayouts.reduce(0) { $0 + 10 + $1.height }
    let reservedBelowBody = noticeHeight + barGap + barHeight + bottomPad
    let maxBody = max(120, maxHeight - bodyTop - reservedBelowBody)
    let bodyHeight = min(naturalBody, maxBody)
    let bodyScrollFrame = CGRect(x: padH, y: bodyTop, width: contentWidth, height: bodyHeight)

    var y = bodyTop + bodyHeight
    var noticeFrames: [(NSView, CGRect)] = []
    for layout in noticeLayouts {
      y += 10
      noticeFrames.append((layout.view, CGRect(x: padH, y: y, width: contentWidth, height: layout.height)))
      y += layout.height
    }
    let barY = y + barGap
    let totalHeight = barY + barHeight + bottomPad
    let flowFrame = CGRect(x: barPadH, y: barY + barHeight - flowHeight, width: flowWidth, height: flowHeight)
    let submitFrame = CGRect(
      x: width - barPadH - submitSize.width, y: barY + barHeight - submitSize.height,
      width: submitSize.width, height: submitSize.height)
    var cancelFrame: CGRect?
    if showsCancelButton {
      let size = cancelButton?.intrinsicContentSize ?? CGSize(width: 60, height: 28)
      cancelFrame = CGRect(
        x: submitFrame.minX - 8 - size.width, y: barY + barHeight - size.height,
        width: size.width, height: size.height)
    }
    return ComposerMetrics(
      titleFrame: titleFrame,
      advisoryFrame: advisoryFrame,
      bodyScrollFrame: bodyScrollFrame,
      naturalBodyHeight: max(bodyHeight, naturalBody),
      descriptionHeight: descriptionHeight,
      subtasksHeight: subtasksHeight,
      noticeLayouts: noticeLayouts,
      flowWidth: flowWidth,
      barHeight: barHeight,
      flowFrame: flowFrame,
      submitFrame: submitFrame,
      cancelFrame: cancelFrame,
      totalHeight: totalHeight,
      contentWidth: contentWidth)
  }

  private func desiredSize(width: CGFloat, maxHeight: CGFloat) -> CGSize {
    currentMaxHeight = maxHeight
    guard composerVisible else { return CGSize(width: width, height: 120) }
    let m = metrics(width: width, maxHeight: maxHeight)
    return CGSize(width: width, height: m.totalHeight)
  }

  private func layoutContent() {
    guard let root = rootView, composerVisible, root.bounds.width > 0 else { return }
    let m = metrics(width: root.bounds.width, maxHeight: currentMaxHeight)
    titleField?.frame = m.titleFrame
    if let advisoryFrame = m.advisoryFrame, !advisoryButton.isHidden {
      advisoryButton.frame = advisoryFrame
      advisoryButton.isHidden = false
    } else {
      advisoryButton.isHidden = true
    }
    bodyScroll.frame = m.bodyScrollFrame
    bodyScroll.hasVerticalScroller = m.naturalBodyHeight > m.bodyScrollFrame.height + 0.5
    bodyDocument.frame = CGRect(
      x: 0, y: 0, width: m.contentWidth, height: m.naturalBodyHeight)
    writingView?.frame = CGRect(x: 0, y: 0, width: m.contentWidth, height: m.descriptionHeight)
    if subtasksVisible {
      subtasksView.frame = CGRect(
        x: 0, y: m.descriptionHeight + 8, width: m.contentWidth, height: m.subtasksHeight)
      subtasksView.isHidden = false
    } else {
      subtasksView.isHidden = true
    }
    let frames = noticeLayoutFrames(m)
    for (view, frame) in frames {
      view.frame = frame
      view.needsLayout = true
    }
    flowView.frame = m.flowFrame
    flowView.needsLayout = true
    submitButton?.frame = m.submitFrame
    if let cancelFrame = m.cancelFrame, let cancelButton {
      cancelButton.frame = cancelFrame
      cancelButton.isHidden = false
    } else {
      cancelButton?.isHidden = true
    }
    updateSubtreeVisibility()
  }

  private func noticeLayoutFrames(_ m: ComposerMetrics) -> [(NSView, CGRect)] {
    var result: [(NSView, CGRect)] = []
    var y = m.bodyScrollFrame.maxY
    for layout in m.noticeLayouts {
      y += 10
      result.append((layout.view, CGRect(x: 16, y: y, width: m.contentWidth, height: layout.height)))
      y += layout.height
    }
    return result
  }

  private func updatePreferredSize() {
    guard let root = rootView else { return }
    var target: CGSize
    if coordinator.isPresented {
      let visibleWidth = view.window?.screen?.visibleFrame.width ?? 1024
      let width = min(520, max(360, visibleWidth - 48))
      target = desiredSize(width: width, maxHeight: maxHeight)
    } else if let prompt = coordinator.pendingDiscardPrompt {
      let view = promptView ?? TaskDraftConfirmationView(prompt: prompt, w: w, coordinator: coordinator)
      let height = view.presentationSize(forWidth: 420, maxHeight: 10000).height
      target = CGSize(width: 452, height: height + 32)
    } else {
      return
    }
    if preferredContentSize != target {
      preferredContentSize = target
      resizeWindowIfNeeded(to: target)
    }
    NotificationCenter.default.post(
      name: .nativePresentationContentSizeDidChange, object: root)
  }

  private func resizeWindowIfNeeded(to target: CGSize) {
    guard target.width > 0, target.height > 0 else { return }
    guard let window = view.window, window.contentViewController === self else { return }
    if let parent = window.sheetParent {
      let currentContent = window.contentRect(forFrameRect: window.frame).size
      if abs(currentContent.width - target.width) < 0.5, abs(currentContent.height - target.height) < 0.5 {
        return
      }
      let old = window.frame
      var frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: target))
      frame.origin.x = old.midX - frame.width / 2
      frame.origin.y = old.maxY - frame.height
      _ = parent
      window.setFrame(frame, display: true)
    }
  }

  // MARK: Actions

  private func titleSubmitted() {
    let flags = NSApp.currentEvent?.modifierFlags.intersection([.command, .shift, .option, .control]) ?? []
    if flags == [.command, .shift] {
      save(true)
    } else if flags == .command {
      save(false)
    } else {
      coordinator.revealDescription()
    }
  }

  private func save(_ more: Bool) {
    if coordinator.pendingDiscardPrompt != nil || coordinator.submitting || coordinator.isComposingIME {
      return
    }
    guard coordinator.submit(in: w, continueAdding: more) else {
      if coordinator.validationError == nil {
        coordinator.validationError =
          w.error ?? String(localized: "Check the task details.")
      }
      scheduleRefresh()
      return
    }
    dismissActivePicker()
    titleCompletion.dismiss()
    if more {
      resetComposerContent()
    } else {
      schedulePresentationUpdate()
    }
  }

  func cancelDraft() {
    coordinator.requestDismiss()
    schedulePresentationUpdate()
  }

  private func handleEscape() {
    if coordinator.isComposingIME { return }
    if coordinator.pendingDiscardPrompt != nil { return }
    if titleCompletion.isActive, titleCompletion.titleFieldHandleKey(.escape) { return }
    if dismissActivePicker() { return }
    coordinator.requestDismiss()
    schedulePresentationUpdate()
  }

  override func cancelOperation(_ sender: Any?) {
    handleEscape()
  }

  func performEscapeFromHost() {
    handleEscape()
  }

  @objc private func advisoryPressed() {
    titleCompletion.presentDuplicatesFromLastAnchor()
  }

  func popoverDidClose(_ notification: Notification) {
    if let popover = notification.object as? NSPopover, activePopover === popover {
      activePopover = nil
    }
  }

  // MARK: Pickers

  private func dismissActivePicker() -> Bool {
    var closed = false
    if let popover = activePopover {
      activePopover = nil
      popover.close()
      closed = true
    }
    if let panel = activePanel {
      activePanel = nil
      panel.close()
      closed = true
    }
    return closed
  }

  private func presentPanel(_ panel: BoardPanel, from anchor: NSView) {
    dismissActivePicker()
    panel.closed = { [weak self, weak panel] in
      guard let self, let panel, self.activePanel === panel else { return }
      self.activePanel = nil
    }
    activePanel = panel
    panel.show(from: anchor, rect: anchor.bounds)
  }

  private func presentPopover(_ controller: NSViewController, from anchor: NSView) {
    dismissActivePicker()
    let popover = NSPopover()
    popover.behavior = .transient
    popover.animates = false
    popover.contentViewController = controller
    popover.contentSize = controller.preferredContentSize
    popover.delegate = self
    activePopover = popover
    popoverHandle.track(popover, in: anchor.window ?? view.window)
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
  }

  private func showDestinationPicker(from anchor: NSView) {
    let c = coordinator
    let options = w.destinationOptions(recent: c.recentProjectIDs)
    let current = c.effectiveProjectID ?? "__inbox__"
    let actions = options.map { option in
      BoardAction(
        option.title, option.systemImage, symbolTint: option.color, selected: option.id == current
      ) { [weak self] in
        guard let self else { return }
        c.selectDestination(option.id == "__inbox__" ? nil : option.id, in: self.w)
        self.scheduleRefresh()
      }
    }
    presentPanel(
      BoardPanel(
        actions: actions, width: HaruMetrics.Menu.width,
        search: String(localized: "Move to…")), from: anchor)
  }

  private func showSchedulePicker(from anchor: NSView) {
    let c = coordinator
    let panel = BoardPanel(date: c.effectiveTaskDate) { [weak self] date in
      guard let self else { return }
      c.setTaskDate(date)
      self.scheduleRefresh()
    }
    presentPanel(panel, from: anchor)
  }

  private func showStatusPicker(from anchor: NSView) {
    let c = coordinator
    let stages = availableStages()
    guard !stages.isEmpty else { return }
    let defaultID = defaultStatusID(stages)
    let current = c.effectiveStatusID ?? defaultID
    let actions = stages.map { stage in
      BoardAction(stage.name, stage.symbol, symbolTint: stage.tint, selected: stage.id == current) {
        [weak self] in
        guard let self else { return }
        c.setStatus(stage, defaultStageID: defaultID)
        self.scheduleRefresh()
      }
    }
    presentPanel(BoardPanel(actions: actions, width: HaruMetrics.Menu.compactWidth), from: anchor)
  }

  private func showPriorityPicker(from anchor: NSView) {
    let c = coordinator
    let current = c.effectivePriority ?? 0
    let glyphs: [TaskPriorityGlyph] = [.high, .medium, .low, .none]
    let actions = glyphs.map { glyph in
      BoardAction(
        glyph.title, selected: glyph.rawValue == current, glyph: glyph
      ) { [weak self] in
        guard let self else { return }
        c.setPriority(glyph == .none ? nil : glyph.rawValue)
        self.scheduleRefresh()
      }
    }
    presentPanel(BoardPanel(actions: actions, width: HaruMetrics.Menu.compactWidth), from: anchor)
  }

  private func labelActions() -> [BoardAction] {
    let c = coordinator
    let selected = Set(c.effectiveTagIDs)
    return w.catalog.labels().map { tag in
      BoardAction(
        w.catalog.label(tag.id), tag.color == nil ? "tag" : "circle.fill",
        symbolTint: TagColor.resolved(tag.color), selected: selected.contains(tag.id)
      ) { [weak self] in
        guard let self else { return }
        c.toggleTag(tag.id)
        self.scheduleRefresh()
      }
    }
  }

  private func showTagPicker(from anchor: NSView) {
    let c = coordinator
    let picker = BoardPanel(
      actions: labelActions(), width: HaruMetrics.Menu.width,
      search: String(localized: "Search labels…"))
    picker.reload = { [weak self] in self?.labelActions() ?? [] }
    picker.configureLabels(
      existing: { [weak w] query in
        guard let w, let record = w.catalog.label(named: query) else { return nil }
        return w.catalog.label(record.id)
      },
      create: { [weak self] request in
        guard let self, let tag = self.w.createTag(request) else { return false }
        c.toggleTag(tag.id)
        self.scheduleRefresh()
        return true
      },
      manage: { [weak self] in
        guard let self else { return }
        self.dismissActivePicker()
        self.w.managingLabels = true
      })
    presentPanel(picker, from: anchor)
  }

  private func showRecurrencePicker(from anchor: NSView) {
    let c = coordinator
    let current = c.effectiveRecurrence
    let anchorDate = c.effectiveTaskDate?.start ?? Date()
    let presets: [(String, String, Int)] = [
      (String(localized: "Every day"), "day", 1),
      (String(localized: "Every week"), "week", 1),
      (String(localized: "Every 2 weeks"), "week", 2),
      (String(localized: "Every month"), "month", 1),
      (String(localized: "Every year"), "year", 1),
    ]
    var actions: [BoardAction] = presets.map { title, unit, interval in
      let selected = current?.unit == unit && current?.interval == interval
      return BoardAction(title, selected: selected) { [weak self] in
        guard let self else { return }
        var rule = RepeatRule(anchor: anchorDate, cursor: anchorDate)
        rule.unit = unit
        rule.interval = interval
        c.setRecurrence(rule)
        self.scheduleRefresh()
      }
    }
    if current != nil {
      actions.append(
        BoardAction(String(localized: "Clear recurrence"), "xmark") { [weak self] in
          guard let self else { return }
          c.setRecurrence(nil)
          self.scheduleRefresh()
        })
    }
    presentPanel(BoardPanel(actions: actions, width: 190), from: anchor)
  }

  private func showParentPicker(from anchor: NSView) {
    let c = coordinator
    let projectID = c.effectiveProjectID
    let selectedID = c.effectiveParentID
    var actions: [BoardAction] = []
    if selectedID != nil {
      actions.append(
        BoardAction(String(localized: "Clear parent task"), "xmark") { [weak self] in
          guard let self else { return }
          c.setParent(nil)
          self.scheduleRefresh()
        })
    }
    let open = w.items.filter {
      !$0.trashed && $0.completed == nil && $0.canceled == nil
        && (projectID == nil || $0.collectionID == projectID)
    }
    for task in open {
      actions.append(
        BoardAction(task.name, selected: task.id.uuidString == selectedID) { [weak self] in
          guard let self else { return }
          c.setParent(task)
          self.scheduleRefresh()
        })
    }
    presentPanel(
      BoardPanel(actions: actions, width: 260, search: String(localized: "Parent task…")),
      from: anchor)
  }

  private func showDurationPicker(from anchor: NSView) {
    let c = coordinator
    let selected = c.effectiveDuration
    let presets = [10, 15, 25, 30, 45, 60, 90, 120]
    var actions: [BoardAction] = presets.map { minutes in
      let label: String =
        minutes == 90 ? String(localized: "1h 30m") : minutes >= 60
        ? String(localized: "\(minutes / 60)h") : String(localized: "\(minutes) min")
      return BoardAction(label, selected: selected == minutes) { [weak self] in
        guard let self else { return }
        c.setDuration(minutes)
        self.scheduleRefresh()
      }
    }
    if selected != nil {
      actions.append(
        BoardAction(String(localized: "Clear estimate"), "xmark") { [weak self] in
          guard let self else { return }
          c.setDuration(nil)
          self.scheduleRefresh()
        })
    }
    presentPanel(BoardPanel(actions: actions, width: 160), from: anchor)
  }

  private func showReminderPicker(from anchor: NSView) {
    let c = coordinator
    let controller = ComposerReminderPickerController(
      reminder: c.effectiveReminder,
      onSelect: { [weak self] date in
        guard let self else { return }
        self.dismissActivePicker()
        c.setReminder(date)
        self.scheduleRefresh()
      },
      onClear: { [weak self] in
        guard let self else { return }
        self.dismissActivePicker()
        c.setReminder(nil)
        self.scheduleRefresh()
      })
    presentPopover(controller, from: anchor)
  }

  private func showAddMenu(from anchor: NSView) {
    let c = coordinator
    let stages = availableStages()
    var actions: [BoardAction] = []
    if !stages.isEmpty {
      actions.append(
        BoardAction(String(localized: "Status"), "circle.lefthalf.filled") { [weak self, weak anchor] in
          guard let self, let anchor else { return }
          self.showStatusPicker(from: anchor)
        })
    }
    actions.append(
      BoardAction(String(localized: "Priority"), "flag") { [weak self, weak anchor] in
        guard let self, let anchor else { return }
        self.showPriorityPicker(from: anchor)
      })
    actions.append(
      BoardAction(String(localized: "Labels"), "tag") { [weak self, weak anchor] in
        guard let self, let anchor else { return }
        self.showTagPicker(from: anchor)
      })
    actions.append(
      BoardAction(String(localized: "Recurrence"), "repeat") { [weak self, weak anchor] in
        guard let self, let anchor else { return }
        self.showRecurrencePicker(from: anchor)
      })
    actions.append(
      BoardAction(String(localized: "Estimate"), "clock") { [weak self, weak anchor] in
        guard let self, let anchor else { return }
        self.showDurationPicker(from: anchor)
      })
    actions.append(
      BoardAction(String(localized: "Reminder"), "bell") { [weak self, weak anchor] in
        guard let self, let anchor else { return }
        self.showReminderPicker(from: anchor)
      })
    if !inline {
      actions.append(
        BoardAction(String(localized: "Parent task"), "arrow.turn.down.right") {
          [weak self, weak anchor] in
          guard let self, let anchor else { return }
          self.showParentPicker(from: anchor)
        })
    }
    if !showSubtasks, subtasksView.canAddDraftChild {
      actions.append(
        BoardAction(String(localized: "Subtasks"), "checklist") { [weak self] in
          guard let self else { return }
          self.showSubtasks = true
          self.lastSignature = nil
          self.refreshFromCoordinator(force: true)
          self.rootView?.needsLayout = true
          self.rootView?.layoutSubtreeIfNeeded()
          DispatchQueue.main.async { [weak self] in self?.subtasksView.focusAddField() }
        })
    }
    if c.hasUnsavedInput {
      actions.append(
        BoardAction(String(localized: "Discard draft"), "trash") { [weak self] in
          guard let self else { return }
          self.dismissActivePicker()
          c.requestDiscard()
          self.schedulePresentationUpdate()
        })
    }
    presentPanel(BoardPanel(actions: actions, width: 200), from: anchor)
  }

  // MARK: Formatting Helpers

  private func formatSchedule(_ date: Date, hasTime: Bool) -> String {
    let cal = Calendar.current
    let dayPart: String
    if cal.isDateInToday(date) {
      dayPart = String(localized: "Today")
    } else if cal.isDateInTomorrow(date) {
      dayPart = String(localized: "Tomorrow")
    } else if cal.isDate(date, equalTo: Date(), toGranularity: .year) {
      dayPart = date.formatted(.dateTime.month(.abbreviated).day())
    } else {
      dayPart = date.formatted(date: .abbreviated, time: .omitted)
    }
    if hasTime {
      return "\(dayPart), \(date.formatted(date: .omitted, time: .shortened))"
    }
    return dayPart
  }

  private func formatRecurrence(_ rule: RepeatRule) -> String {
    switch rule.unit {
    case "day":
      return rule.interval == 1 ? String(localized: "Daily") : String(localized: "Every \(rule.interval)d")
    case "week":
      return rule.interval == 1 ? String(localized: "Weekly") : String(localized: "Every \(rule.interval)w")
    case "month":
      return rule.interval == 1 ? String(localized: "Monthly") : String(localized: "Every \(rule.interval)mo")
    case "year":
      return rule.interval == 1 ? String(localized: "Yearly") : String(localized: "Every \(rule.interval)y")
    case "weekdays":
      return String(localized: "Weekdays")
    default:
      return String(localized: "Repeating")
    }
  }
}


// MARK: - Shared Window Presentation Host for the Composer

/// Window-scoped host that mounts `TaskComposerView` through `NativeModalHost`
/// using the shared presentation pipeline instead of a generic sheet.
@MainActor final class TaskComposerHost {
  private let w: TaskList
  private let host = NativeModalHost()
  private weak var window: NSWindow?
  private var controller: TaskComposerView?
  private var subscriptions = Set<AnyCancellable>()
  private var scheduled = false

  init(w: TaskList) {
    self.w = w
    let c = w.composer
    Publishers.CombineLatest(c.$isPresented, c.$pendingDiscardPrompt)
      .sink { [weak self] _ in self?.schedule() }
      .store(in: &subscriptions)
  }

  func install(in window: NSWindow) {
    self.window = window
    schedule()
  }

  func dismantle() {
    host.dismiss()
    controller = nil
  }

  private func schedule() {
    guard !scheduled else { return }
    scheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.scheduled = false
      self.sync()
    }
  }

  private func sync() {
    guard let window else { return }
    let c = w.composer
    guard c.isPresented || c.pendingDiscardPrompt != nil else {
      controller = nil
      if host.isPresented { host.dismiss() }
      return
    }
    let viewController: TaskComposerView
    if let controller {
      viewController = controller
    } else {
      let created = TaskComposerView(w: w, coordinator: c)
      controller = created
      viewController = created
    }
    let configuration: PresentationConfiguration =
      c.isPresented ? .composer : .confirmationBase
    host.present(
      viewController,
      in: window,
      configuration: configuration,
      onDismiss: { [weak self] in self?.controller = nil },
      onEscape: { [weak viewController] in viewController?.performEscapeFromHost() },
      onOutsideClick: { [weak c] in c?.requestDismiss() }
    )
  }
}


// MARK: - Reminder Picker

@MainActor private final class ComposerReminderPickerController: NSViewController {
  private let reminder: Date?
  private let onSelect: (Date) -> Void
  private let onClear: () -> Void
  private let picker = NSDatePicker()

  init(reminder: Date?, onSelect: @escaping (Date) -> Void, onClear: @escaping () -> Void) {
    self.reminder = reminder
    self.onSelect = onSelect
    self.onClear = onClear
    super.init(nibName: nil, bundle: nil)
    preferredContentSize = CGSize(width: 260, height: reminder == nil ? 110 : 142)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func loadView() {
    let root = ComposerFlippedView()
    root.frame = CGRect(origin: .zero, size: preferredContentSize)
    root.wantsLayer = true
    picker.datePickerElements = [.yearMonthDay, .hourMinute]
    picker.datePickerStyle = .textFieldAndStepper
    picker.dateValue = reminder ?? Date().addingTimeInterval(3600)
    picker.setAccessibilityLabel(String(localized: "Reminder date and time"))
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(picker)
    let actions = NSStackView()
    actions.orientation = .horizontal
    actions.spacing = 8
    let setButton = HaruButton(String(localized: "Set reminder"), variant: .primary, scale: .compact) {
      [weak self] in
      guard let self else { return }
      self.onSelect(self.picker.dateValue)
    }
    let clearButton = HaruButton(String(localized: "Clear"), variant: .secondary, scale: .compact) {
      [weak self] in self?.onClear()
    }
    setButton.keyEquivalent = "\r"
    actions.addArrangedSubview(clearButton)
    actions.addArrangedSubview(setButton)
    stack.addArrangedSubview(actions)
    root.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
      stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
    ])
    view = root
  }
}

#else
import UIKit

// MARK: - iOS Wrapping Property Flow

@MainActor final class ComposerPhoneFlowView: UIView {
  private var items: [UIView] = []
  private var measuredSizes: [CGSize] = []
  private var needsMeasurement = true
  private var heightConstraint: NSLayoutConstraint?
  private var lastArrangedWidth: CGFloat = -1
  private var lastArrangedHeight: CGFloat = 0
  let spacing: CGFloat
  let lineSpacing: CGFloat

  init(spacing: CGFloat = 6, lineSpacing: CGFloat = 6) {
    self.spacing = spacing
    self.lineSpacing = lineSpacing
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    let height = heightAnchor.constraint(equalToConstant: 44)
    height.priority = .required
    height.isActive = true
    heightConstraint = height
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  func setItems(_ next: [UIView]) {
    let same = next.count == items.count && zip(items, next).allSatisfy { pair in
      pair.0 === pair.1
    }
    for view in items where !next.contains(where: { $0 === view }) {
      view.removeFromSuperview()
    }
    items = next
    for view in next where view.superview !== self {
      view.translatesAutoresizingMaskIntoConstraints = true
      addSubview(view)
    }
    if !same {
      needsMeasurement = true
      lastArrangedWidth = -1
      setNeedsLayout()
    }
  }

  func invalidateSizes() {
    needsMeasurement = true
    lastArrangedWidth = -1
    setNeedsLayout()
  }

  private func size(of view: UIView) -> CGSize {
    let size: CGSize
    if let button = view as? UIButton {
      size = button.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
    } else {
      size = view.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
    }
    return CGSize(width: max(44, ceil(size.width)), height: max(44, ceil(size.height)))
  }

  @discardableResult
  private func arrange(width: CGFloat, place: Bool) -> CGSize {
    guard width > 0 else { return CGSize(width: 0, height: 44) }
    if !needsMeasurement, lastArrangedWidth == width, measuredSizes.count == items.count {
      if place { placeItems(width: width, height: lastArrangedHeight) }
      return CGSize(width: width, height: lastArrangedHeight)
    }
    if needsMeasurement || measuredSizes.count != items.count {
      measuredSizes = items.map { size(of: $0) }
      needsMeasurement = false
    }
    let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    var frames: [CGRect] = Array(repeating: .zero, count: items.count)
    var first = 0
    var y: CGFloat = 0
    while first < items.count {
      var last = first
      var x: CGFloat = 0
      var rowHeight: CGFloat = 0
      while last < items.count {
        let item = measuredSizes[last]
        let start = last == first ? 0 : x + spacing
        if last > first, start + item.width > width { break }
        let drawX = rtl ? width - start - item.width : start
        frames[last] = CGRect(x: drawX, y: y, width: item.width, height: item.height)
        x = start + item.width
        rowHeight = max(rowHeight, item.height)
        last += 1
      }
      for i in first..<last {
        let item = measuredSizes[i]
        frames[i].origin.y = y + (rowHeight - item.height) / 2
      }
      y += rowHeight
      if last < items.count { y += lineSpacing }
      first = last
    }
    let height = max(44, ceil(y))
    lastArrangedWidth = width
    lastArrangedHeight = height
    if place { placeItems(width: width, height: height) }
    return CGSize(width: width, height: height)
  }

  private func placeItems(width: CGFloat, height: CGFloat) {
    let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    var first = 0
    var y: CGFloat = 0
    while first < items.count {
      var last = first
      var x: CGFloat = 0
      var rowHeight: CGFloat = 0
      while last < items.count {
        let item = measuredSizes[last]
        let start = last == first ? 0 : x + spacing
        if last > first, start + item.width > width { break }
        let drawX = rtl ? width - start - item.width : start
        items[last].frame = CGRect(x: drawX, y: y, width: item.width, height: item.height)
        x = start + item.width
        rowHeight = max(rowHeight, item.height)
        last += 1
      }
      // Re-center items on the row baseline.
      for i in first..<last {
        let item = measuredSizes[i]
        items[i].frame.origin.y = y + (rowHeight - item.height) / 2
      }
      y += rowHeight
      if last < items.count { y += lineSpacing }
      first = last
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.width > 0 else { return }
    let size = arrange(width: bounds.width, place: true)
    if abs((heightConstraint?.constant ?? 0) - size.height) > 0.5 {
      heightConstraint?.constant = size.height
    }
  }
}

// MARK: - iOS Title Completion Adapter

@MainActor final class ComposerPhoneTitleCompletionAdapter: TaskTitleCompletionDelegate {
  let completion: TaskCompletionController
  weak var coordinator: TaskComposerCoordinator?

  init(completion: TaskCompletionController, coordinator: TaskComposerCoordinator) {
    self.completion = completion
    self.coordinator = coordinator
  }

  func titleFieldDidChange(
    text: String,
    selection: NSRange,
    isComposing: Bool,
    anchorRect: CGRect,
    in hostView: TitleCompletionHostView,
    editor: TaskTitleEditorAdapter
  ) {
    coordinator?.isComposingIME = isComposing
    coordinator?.caretOffset = selection.location
    guard coordinator?.draft.habitGoal == nil else { return }
    completion.titleFieldDidChange(
      text: text, selection: selection, isComposing: isComposing, anchorRect: anchorRect,
      in: hostView, editor: editor)
  }

  func titleFieldSelectionDidChange(text: String, selection: NSRange, isComposing: Bool) {
    coordinator?.isComposingIME = isComposing
    coordinator?.caretOffset = selection.location
    guard coordinator?.draft.habitGoal == nil else { return }
    completion.titleFieldSelectionDidChange(text: text, selection: selection, isComposing: isComposing)
  }

  func titleFieldViewportDidChange(anchorRect: CGRect, in hostView: TitleCompletionHostView) {
    guard coordinator?.draft.habitGoal == nil else { return }
    completion.titleFieldViewportDidChange(anchorRect: anchorRect, in: hostView)
  }

  func titleFieldHandleKey(_ key: TitleCompletionKey) -> Bool {
    guard coordinator?.draft.habitGoal == nil else { return false }
    return completion.titleFieldHandleKey(key)
  }

  func titleFieldDidEndEditing() {
    coordinator?.isComposingIME = false
    completion.titleFieldDidEndEditing()
  }
}

// MARK: - iOS Discard Confirmation

@MainActor final class ComposerPhoneConfirmationView: UIView {
  private let titleLabel = UILabel()
  private let messageLabel = UILabel()
  private let spacer = UIView()
  private let buttonRow = UIStackView()
  private let contentStack = UIStackView()

  init(prompt: TaskComposerDiscardPrompt, w: TaskList, coordinator: TaskComposerCoordinator) {
    let discard: HaruButton
    let cancel: HaruButton
    let primary: HaruButton?
    var buttonOrder: [UIView] = []
    switch prompt {
    case .dismissWithChanges:
      discard = HaruButton(
        String(localized: "Discard"), variant: .destructive, scale: .compact
      ) { coordinator.confirmDiscardDraft() }
      cancel = HaruButton(
        String(localized: "Keep Editing"), variant: .secondary, scale: .compact
      ) { coordinator.cancelDiscardPrompt() }
      primary = HaruButton(
        String(localized: "Save Draft"), variant: .primary, scale: .compact
      ) { coordinator.confirmSaveDraftAndDismiss() }
    case .explicitDiscard:
      discard = HaruButton(
        String(localized: "Discard"), variant: .destructive, scale: .compact
      ) { coordinator.confirmDiscardDraft() }
      cancel = HaruButton(
        String(localized: "Keep Editing"), variant: .secondary, scale: .compact
      ) { coordinator.cancelDiscardPrompt() }
      primary = nil
    case .replaceRetainedDraft(let context, _):
      discard = HaruButton(
        String(localized: "Discard & Start New"), variant: .destructive, scale: .compact
      ) { coordinator.confirmReplaceRetainedDraft(with: context, in: w) }
      cancel = HaruButton(
        String(localized: "Cancel"), variant: .secondary, scale: .compact
      ) { coordinator.cancelDiscardPrompt() }
      primary = HaruButton(
        String(localized: "Resume Draft"), variant: .primary, scale: .compact
      ) { coordinator.resumeRetainedDraft(in: w) }
    }
    // Determine horizontal vs vertical arrangement from intrinsic compact widths.
    let margin: CGFloat = 72
    let available = max(240, UIScreen.main.bounds.width - margin)
    let horizontalButtons: [HaruButton] = [discard, cancel] + (primary.map { [$0] } ?? [])
    let needed = horizontalButtons.reduce(0) { $0 + $1.intrinsicContentSize.width }
      + CGFloat(max(0, horizontalButtons.count - 1)) * 8
      + (primary != nil ? 8 : 0)
    let horizontal = needed <= available
    if horizontal {
      buttonOrder.append(discard)
      buttonOrder.append(spacer)
      buttonOrder.append(cancel)
      if let primary { buttonOrder.append(primary) }
    } else {
      if let primary { buttonOrder.append(primary) }
      buttonOrder.append(cancel)
      buttonOrder.append(discard)
    }
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    backgroundColor = HaruColors.surfacePopover
    layer.cornerRadius = 14
    layer.cornerCurve = .continuous
    layer.borderWidth = 0.75
    layer.borderColor = HaruColors.borderSubtle.cgColor
    layer.shadowColor = UIColor.black.cgColor
    layer.shadowOpacity = 0.18
    layer.shadowRadius = 22
    layer.shadowOffset = CGSize(width: 0, height: 10)

    titleLabel.text = prompt.title
    titleLabel.font = HaruTypography.inlineTitle
    titleLabel.textColor = HaruColors.textPrimary
    titleLabel.numberOfLines = 0
    titleLabel.accessibilityTraits = .header
    titleLabel.accessibilityLabel = prompt.title
    messageLabel.text = prompt.message
    messageLabel.font = HaruTypography.body
    messageLabel.textColor = HaruColors.textSecondary
    messageLabel.numberOfLines = 0
    messageLabel.accessibilityLabel = prompt.message

    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = 8
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.addArrangedSubview(titleLabel)
    contentStack.addArrangedSubview(messageLabel)
    contentStack.setCustomSpacing(20, after: messageLabel)

    buttonRow.axis = horizontal ? .horizontal : .vertical
    buttonRow.alignment = horizontal ? .center : .fill
    buttonRow.distribution = .fill
    buttonRow.spacing = 8
    buttonRow.translatesAutoresizingMaskIntoConstraints = false
    for view in buttonOrder {
      if view === spacer {
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        buttonRow.addArrangedSubview(spacer)
      } else {
        let button = view as! HaruButton
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        buttonRow.addArrangedSubview(button)
      }
    }
    contentStack.addArrangedSubview(buttonRow)
    addSubview(contentStack)
    NSLayoutConstraint.activate([
      contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
      contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -20),
      contentStack.topAnchor.constraint(equalTo: topAnchor, constant: 20),
      contentStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -20),
    ])
    accessibilityViewIsModal = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

// MARK: - iOS Pickers

@MainActor final class ComposerPhoneDateController: UIViewController {
  private let date: TaskDate?
  private let onApply: (TaskDate?) -> Void

  init(date: TaskDate?, onApply: @escaping (TaskDate?) -> Void) {
    self.date = date
    self.onApply = onApply
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .pageSheet
    if let sheet = sheetPresentationController {
      sheet.detents = [.medium(), .large()]
      sheet.prefersGrabberVisible = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfacePopover
    let editor = TaskDateEditor(date) { [weak self] value in
      guard let self else { return }
      self.onApply(value)
      self.dismiss(animated: true)
    }
    editor.translatesAutoresizingMaskIntoConstraints = false
    let scroll = UIScrollView()
    scroll.translatesAutoresizingMaskIntoConstraints = false
    scroll.keyboardDismissMode = .interactive
    scroll.addSubview(editor)
    view.addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: view.topAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      editor.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 18),
      editor.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -18),
      editor.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 18),
      editor.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -18),
      editor.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -36),
    ])
  }
}

@MainActor final class ComposerPhoneReminderController: UIViewController {
  private let initial: Date?
  private let onApply: (Date?) -> Void
  private let picker = UIDatePicker()

  init(reminder: Date?, onApply: @escaping (Date?) -> Void) {
    self.initial = reminder
    self.onApply = onApply
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .pageSheet
    if let sheet = sheetPresentationController {
      sheet.detents = [.medium()]
      sheet.prefersGrabberVisible = true
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfacePopover
    picker.datePickerMode = .dateAndTime
    picker.preferredDatePickerStyle = .inline
    picker.date = initial ?? Date().addingTimeInterval(3600)
    picker.accessibilityLabel = String(localized: "Reminder date and time")
    picker.translatesAutoresizingMaskIntoConstraints = false
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 14
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.addArrangedSubview(picker)
    let actions = UIStackView()
    actions.axis = .horizontal
    actions.spacing = 10
    actions.distribution = .fillEqually
    let clear = HaruButton(String(localized: "Clear"), variant: .secondary, scale: .compact) {
      [weak self] in
      guard let self else { return }
      self.onApply(nil)
      self.dismiss(animated: true)
    }
    let set = HaruButton(String(localized: "Set reminder"), variant: .primary, scale: .compact) {
      [weak self] in
      guard let self else { return }
      self.onApply(self.picker.date)
      self.dismiss(animated: true)
    }
    actions.addArrangedSubview(clear)
    actions.addArrangedSubview(set)
    stack.addArrangedSubview(actions)
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 18),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -18),
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 18),
    ])
  }
}

// MARK: - Task Composer View (iOS)

@MainActor final class TaskComposerView: UIViewController, UITextFieldDelegate, UIGestureRecognizerDelegate {
  private let w: TaskList
  private let coordinator: TaskComposerCoordinator
  let maxHeight: CGFloat
  let inline: Bool
  var closeAction: (() -> Void)?

  private let scrollView = UIScrollView()
  private let stack = UIStackView()
  private let titleRow = UIStackView()
  private var titleField: TaskTitleField?
  private let advisoryButton = UIButton(type: .system)
  private var titleCompletion: TaskCompletionController!
  private var titleAdapter: ComposerPhoneTitleCompletionAdapter!
  private var editor = DraftEditor()
  private var writingView: DraftWritingView?
  private let subtasksStack = UIStackView()
  private var pendingSubtaskField: UITextField?
  private let noticeStack = UIStackView()
  private let revalidationRow = UIStackView()
  private let revalidationLabel = UILabel()
  private var validationNotice: InlineNotice?
  private let flowView = ComposerPhoneFlowView(spacing: 6, lineSpacing: 6)
  private let actionRow = UIStackView()
  private var cancelButton: UIButton?
  private var submitButton: UIButton?
  private var attachmentsControl: DraftPaperclip?
  private var habitGoalControl: HabitGoalControl?
  private var habitListControl: HabitListControl?

  private var confirmationOverlay: UIView?
  private var confirmationCard: ComposerPhoneConfirmationView?
  private var mountedPrompt: TaskComposerDiscardPrompt?

  private var subscriptions = Set<AnyCancellable>()
  private var presentationScheduled = false
  private var refreshScheduled = false
  private var composerVisible = true
  private var needsComposerReset = false
  private var builtHabitMode = false
  private var showSubtasks = false
  private var subtasksVisible = false
  private var didInitialFocus = false
  private var isClosing = false
  private var lastSignature: DraftSignature?
  private var advisoryVisible = false
  private var lastLayoutWidth: CGFloat = 0

  private struct DraftSignature: Equatable {
    let habit: Bool
    let habitGoal: HabitGoal?
    let habitReminder: Int?
    let projectID: DraftProperty<String>
    let statusID: DraftProperty<String>
    let taskDate: DraftProperty<TaskDate>
    let priority: DraftProperty<Int>
    let tagIDs: DraftProperty<[String]>
    let recurrence: DraftProperty<RepeatRule>
    let estimate: DraftProperty<Int>
    let reminder: DraftProperty<Date>
    let parentID: DraftProperty<String>
    let subtasks: [String]
    let validationError: String?
    let revalidationNotice: String?
    let hasTitle: Bool
    let duplicateCount: Int
  }

  init(w: TaskList, coordinator: TaskComposerCoordinator, maxHeight: CGFloat = 520, inline: Bool = false) {
    self.w = w
    self.coordinator = coordinator
    self.maxHeight = maxHeight
    self.inline = inline
    builtHabitMode = coordinator.draft.habitGoal != nil
    super.init(nibName: nil, bundle: nil)
    isModalInPresentation = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfaceBase
    buildLayout()
    setupSubscriptions()
    composerVisible = coordinator.isPresented
    needsComposerReset = !coordinator.isPresented && coordinator.pendingDiscardPrompt != nil
    applyPresentationNow()
    refreshFromCoordinator(force: true)
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    applyPresentationNow()
    if coordinator.isPresented, coordinator.pendingDiscardPrompt == nil, !didInitialFocus {
      didInitialFocus = true
      DispatchQueue.main.async { [weak self] in self?.focusTitle() }
    }
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    if abs(lastLayoutWidth - view.bounds.width) > 0.5 {
      lastLayoutWidth = view.bounds.width
      flowView.setNeedsLayout()
    }
  }

  private func buildLayout() {
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.keyboardDismissMode = .interactive
    scrollView.alwaysBounceVertical = true
    scrollView.contentInsetAdjustmentBehavior = .automatic
    view.addSubview(scrollView)

    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(stack)
    NSLayoutConstraint.activate([
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: view.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
      stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor, constant: 16),
      stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -16),
      stack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),
    ])

    titleCompletion = TaskCompletionController()
    configureTitleCompletion()
    titleAdapter = ComposerPhoneTitleCompletionAdapter(
      completion: titleCompletion, coordinator: coordinator)
    buildTitleRow()

    buildWritingView()
    if let writingView {
      stack.addArrangedSubview(writingView)
      let minHeight = writingView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
      minHeight.isActive = true
    }

    subtasksStack.axis = .vertical
    subtasksStack.alignment = .fill
    subtasksStack.spacing = 4
    subtasksStack.isHidden = true
    stack.addArrangedSubview(subtasksStack)

    noticeStack.axis = .vertical
    noticeStack.alignment = .fill
    noticeStack.spacing = 6
    revalidationRow.axis = .horizontal
    revalidationRow.alignment = .top
    revalidationRow.spacing = 6
    let infoIcon = UIImageView(
      image: UIImage(
        systemName: "info.circle",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 11.5, weight: .regular)))
    infoIcon.tintColor = HaruColors.textSecondary
    infoIcon.setContentHuggingPriority(.required, for: .horizontal)
    infoIcon.setContentCompressionResistancePriority(.required, for: .horizontal)
    revalidationLabel.font = .systemFont(ofSize: 12)
    revalidationLabel.textColor = HaruColors.textSecondary
    revalidationLabel.numberOfLines = 0
    let dismiss = UIButton(type: .system)
    dismiss.setImage(
      UIImage(
        systemName: "xmark",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .medium)),
      for: .normal)
    dismiss.tintColor = HaruColors.textSecondary
    dismiss.accessibilityLabel = String(localized: "Dismiss")
    dismiss.addAction(
      UIAction { [weak self] _ in self?.coordinator.revalidationNotice = nil }, for: .touchUpInside)
    dismiss.setContentHuggingPriority(.required, for: .horizontal)
    dismiss.widthAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
    dismiss.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
    revalidationRow.addArrangedSubview(infoIcon)
    revalidationRow.addArrangedSubview(revalidationLabel)
    revalidationRow.addArrangedSubview(dismiss)
    revalidationRow.isHidden = true
    noticeStack.addArrangedSubview(revalidationRow)
    stack.addArrangedSubview(noticeStack)

    stack.addArrangedSubview(flowView)

    actionRow.axis = .horizontal
    actionRow.alignment = .center
    actionRow.spacing = 8
    let cancel = UIButton(type: .system)
    cancel.setTitle(String(localized: "Cancel"), for: .normal)
    cancel.titleLabel?.font = .systemFont(ofSize: 13, weight: .medium)
    cancel.setTitleColor(HaruColors.textSecondary, for: .normal)
    cancel.accessibilityLabel = String(localized: "Cancel")
    cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    cancel.addAction(UIAction { [weak self] _ in self?.cancelDraft() }, for: .touchUpInside)
    cancelButton = cancel
    actionRow.addArrangedSubview(cancel)
    let spacer = UIView()
    spacer.setContentHuggingPriority(.init(1), for: .horizontal)
    actionRow.addArrangedSubview(spacer)
    let submit = UIButton(type: .system)
    submit.setImage(
      UIImage(
        systemName: "arrow.up.circle.fill",
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 24, weight: .regular)),
      for: .normal)
    submit.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    submit.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    submit.addAction(
      UIAction { [weak self] _ in self?.save(false) }, for: .touchUpInside)
    submitButton = submit
    actionRow.addArrangedSubview(submit)
    stack.addArrangedSubview(actionRow)
  }

  private func configureTitleCompletion() {
    let habit = coordinator.draft.habitGoal != nil
    titleCompletion.configure(
      library: w,
      excludingTaskID: nil,
      enableDuplicates: !habit
    ) { [weak self] action in
      guard let self else { return nil }
      return self.coordinator.prepareCompletionAction(action, in: self.w)
    }
  }

  private func buildTitleRow() {
    titleRow.arrangedSubviews.forEach {
      titleRow.removeArrangedSubview($0)
      $0.removeFromSuperview()
    }
    titleRow.axis = .horizontal
    titleRow.alignment = .top
    titleRow.spacing = 8
    let habit = coordinator.draft.habitGoal != nil
    let placeholder =
      habit
      ? String(localized: "Habit name")
      : (inline ? String(localized: "Subtask title") : String(localized: "What needs to be done?"))
    let label =
      habit
      ? String(localized: "Habit name")
      : (inline ? String(localized: "Subtask title") : String(localized: "Task title"))
    let field = TaskTitleField(
      value: coordinator.draft.title,
      placeholder: placeholder,
      size: 18,
      multiline: false,
      label: label
    ) { [weak self] value in
      guard let self else { return }
      if self.coordinator.draft.title != value { self.coordinator.draft.title = value }
      if self.coordinator.validationError != nil { self.coordinator.validationError = nil }
    }
    field.completion = titleAdapter
    field.setContentHuggingPriority(.init(1), for: .horizontal)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    field.setContentCompressionResistancePriority(.required, for: .vertical)
    field.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
    titleField = field
    titleRow.addArrangedSubview(field)

    advisoryButton.setTitleColor(HaruColors.textSecondary, for: .normal)
    advisoryButton.titleLabel?.font = .systemFont(ofSize: 11.5)
    advisoryButton.titleLabel?.lineBreakMode = .byTruncatingTail
    advisoryButton.isHidden = true
    advisoryButton.addAction(
      UIAction { [weak self] _ in self?.titleCompletion.presentDuplicatesFromLastAnchor() },
      for: .touchUpInside)
    advisoryButton.setContentHuggingPriority(.required, for: .horizontal)
    advisoryButton.setContentCompressionResistancePriority(.required, for: .horizontal)
    titleRow.addArrangedSubview(advisoryButton)
    if titleRow.superview == nil { stack.insertArrangedSubview(titleRow, at: 0) }
  }

  private func buildWritingView() {
    writingView?.removeFromSuperview()
    let writing = DraftWritingView(
      w: w,
      editor: editor,
      text: coordinator.draft.description,
      media: coordinator.draft.media,
      files: coordinator.draft.files,
      placeholder: String(localized: "Description…")
    ) { [weak self] text, media, files in
      guard let self else { return }
      if self.coordinator.draft.description != text { self.coordinator.draft.description = text }
      if self.coordinator.draft.media != media { self.coordinator.draft.media = media }
      if self.coordinator.draft.files != files { self.coordinator.draft.files = files }
    }
    writing.translatesAutoresizingMaskIntoConstraints = false
    writingView = writing
  }

  private func resetComposerContent() {
    builtHabitMode = coordinator.draft.habitGoal != nil
    configureTitleCompletion()
    buildTitleRow()
    editor = DraftEditor()
    if let old = writingView {
      stack.removeArrangedSubview(old)
      old.removeFromSuperview()
    }
    buildWritingView()
    if let writingView {
      stack.insertArrangedSubview(writingView, at: min(1, stack.arrangedSubviews.count))
      writingView.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
    }
    pendingSubtaskField?.text = coordinator.pendingSubtaskText
    lastSignature = nil
    refreshFromCoordinator(force: true)
  }

  private func setupSubscriptions() {
    let c = coordinator
    c.$draft.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
    c.$validationError.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
    c.$revalidationNotice.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
    titleCompletion.$duplicateMatches.sink { [weak self] _ in self?.scheduleRefresh() }.store(in: &subscriptions)
    c.$focusTitleNonce.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self else { return }
      guard self.coordinator.isPresented, self.coordinator.pendingDiscardPrompt == nil else { return }
      self.focusTitle()
    }.store(in: &subscriptions)
    c.$focusDescriptionNonce.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self else { return }
      guard self.coordinator.isPresented, self.coordinator.pendingDiscardPrompt == nil else { return }
      self.focusDescription()
    }.store(in: &subscriptions)
    Publishers.CombineLatest(c.$isPresented, c.$pendingDiscardPrompt)
      .sink { [weak self] _ in self?.schedulePresentationUpdate() }
      .store(in: &subscriptions)
  }

  private func scheduleRefresh() {
    guard !refreshScheduled else { return }
    refreshScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.refreshScheduled = false
      self.refreshFromCoordinator(force: false)
    }
  }

  private func schedulePresentationUpdate() {
    guard !presentationScheduled else { return }
    presentationScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.presentationScheduled = false
      self.applyPresentationNow()
    }
  }

  // MARK: Presentation

  private func applyPresentationNow() {
    let presented = coordinator.isPresented
    let prompt = coordinator.pendingDiscardPrompt
    if presented && needsComposerReset {
      needsComposerReset = false
      resetComposerContent()
    }
    if (coordinator.draft.habitGoal != nil) != builtHabitMode {
      needsComposerReset = true
      if presented {
        needsComposerReset = false
        resetComposerContent()
      }
    }
    let becameVisible = presented && !composerVisible
    composerVisible = presented
    if !presented {
      titleCompletion.dismiss()
      coordinator.resolveValidationFeedback(in: w)
    }
    updateConfirmation(prompt)
    if !presented, prompt == nil, viewIfLoaded?.window != nil {
      closeIfNeeded()
    }
    let visible = composerVisible
    scrollView.isHidden = !visible
    scrollView.isUserInteractionEnabled = visible
    if presented && becameVisible {
      refreshFromCoordinator(force: true)
      if didInitialFocus {
        DispatchQueue.main.async { [weak self] in self?.focusTitle() }
      }
    } else {
      refreshFromCoordinator(force: false)
    }
  }

  private func updateConfirmation(_ prompt: TaskComposerDiscardPrompt?) {
    if let prompt, mountedPrompt == prompt, confirmationCard != nil {
      confirmationOverlay?.isHidden = false
      return
    }
    confirmationOverlay?.removeFromSuperview()
    confirmationOverlay = nil
    confirmationCard = nil
    mountedPrompt = nil
    guard let prompt, let root = viewIfLoaded else { return }
    let overlay = UIView()
    overlay.translatesAutoresizingMaskIntoConstraints = false
    overlay.backgroundColor = HaruColors.blackOverlay(opacity: 0.24)
    overlay.accessibilityViewIsModal = true
    let tap = UITapGestureRecognizer(target: self, action: #selector(confirmationBackdropTapped(_:)))
    tap.delegate = self
    overlay.addGestureRecognizer(tap)
    let card = ComposerPhoneConfirmationView(prompt: prompt, w: w, coordinator: coordinator)
    overlay.addSubview(card)
    root.addSubview(overlay)
    NSLayoutConstraint.activate([
      overlay.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      overlay.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      overlay.topAnchor.constraint(equalTo: root.topAnchor),
      overlay.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      card.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
      card.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
      card.leadingAnchor.constraint(greaterThanOrEqualTo: overlay.leadingAnchor, constant: 16),
      card.trailingAnchor.constraint(lessThanOrEqualTo: overlay.trailingAnchor, constant: -16),
      card.topAnchor.constraint(greaterThanOrEqualTo: overlay.safeAreaLayoutGuide.topAnchor, constant: 16),
      card.bottomAnchor.constraint(lessThanOrEqualTo: overlay.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      card.widthAnchor.constraint(lessThanOrEqualToConstant: 420),
    ])
    let fill = card.widthAnchor.constraint(equalTo: overlay.widthAnchor, constant: -32)
    fill.priority = .defaultHigh
    fill.isActive = true
    confirmationOverlay = overlay
    confirmationCard = card
    mountedPrompt = prompt
    UIAccessibility.post(notification: .screenChanged, argument: card)
  }

  @objc private func confirmationBackdropTapped(_ recognizer: UITapGestureRecognizer) {
    coordinator.cancelDiscardPrompt()
    schedulePresentationUpdate()
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    guard let card = confirmationCard else { return true }
    let point = touch.location(in: confirmationOverlay)
    return !card.frame.contains(point)
  }

  private func closeIfNeeded() {
    guard !isClosing, !coordinator.isPresented, coordinator.pendingDiscardPrompt == nil else { return }
    isClosing = true
    if let closeAction {
      closeAction()
      return
    }
    dismiss(animated: !UIAccessibility.isReduceMotionEnabled)
  }

  private func focusTitle() {
    guard composerVisible, coordinator.pendingDiscardPrompt == nil,
      let field = titleField, viewIfLoaded?.window != nil
    else { return }
    field.field.becomeFirstResponder()
  }

  private func focusDescription() {
    guard composerVisible, coordinator.pendingDiscardPrompt == nil,
      let writing = writingView, viewIfLoaded?.window != nil
    else { return }
    writing.textView.becomeFirstResponder()
  }

  // MARK: Refresh

  private func currentSignature() -> DraftSignature {
    let draft = coordinator.draft
    return DraftSignature(
      habit: draft.habitGoal != nil,
      habitGoal: draft.habitGoal,
      habitReminder: draft.habitReminder,
      projectID: draft.projectID,
      statusID: draft.statusID,
      taskDate: draft.taskDate,
      priority: draft.priority,
      tagIDs: draft.tagIDs,
      recurrence: draft.recurrence,
      estimate: draft.estimate,
      reminder: draft.reminder,
      parentID: draft.parentID,
      subtasks: draft.subtasks,
      validationError: coordinator.validationError,
      revalidationNotice: coordinator.revalidationNotice,
      hasTitle: !coordinator.normalizedTitle.isEmpty,
      duplicateCount: titleCompletion.duplicateMatches.count)
  }

  private func refreshFromCoordinator(force: Bool) {
    let signature = currentSignature()
    if !force, signature == lastSignature { return }
    let previousHabit = lastSignature?.habit
    lastSignature = signature
    if previousHabit != nil, previousHabit != signature.habit, composerVisible {
      resetComposerContent()
      return
    }
    refreshAdvisory()
    refreshSubmit()
    refreshSubtasks()
    refreshProperties()
    refreshNotices()
    let visible = composerVisible
    scrollView.isHidden = !visible
    if visible, let field = titleField {
      field.isHidden = false
    }
  }

  private func refreshAdvisory() {
    let count = titleCompletion.duplicateMatches.count
    advisoryVisible = count > 0
    let text = count == 1 ? String(localized: "1 similar task") : String(localized: "\(count) similar tasks")
    advisoryButton.setTitle(text, for: .normal)
    advisoryButton.accessibilityLabel = text
    advisoryButton.isHidden = !(composerVisible && advisoryVisible)
  }

  private func refreshSubmit() {
    let habit = coordinator.draft.habitGoal != nil
    let label = habit ? String(localized: "Create habit") : String(localized: "Create task")
    let canSubmit = coordinator.canSubmit
    submitButton?.accessibilityLabel = label
    submitButton?.isEnabled = canSubmit
    submitButton?.tintColor = canSubmit ? Kind.tasks.tint : HaruColors.secondaryTone(opacity: 0.35)
  }

  private func canAddDraftChild() -> Bool {
    guard let parent = coordinator.effectiveParentID.flatMap(UUID.init(uuidString:)) else { return true }
    return w.canAddSubtask(to: parent, additionalDepth: 1)
  }

  private func refreshSubtasks() {
    let titles = coordinator.draft.subtasks
    let visible = showSubtasks || !titles.isEmpty
    subtasksVisible = visible
    subtasksStack.isHidden = !visible
    subtasksStack.arrangedSubviews.forEach {
      subtasksStack.removeArrangedSubview($0)
      $0.removeFromSuperview()
    }
    pendingSubtaskField = nil
    guard visible else { return }
    for (index, title) in titles.enumerated() {
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = 6
      let icon = UIImageView(
        image: UIImage(
          systemName: "circle",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .regular)))
      icon.tintColor = HaruColors.textTertiary
      icon.widthAnchor.constraint(equalToConstant: 14).isActive = true
      let label = UILabel()
      label.text = title
      label.font = .systemFont(ofSize: 13)
      label.textColor = HaruColors.textPrimary
      label.lineBreakMode = .byTruncatingTail
      let remove = UIButton(type: .system)
      remove.setImage(
        UIImage(
          systemName: "xmark",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 10, weight: .medium)),
        for: .normal)
      remove.tintColor = HaruColors.textSecondary
      remove.accessibilityLabel = String(localized: "Remove subtask \(title)")
      remove.widthAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
      remove.heightAnchor.constraint(greaterThanOrEqualToConstant: 32).isActive = true
      remove.addAction(
        UIAction { [weak self] _ in
          guard let self, self.coordinator.draft.subtasks.indices.contains(index) else { return }
          self.coordinator.draft.subtasks.remove(at: index)
        }, for: .touchUpInside)
      row.addArrangedSubview(icon)
      row.addArrangedSubview(label)
      row.addArrangedSubview(remove)
      subtasksStack.addArrangedSubview(row)
    }
    if canAddDraftChild() {
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = 6
      let icon = UIImageView(
        image: UIImage(
          systemName: "plus",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .medium)))
      icon.tintColor = HaruColors.textSecondary
      icon.widthAnchor.constraint(equalToConstant: 14).isActive = true
      let field = UITextField()
      field.placeholder = String(localized: "Add subtask…")
      field.font = .systemFont(ofSize: 13)
      field.borderStyle = .none
      field.accessibilityLabel = String(localized: "Add subtask…")
      field.text = coordinator.pendingSubtaskText
      field.delegate = self
      field.returnKeyType = .done
      field.addAction(
        UIAction { [weak self, weak field] _ in
          guard let self, let field, field.markedTextRange == nil else { return }
          self.coordinator.pendingSubtaskText = field.text ?? ""
        }, for: .editingChanged)
      field.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
      pendingSubtaskField = field
      row.addArrangedSubview(icon)
      row.addArrangedSubview(field)
      subtasksStack.addArrangedSubview(row)
    }
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    guard textField === pendingSubtaskField else { return false }
    let trimmed = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    textField.text = ""
    coordinator.pendingSubtaskText = ""
    coordinator.draft.subtasks.append(trimmed)
    DispatchQueue.main.async { [weak self] in
      self?.pendingSubtaskField?.becomeFirstResponder()
    }
    return true
  }

  private func refreshNotices() {
    if let notice = coordinator.revalidationNotice, !notice.isEmpty {
      revalidationLabel.text = notice
      revalidationLabel.accessibilityLabel = notice
      revalidationRow.isHidden = !composerVisible
    } else {
      revalidationRow.isHidden = true
    }
    if let error = coordinator.validationError, !error.isEmpty {
      let documentID = coordinator.draft.operationID
      let item =
        w.feedback.inlineNotice(for: .document(documentID))
        ?? FeedbackPolicy.resolve(
          .invalidPropertyInput(documentID: documentID, field: nil, message: error))
        ?? FeedbackItem(
          dedupeKey: FeedbackPolicy.inlinePropertyKey(documentID: documentID, field: nil),
          presentation: .inline,
          severity: .error,
          scope: .document(documentID),
          lifetime: .persistent,
          symbol: "exclamationmark.circle",
          title: String(localized: "Check this value"),
          detail: error,
          dismissible: false)
      if let validationNotice {
        validationNotice.update(item)
      } else {
        let created = InlineNotice(item: item)
        created.translatesAutoresizingMaskIntoConstraints = false
        noticeStack.addArrangedSubview(created)
        validationNotice = created
      }
      validationNotice?.isHidden = !composerVisible
    } else {
      validationNotice?.isHidden = true
      coordinator.resolveValidationFeedback(in: w)
    }
    noticeStack.isHidden = !composerVisible
      || (revalidationRow.isHidden && (validationNotice?.isHidden ?? true))
  }

  // MARK: iOS Flow Chips

  private func chipButton(
    title: String,
    symbol: String? = nil,
    symbolTint: UIColor? = nil,
    titleColor: UIColor = HaruColors.textSecondary,
    background: UIColor? = nil,
    accessibility: String,
    menu: UIMenu? = nil,
    action: (() -> Void)? = nil
  ) -> UIButton {
    var config = UIButton.Configuration.plain()
    config.title = title
    config.image = symbol.flatMap {
      UIImage(
        systemName: $0,
        withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .medium))
    }
    config.imagePadding = 5
    config.imageColorTransformer = UIConfigurationColorTransformer { _ in
      symbolTint ?? titleColor
    }
    config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(
      pointSize: 12, weight: .medium)
    config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
    config.background.backgroundColor = background ?? .clear
    config.background.cornerRadius = 7
    config.baseForegroundColor = titleColor
    config.titleLineBreakMode = .byTruncatingTail
    config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
      incoming in
      var outgoing = incoming
      outgoing.font = .systemFont(ofSize: 13, weight: .medium)
      return outgoing
    }
    let button = UIButton(configuration: config)
    button.accessibilityLabel = accessibility
    if let menu {
      button.showsMenuAsPrimaryAction = true
      button.menu = menu
    } else if let action {
      button.addAction(UIAction { _ in action() }, for: .touchUpInside)
    }
    return button
  }

  private func menuAction(
    _ title: String, selected: Bool = false, symbol: String? = nil, destructive: Bool = false,
    action: @escaping () -> Void
  ) -> UIAction {
    UIAction(
      title: title,
      image: symbol.flatMap { UIImage(systemName: $0) },
      attributes: destructive ? UIAction.Attributes.destructive : UIAction.Attributes(),
      state: selected ? .on : .off
    ) { [weak self] _ in
      action()
      self?.scheduleRefresh()
    }
  }

  private func destinationMenu() -> UIMenu {
    let current = coordinator.effectiveProjectID ?? "__inbox__"
    let actions = w.destinationOptions(recent: coordinator.recentProjectIDs).map { option in
      menuAction(option.title, selected: option.id == current, symbol: option.systemImage) {
        [weak self] in
        guard let self else { return }
        self.coordinator.selectDestination(option.id == "__inbox__" ? nil : option.id, in: self.w)
      }
    }
    return UIMenu(children: actions)
  }

  private func scheduleMenu() -> UIMenu {
    let cal = Calendar.current
    var actions: [UIMenuElement] = []
    actions.append(
      menuAction(String(localized: "Today"), symbol: "sun.max") { [weak self] in
        self?.coordinator.setTaskDate(TaskDate(.now))
      })
    if let tomorrow = cal.date(byAdding: .day, value: 1, to: .now) {
      actions.append(
        menuAction(String(localized: "Tomorrow"), symbol: "sunrise") { [weak self] in
          self?.coordinator.setTaskDate(TaskDate(tomorrow))
        })
    }
    if let next = cal.date(byAdding: .day, value: 7, to: .now) {
      actions.append(
        menuAction(String(localized: "Next week"), symbol: "calendar") { [weak self] in
          self?.coordinator.setTaskDate(TaskDate(next))
        })
    }
    actions.append(
      UIAction(
        title: String(localized: "Choose date…"),
        image: UIImage(systemName: "calendar.badge.clock")
      ) { [weak self] _ in self?.presentDatePicker() })
    if coordinator.effectiveTaskDate != nil {
      actions.append(
        menuAction(
          String(localized: "Clear date"), symbol: "xmark", destructive: true
        ) { [weak self] in self?.coordinator.setTaskDate(nil) })
    }
    return UIMenu(children: actions)
  }

  private func statusMenu() -> UIMenu {
    let stages = availableStages()
    let defaultID = defaultStatusID(stages)
    let current = coordinator.effectiveStatusID ?? defaultID
    let actions = stages.map { stage in
      menuAction(stage.name, selected: stage.id == current, symbol: stage.symbol) { [weak self] in
        guard let self else { return }
        self.coordinator.setStatus(stage, defaultStageID: defaultID)
      }
    }
    return UIMenu(children: actions)
  }

  private func priorityMenu() -> UIMenu {
    let current = coordinator.effectivePriority ?? 0
    let actions: [TaskPriorityGlyph] = [.high, .medium, .low, .none]
    return UIMenu(children: actions.map { glyph in
      menuAction(glyph.title, selected: glyph.rawValue == current) { [weak self] in
        self?.coordinator.setPriority(glyph == .none ? nil : glyph.rawValue)
      }
    })
  }

  private func labelsMenu() -> UIMenu {
    let selected = Set(coordinator.effectiveTagIDs)
    let actions = w.catalog.labels().map { tag in
      menuAction(
        w.catalog.label(tag.id), selected: selected.contains(tag.id),
        symbol: tag.color == nil ? "tag" : "circle.fill"
      ) { [weak self] in
        self?.coordinator.toggleTag(tag.id)
      }
    }
    return UIMenu(children: actions)
  }

  private func recurrenceMenu() -> UIMenu {
    let current = coordinator.effectiveRecurrence
    let anchor = coordinator.effectiveTaskDate?.start ?? Date()
    let presets: [(String, String, Int)] = [
      (String(localized: "Every day"), "day", 1),
      (String(localized: "Every week"), "week", 1),
      (String(localized: "Every 2 weeks"), "week", 2),
      (String(localized: "Every month"), "month", 1),
      (String(localized: "Every year"), "year", 1),
    ]
    var actions: [UIMenuElement] = presets.map { title, unit, interval in
      menuAction(
        title, selected: current?.unit == unit && current?.interval == interval
      ) { [weak self] in
        guard let self else { return }
        var rule = RepeatRule(anchor: anchor, cursor: anchor)
        rule.unit = unit
        rule.interval = interval
        self.coordinator.setRecurrence(rule)
      }
    }
    if current != nil {
      actions.append(
        menuAction(
          String(localized: "Clear recurrence"), symbol: "xmark", destructive: true
        ) { [weak self] in self?.coordinator.setRecurrence(nil) })
    }
    return UIMenu(children: actions)
  }

  private func durationMenu() -> UIMenu {
    let selected = coordinator.effectiveDuration
    let presets = [10, 15, 25, 30, 45, 60, 90, 120]
    var actions: [UIMenuElement] = presets.map { minutes in
      let title: String =
        minutes == 90 ? String(localized: "1h 30m") : minutes >= 60
        ? String(localized: "\(minutes / 60)h") : String(localized: "\(minutes) min")
      return menuAction(title, selected: selected == minutes) { [weak self] in
        self?.coordinator.setDuration(minutes)
      }
    }
    if selected != nil {
      actions.append(
        menuAction(
          String(localized: "Clear estimate"), symbol: "xmark", destructive: true
        ) { [weak self] in self?.coordinator.setDuration(nil) })
    }
    return UIMenu(children: actions)
  }

  private func parentMenu() -> UIMenu {
    let projectID = coordinator.effectiveProjectID
    let selectedID = coordinator.effectiveParentID
    var actions: [UIMenuElement] = []
    if selectedID != nil {
      actions.append(
        menuAction(
          String(localized: "Clear parent task"), symbol: "xmark", destructive: true
        ) { [weak self] in self?.coordinator.setParent(nil) })
    }
    let open = w.items.filter {
      !$0.trashed && $0.completed == nil && $0.canceled == nil
        && (projectID == nil || $0.collectionID == projectID)
    }
    actions += open.prefix(80).map { task in
      menuAction(task.name, selected: task.id.uuidString == selectedID) { [weak self] in
        self?.coordinator.setParent(task)
      }
    }
    return UIMenu(children: actions)
  }

  private func reminderMenu() -> UIMenu {
    var actions: [UIMenuElement] = [
      UIAction(
        title: String(localized: "Choose date & time…"),
        image: UIImage(systemName: "calendar.badge.clock")
      ) { [weak self] _ in self?.presentReminderPicker() }
    ]
    if coordinator.effectiveReminder != nil {
      actions.append(
        menuAction(
          String(localized: "Clear reminder"), symbol: "xmark", destructive: true
        ) { [weak self] in self?.coordinator.setReminder(nil) })
    }
    return UIMenu(children: actions)
  }

  private func habitReminderMenu() -> UIMenu {
    var actions: [UIMenuElement] = []
    for minute in [480, 540, 660, 720, 1080, 1200] {
      let hour = minute / 60
      let min = minute % 60
      let date = Calendar.current.date(bySettingHour: hour, minute: min, second: 0, of: .now) ?? Date()
      let title = date.formatted(date: .omitted, time: .shortened)
      actions.append(
        menuAction(
          title, selected: coordinator.draft.habitReminder == minute
        ) { [weak self] in
          guard let self, self.coordinator.draft.habitGoal != nil else { return }
          self.coordinator.draft.habitReminder = minute
        })
    }
    actions.append(
      UIAction(title: String(localized: "Choose time…")) { [weak self] _ in
        self?.presentHabitReminderPicker()
      })
    if coordinator.draft.habitReminder != nil {
      actions.append(
        menuAction(
          String(localized: "No reminder"), symbol: "xmark", destructive: true
        ) { [weak self] in
          guard let self, self.coordinator.draft.habitGoal != nil else { return }
          self.coordinator.draft.habitReminder = nil
        })
    }
    return UIMenu(children: actions)
  }

  private func addMenu() -> UIMenu {
    var sections: [UIMenuElement] = []
    let stages = availableStages()
    if !stages.isEmpty {
      sections.append(UIMenu(title: String(localized: "Status"), children: statusMenu().children))
    }
    sections.append(UIMenu(title: String(localized: "Priority"), children: priorityMenu().children))
    sections.append(UIMenu(title: String(localized: "Labels"), children: labelsMenu().children))
    sections.append(UIMenu(title: String(localized: "Recurrence"), children: recurrenceMenu().children))
    sections.append(UIMenu(title: String(localized: "Estimate"), children: durationMenu().children))
    sections.append(UIMenu(title: String(localized: "Reminder"), children: reminderMenu().children))
    if !inline {
      sections.append(UIMenu(title: String(localized: "Parent task"), children: parentMenu().children))
    }
    var tail: [UIMenuElement] = []
    if !showSubtasks, canAddDraftChild() {
      tail.append(
        UIAction(title: String(localized: "Subtasks"), image: UIImage(systemName: "checklist")) {
          [weak self] _ in
          guard let self else { return }
          self.showSubtasks = true
          self.lastSignature = nil
          self.scheduleRefresh()
          DispatchQueue.main.async { [weak self] in self?.pendingSubtaskField?.becomeFirstResponder() }
        })
    }
    if coordinator.hasUnsavedInput {
      tail.append(
        UIAction(
          title: String(localized: "Discard draft"), image: UIImage(systemName: "trash"),
          attributes: .destructive
        ) { [weak self] _ in
          guard let self else { return }
          self.coordinator.requestDiscard()
          self.schedulePresentationUpdate()
        })
    }
    if !tail.isEmpty { sections.append(UIMenu(options: .displayInline, children: tail)) }
    return UIMenu(children: sections)
  }

  private func availableStages() -> [Stage] {
    ((w.catalog.effectiveWorkflowStages(for: coordinator.effectiveProjectID) ?? [])
      .filter { $0.category != "done" && $0.category != "canceled" })
  }

  private func defaultStatusID(_ stages: [Stage]) -> String {
    stages.first(where: { $0.category == "ready" })?.id ?? stages.first?.id ?? "ready"
  }

  private func assignedTags() -> [CollectionRecord] {
    let byID = Dictionary(uniqueKeysWithValues: w.catalog.labels().map { ($0.id, $0) })
    return coordinator.effectiveTagIDs.compactMap { byID[$0] }
  }

  private func refreshProperties() {
    var items: [UIView] = []
    if coordinator.draft.habitGoal != nil {
      items = habitFlowItems()
    } else {
      items = taskFlowItems()
    }
    flowView.setItems(items)
    flowView.invalidateSizes()
    flowView.setNeedsLayout()
  }

  private func taskFlowItems() -> [UIView] {
    let c = coordinator
    var items: [UIView] = []
    let project = c.effectiveProjectID.flatMap(w.catalog.activeGroup)
    let destinationLabel = project?.name ?? String(localized: "Inbox")
    items.append(
      chipButton(
        title: destinationLabel,
        symbol: project?.listIconName ?? "tray",
        symbolTint: project?.listTintColor ?? HaruColors.textSecondary,
        titleColor: project != nil ? HaruColors.textPrimary : HaruColors.textSecondary,
        background: project != nil ? Kind.tasks.tint.withAlphaComponent(0.10) : HaruColors.primaryTone(opacity: 0.045),
        accessibility: String(localized: "Destination: \(destinationLabel)"),
        menu: destinationMenu()))

    if attachmentsControl == nil {
      attachmentsControl = DraftPaperclip(w: w, editor: editor)
    }
    if let attachmentsControl {
      items.append(attachmentsControl)
    }

    let planned = c.effectiveTaskDate
    let plannedLabel = planned?.label
    items.append(
      chipButton(
        title: plannedLabel ?? "",
        symbol: "calendar",
        symbolTint: planned != nil ? Kind.tasks.tint : HaruColors.textSecondary,
        titleColor: planned != nil ? Kind.tasks.tint : HaruColors.textSecondary,
        background: planned != nil ? Kind.tasks.tint.withAlphaComponent(0.10) : nil,
        accessibility: plannedLabel.map { String(localized: "Scheduled \($0)") } ?? String(localized: "Schedule"),
        menu: scheduleMenu()))

    let stages = availableStages()
    if let stageID = c.effectiveStatusID, let stage = stages.first(where: { $0.id == stageID }) {
      items.append(
        chipButton(
          title: stage.name,
          symbol: stage.symbol,
          symbolTint: stage.tint,
          titleColor: stage.tint,
          background: stage.tint.withAlphaComponent(0.10),
          accessibility: String(localized: "Status: \(stage.name)"),
          menu: statusMenu()))
    }

    if let value = c.effectivePriority {
      let glyph = TaskPriorityGlyph(priority: value)
      let color: UIColor =
        value == 3 ? HaruColors.priorityHigh : value == 2 ? HaruColors.priorityMedium : HaruColors.priorityLow
      items.append(
        chipButton(
          title: glyph.title,
          symbol: "flag",
          symbolTint: color,
          titleColor: color,
          background: color.withAlphaComponent(0.10),
          accessibility: String(localized: "Priority: \(glyph.title)"),
          menu: priorityMenu()))
    }

    let tags = assignedTags()
    if !tags.isEmpty {
      let names = tags.prefix(2).map(\.name).joined(separator: ", ")
        + (tags.count > 2 ? " +\(tags.count - 2)" : "")
      items.append(
        chipButton(
          title: names,
          symbol: "tag",
          titleColor: HaruColors.textSecondary,
          background: HaruColors.primaryTone(opacity: 0.055),
          accessibility: String(localized: "Labels: \(tags.map(\.name).joined(separator: ", "))"),
          menu: labelsMenu()))
    }

    if let rule = c.effectiveRecurrence {
      let summary = formatRecurrence(rule)
      items.append(
        chipButton(
          title: summary,
          symbol: "repeat",
          titleColor: HaruColors.textSecondary,
          background: HaruColors.primaryTone(opacity: 0.055),
          accessibility: String(localized: "Recurrence: \(summary)"),
          menu: recurrenceMenu()))
    }

    if !inline, let parentID = c.effectiveParentID, let uuid = UUID(uuidString: parentID),
      let parent = w.item(uuid)
    {
      items.append(
        chipButton(
          title: parent.name,
          symbol: "arrow.turn.down.right",
          titleColor: HaruColors.textSecondary,
          background: HaruColors.primaryTone(opacity: 0.055),
          accessibility: String(localized: "Parent task: \(parent.name)"),
          menu: parentMenu()))
    }

    if let minutes = c.effectiveDuration {
      items.append(
        chipButton(
          title: "\(minutes)m",
          symbol: "clock",
          titleColor: HaruColors.textSecondary,
          background: HaruColors.primaryTone(opacity: 0.055),
          accessibility: String(localized: "Estimate: \(minutes) minutes"),
          menu: durationMenu()))
    }

    if let reminder = c.effectiveReminder {
      let label = formatSchedule(reminder, hasTime: true)
      items.append(
        chipButton(
          title: label,
          symbol: "bell.fill",
          titleColor: HaruColors.textSecondary,
          background: HaruColors.primaryTone(opacity: 0.055),
          accessibility: String(localized: "Reminder: \(label)"),
          menu: reminderMenu()))
    }

    items.append(
      chipButton(
        title: "",
        symbol: "plus",
        titleColor: HaruColors.textSecondary,
        accessibility: String(localized: "Add property"),
        menu: addMenu()))
    return items
  }

  private func habitFlowItems() -> [UIView] {
    let c = coordinator
    var items: [UIView] = []
    if habitGoalControl == nil {
      let goal = c.draft.habitGoal ?? HabitGoal()
      habitGoalControl = HabitGoalControl(
        goal: goal, creating: true,
        onChange: { [weak self] updated in
          guard let self, self.coordinator.draft.habitGoal != nil else { return }
          self.coordinator.draft.habitGoal = updated
        })
    }
    if let habitGoalControl, let goal = c.draft.habitGoal {
      habitGoalControl.update(goal)
      items.append(habitGoalControl)
    }
    if habitListControl == nil {
      habitListControl = HabitListControl(
        catalog: w.catalog, selection: c.draft.projectID.value
      ) { [weak self] id in
        guard let self else { return }
        self.coordinator.selectDestination(id, in: self.w)
      }
    }
    if let habitListControl {
      habitListControl.update(catalog: w.catalog, selection: c.draft.projectID.value)
      items.append(habitListControl)
    }
    let reminderTitle: String
    if let minute = c.draft.habitReminder {
      let date = Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: .now)
      reminderTitle = date?.formatted(date: .omitted, time: .shortened) ?? String(localized: "Reminder")
    } else {
      reminderTitle = String(localized: "Reminder")
    }
    items.append(
      chipButton(
        title: reminderTitle,
        symbol: "bell",
        titleColor: HaruColors.textSecondary,
        background: c.draft.habitReminder != nil ? HaruColors.primaryTone(opacity: 0.055) : nil,
        accessibility: String(localized: "Reminder"),
        menu: habitReminderMenu()))
    return items
  }

  // MARK: Pickers (iOS)

  private func presentDatePicker() {
    let controller = ComposerPhoneDateController(date: coordinator.effectiveTaskDate) { [weak self] value in
      guard let self else { return }
      self.coordinator.setTaskDate(value)
      self.scheduleRefresh()
    }
    present(controller, animated: !UIAccessibility.isReduceMotionEnabled)
  }

  private func presentReminderPicker() {
    let controller = ComposerPhoneReminderController(reminder: coordinator.effectiveReminder) { [weak self] date in
      guard let self else { return }
      self.coordinator.setReminder(date)
      self.scheduleRefresh()
    }
    present(controller, animated: !UIAccessibility.isReduceMotionEnabled)
  }

  private func presentHabitReminderPicker() {
    let minute = coordinator.draft.habitReminder ?? 540
    let date = Calendar.current.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: .now)
    let controller = ComposerPhoneReminderController(reminder: date) { [weak self] picked in
      guard let self, self.coordinator.draft.habitGoal != nil else { return }
      if let picked {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: picked)
        self.coordinator.draft.habitReminder = (comps.hour ?? 9) * 60 + (comps.minute ?? 0)
      } else {
        self.coordinator.draft.habitReminder = nil
      }
      self.scheduleRefresh()
    }
    present(controller, animated: !UIAccessibility.isReduceMotionEnabled)
  }

  // MARK: Actions

  private func save(_ more: Bool) {
    if coordinator.pendingDiscardPrompt != nil || coordinator.submitting || coordinator.isComposingIME {
      return
    }
    guard coordinator.submit(in: w, continueAdding: more) else {
      if coordinator.validationError == nil {
        coordinator.validationError = w.error ?? String(localized: "Check the task details.")
      }
      scheduleRefresh()
      return
    }
    if more {
      resetComposerContent()
    } else {
      schedulePresentationUpdate()
    }
  }

  private func cancelDraft() {
    coordinator.requestDismiss()
    schedulePresentationUpdate()
  }

  private func formatSchedule(_ date: Date, hasTime: Bool) -> String {
    let cal = Calendar.current
    let dayPart: String
    if cal.isDateInToday(date) {
      dayPart = String(localized: "Today")
    } else if cal.isDateInTomorrow(date) {
      dayPart = String(localized: "Tomorrow")
    } else if cal.isDate(date, equalTo: Date(), toGranularity: .year) {
      dayPart = date.formatted(.dateTime.month(.abbreviated).day())
    } else {
      dayPart = date.formatted(date: .abbreviated, time: .omitted)
    }
    if hasTime { return "\(dayPart), \(date.formatted(date: .omitted, time: .shortened))" }
    return dayPart
  }

  private func formatRecurrence(_ rule: RepeatRule) -> String {
    switch rule.unit {
    case "day":
      return rule.interval == 1 ? String(localized: "Daily") : String(localized: "Every \(rule.interval)d")
    case "week":
      return rule.interval == 1 ? String(localized: "Weekly") : String(localized: "Every \(rule.interval)w")
    case "month":
      return rule.interval == 1 ? String(localized: "Monthly") : String(localized: "Every \(rule.interval)mo")
    case "year":
      return rule.interval == 1 ? String(localized: "Yearly") : String(localized: "Every \(rule.interval)y")
    case "weekdays":
      return String(localized: "Weekdays")
    default:
      return String(localized: "Repeating")
    }
  }
}

#endif
#endif
