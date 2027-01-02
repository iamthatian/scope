import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension HaruSelectionOption {
  var tooltip: HaruTooltipContent {
    let detail = isEnabled ? subtitle : (disabledReason ?? String(localized: "Unavailable"))
    return HaruTooltipContent(title: detail == nil ? "" : title, description: detail)
  }
}

enum HaruSelectionTooltip {
  case labelAndValue
  case whenTruncated
}

enum HaruSelectionChevron: String {
  case upDown = "chevron.up.chevron.down"
  case down = "chevron.down"
}

#if os(macOS)
  // The popover may flip to either side. Test in screen coordinates so
  // the two menu windows can have different origins and backing scales.
  enum MenuCorridor {
    static func contains(_ point: CGPoint, from origin: CGPoint, toward rect: CGRect) -> Bool {
      guard !rect.isEmpty else { return false }
      let edge = origin.x < rect.minX ? rect.minX : rect.maxX
      guard origin.x < rect.minX || origin.x > rect.maxX else { return false }
      let progress = (point.x - origin.x) / (edge - origin.x)
      guard progress > 0, progress <= 1 else { return false }
      let y = point.y - origin.y
      return y >= (rect.minY - origin.y) * progress - 4
        && y <= (rect.maxY - origin.y) * progress + 4
    }
  }
#endif

#if os(macOS)
  /// Custom panel root used by transient selection lists to receive keyboard navigation.
  private final class HaruSelectionPanelView: NSView {
    var onKey: ((NSEvent) -> Bool)?
    var onEscape: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
      if onKey?(event) == true { return }
      super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
      onEscape?()
    }
  }

  /// Text tab with capsule geometry and hover tracking.
  private final class HaruSelectionTabButton: NSButton {
    var onHoverChanged: ((Bool) -> Void)?
    private var tracking: NSTrackingArea?

    override var intrinsicContentSize: NSSize {
      let base = super.intrinsicContentSize
      return NSSize(width: base.width + 20, height: max(24, base.height))
    }

    override func layout() {
      super.layout()
      layer?.cornerRadius = bounds.height / 2
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero,
        options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
        owner: self,
        userInfo: nil
      )
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
      super.mouseEntered(with: event)
      onHoverChanged?(true)
    }

    override func mouseExited(with event: NSEvent) {
      super.mouseExited(with: event)
      onHoverChanged?(false)
    }
  }
#else
  /// Text tab with capsule geometry.
  private final class HaruSelectionTabButton: UIButton {
    override func layoutSubviews() {
      super.layoutSubviews()
      layer.cornerRadius = bounds.height / 2
    }
  }
#endif

// MARK: - HaruSelectionTrigger

#if os(macOS)
  /// Native AppKit trigger button for single-select, date, color, and reference pickers.
  final class HaruSelectionTrigger: NSControl {
    var accessibilityTitle: String { didSet { refresh() } }
    var valueTitle: String { didSet { refresh() } }
    var isPlaceholder: Bool { didSet { refresh() } }
    var systemImage: String? { didSet { refresh() } }
    var taskPriorityGlyph: TaskPriorityGlyph? { didSet { refresh() } }
    var iconColor: NSColor? { didSet { refresh() } }
    var dotColor: NSColor? { didSet { refresh() } }
    var variant: HaruInputVariant { didSet { refresh() } }
    var scale: HaruControlScale { didSet { refresh() } }
    var isActive: Bool { didSet { refresh() } }
    var showChevron: Bool { didSet { refresh() } }
    var chevron: HaruSelectionChevron { didSet { refresh() } }
    var tooltipPolicy: HaruSelectionTooltip = .labelAndValue { didSet { updateTooltip() } }
    var accent: NSColor = HaruColors.accent { didSet { refresh() } }
    var onPress: (() -> Void)?

    override var isEnabled: Bool { didSet { refresh() } }

    private let stack = NSStackView()
    private let dotView = NSView()
    private let glyphView = NSImageView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let spacer = NSView()
    private let chevronView = NSImageView()
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private let expand: Bool
    private let tipID = UUID()

    init(
      accessibilityTitle: String,
      valueTitle: String,
      isPlaceholder: Bool = false,
      systemImage: String? = nil,
      taskPriorityGlyph: TaskPriorityGlyph? = nil,
      iconColor: NSColor? = nil,
      dotColor: NSColor? = nil,
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      isActive: Bool = false,
      showChevron: Bool = true,
      expand: Bool = false,
      tooltipPolicy: HaruSelectionTooltip = .labelAndValue,
      chevron: HaruSelectionChevron = .upDown,
      onPress: (() -> Void)? = nil
    ) {
      self.accessibilityTitle = accessibilityTitle
      self.valueTitle = valueTitle
      self.isPlaceholder = isPlaceholder
      self.systemImage = systemImage
      self.taskPriorityGlyph = taskPriorityGlyph
      self.iconColor = iconColor
      self.dotColor = dotColor
      self.variant = variant
      self.scale = scale
      self.isActive = isActive
      self.showChevron = showChevron
      self.expand = expand
      self.tooltipPolicy = tooltipPolicy
      self.chevron = chevron
      self.onPress = onPress
      super.init(frame: .zero)

      wantsLayer = true
      translatesAutoresizingMaskIntoConstraints = false
      setContentHuggingPriority(expand ? .init(1) : .defaultHigh, for: .horizontal)

      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.spacing = HaruMetrics.iconTextSpacing
      stack.translatesAutoresizingMaskIntoConstraints = false

      dotView.wantsLayer = true
      dotView.layer?.cornerRadius = 3.5
      dotView.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        dotView.widthAnchor.constraint(equalToConstant: 7),
        dotView.heightAnchor.constraint(equalToConstant: 7),
      ])

      glyphView.imageScaling = .scaleProportionallyUpOrDown
      glyphView.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        glyphView.widthAnchor.constraint(equalToConstant: 12),
        glyphView.heightAnchor.constraint(equalToConstant: 12),
      ])

      iconView.symbolConfiguration = .init(pointSize: HaruMetrics.iconSize, weight: .medium)
      titleLabel.lineBreakMode = .byTruncatingTail
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      chevronView.symbolConfiguration = .init(pointSize: HaruMetrics.smallIconSize - 1, weight: .medium)

      stack.addArrangedSubview(dotView)
      stack.addArrangedSubview(glyphView)
      stack.addArrangedSubview(iconView)
      stack.addArrangedSubview(titleLabel)
      if expand { stack.addArrangedSubview(spacer) }
      stack.addArrangedSubview(chevronView)

      addSubview(stack)
      let padH: CGFloat = variant == .inline ? 7 : HaruMetrics.inputHorizontalPadding
      NSLayoutConstraint.activate([
        heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padH),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padH),
        stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize {
      let fitted = stack.fittingSize
      let padH: CGFloat = variant == .inline ? 7 : HaruMetrics.inputHorizontalPadding
      return NSSize(
        width: ceil(fitted.width) + padH * 2,
        height: max(scale.minHeight, ceil(fitted.height)))
    }

    override func mouseDown(with event: NSEvent) {
      guard isEnabled else { return }
      onPress?()
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero,
        options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
        owner: self,
        userInfo: nil
      )
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
      isHovered = true
      refresh()
      updateTooltip()
    }

    override func mouseExited(with event: NSEvent) {
      isHovered = false
      refresh()
      haruExitTooltip(id: tipID)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refresh()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if window != nil, newWindow == nil {
        isHovered = false
        haruInvalidateTooltip(id: tipID)
      }
      super.viewWillMove(toWindow: newWindow)
    }

    private var tooltipContent: HaruTooltipContent? {
      switch tooltipPolicy {
      case .labelAndValue:
        return HaruTooltipContent(
          title: accessibilityTitle,
          description: valueTitle.isEmpty ? nil : valueTitle
        )
      case .whenTruncated:
        guard isTitleTruncated else { return nil }
        return HaruTooltipContent(title: valueTitle)
      }
    }

    private var isTitleTruncated: Bool {
      guard titleLabel.bounds.width > 1 else { return false }
      let measured = (valueTitle as NSString).size(withAttributes: [.font: scale.font]).width
      return measured > titleLabel.bounds.width + 1
    }

    private func updateTooltip() {
      guard isHovered, let content = tooltipContent, !content.isEmpty else {
        haruExitTooltip(id: tipID)
        return
      }
      _ = haruRequestTooltip(id: tipID, content: content, in: bounds)
    }

    private func refresh() {
      if let taskPriorityGlyph {
        dotView.isHidden = true
        iconView.isHidden = true
        glyphView.isHidden = false
        glyphView.image = TaskGlyphImages.priority(taskPriorityGlyph, size: 12)
      } else if let dotColor {
        dotView.isHidden = false
        glyphView.isHidden = true
        iconView.isHidden = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
          dotView.layer?.backgroundColor = dotColor.cgColor
        }
      } else if let systemImage {
        dotView.isHidden = true
        glyphView.isHidden = true
        iconView.isHidden = false
        iconView.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
        iconView.contentTintColor = iconColor ?? (isPlaceholder ? HaruColors.textTertiary : accent)
      } else {
        dotView.isHidden = true
        glyphView.isHidden = true
        iconView.isHidden = true
      }

      titleLabel.stringValue = valueTitle
      titleLabel.font = scale.font
      titleLabel.textColor = isPlaceholder ? HaruColors.textTertiary : HaruColors.textPrimary

      chevronView.isHidden = !showChevron
      chevronView.image = NSImage(systemSymbolName: chevron.rawValue, accessibilityDescription: nil)
      chevronView.contentTintColor = HaruColors.textTertiary
      chevronView.alphaValue = (variant == .inline && !isHovered && !isActive) ? 0.55 : 1.0

      HaruInputChrome.apply(
        to: self,
        variant: variant,
        isEnabled: isEnabled,
        isHovered: isHovered,
        isSelected: isActive,
        accent: accent
      )

      setAccessibilityElement(true)
      setAccessibilityRole(.popUpButton)
      setAccessibilityLabel(accessibilityTitle)
      setAccessibilityValue(valueTitle)
      if isHovered { updateTooltip() } else { haruExitTooltip(id: tipID) }
      invalidateIntrinsicContentSize()
      superview?.needsLayout = true
    }
  }
#else
  /// Native UIKit trigger control for single-select, date, color, and reference pickers.
  final class HaruSelectionTrigger: UIControl {
    var accessibilityTitle: String { didSet { refresh() } }
    var valueTitle: String { didSet { refresh() } }
    var isPlaceholder: Bool { didSet { refresh() } }
    var systemImage: String? { didSet { refresh() } }
    var taskPriorityGlyph: TaskPriorityGlyph? { didSet { refresh() } }
    var iconColor: UIColor? { didSet { refresh() } }
    var dotColor: UIColor? { didSet { refresh() } }
    var variant: HaruInputVariant { didSet { refresh() } }
    var scale: HaruControlScale { didSet { refresh() } }
    var isActive: Bool { didSet { refresh() } }
    var showChevron: Bool { didSet { refresh() } }
    var chevron: HaruSelectionChevron { didSet { refresh() } }
    var tooltipPolicy: HaruSelectionTooltip = .labelAndValue { didSet { updateTooltip() } }
    var accent: UIColor = HaruColors.accent { didSet { refresh() } }
    var onPress: (() -> Void)?

    override var isEnabled: Bool { didSet { refresh() } }

    private let stack = UIStackView()
    private let dotView = UIView()
    private let glyphView = UIImageView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let spacer = UIView()
    private let chevronView = UIImageView()

    init(
      accessibilityTitle: String,
      valueTitle: String,
      isPlaceholder: Bool = false,
      systemImage: String? = nil,
      taskPriorityGlyph: TaskPriorityGlyph? = nil,
      iconColor: UIColor? = nil,
      dotColor: UIColor? = nil,
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      isActive: Bool = false,
      showChevron: Bool = true,
      expand: Bool = false,
      tooltipPolicy: HaruSelectionTooltip = .labelAndValue,
      chevron: HaruSelectionChevron = .upDown,
      onPress: (() -> Void)? = nil
    ) {
      self.accessibilityTitle = accessibilityTitle
      self.valueTitle = valueTitle
      self.isPlaceholder = isPlaceholder
      self.systemImage = systemImage
      self.taskPriorityGlyph = taskPriorityGlyph
      self.iconColor = iconColor
      self.dotColor = dotColor
      self.variant = variant
      self.scale = scale
      self.isActive = isActive
      self.showChevron = showChevron
      self.tooltipPolicy = tooltipPolicy
      self.chevron = chevron
      self.onPress = onPress
      super.init(frame: .zero)

      translatesAutoresizingMaskIntoConstraints = false
      setContentHuggingPriority(expand ? .init(1) : .defaultHigh, for: .horizontal)
      stack.axis = .horizontal
      stack.alignment = .center
      stack.spacing = HaruMetrics.iconTextSpacing
      stack.isUserInteractionEnabled = false
      stack.translatesAutoresizingMaskIntoConstraints = false

      dotView.layer.cornerRadius = 3.5
      dotView.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        dotView.widthAnchor.constraint(equalToConstant: 7),
        dotView.heightAnchor.constraint(equalToConstant: 7),
      ])

      glyphView.contentMode = .scaleAspectFit
      glyphView.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        glyphView.widthAnchor.constraint(equalToConstant: 12),
        glyphView.heightAnchor.constraint(equalToConstant: 12),
      ])

      iconView.contentMode = .scaleAspectFit
      titleLabel.numberOfLines = 1
      titleLabel.lineBreakMode = .byTruncatingTail
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      chevronView.contentMode = .scaleAspectFit

      stack.addArrangedSubview(dotView)
      stack.addArrangedSubview(glyphView)
      stack.addArrangedSubview(iconView)
      stack.addArrangedSubview(titleLabel)
      if expand { stack.addArrangedSubview(spacer) }
      stack.addArrangedSubview(chevronView)

      addSubview(stack)
      let padH: CGFloat = variant == .inline ? 7 : HaruMetrics.inputHorizontalPadding
      NSLayoutConstraint.activate([
        heightAnchor.constraint(greaterThanOrEqualToConstant: scale.minHeight),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: padH),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -padH),
        stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])

      addAction(UIAction { [weak self] _ in self?.onPress?() }, for: .touchUpInside)
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
      super.layoutSubviews()
      updateTooltip()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      refresh()
    }

    private var tooltipContent: HaruTooltipContent? {
      switch tooltipPolicy {
      case .labelAndValue:
        return HaruTooltipContent(
          title: accessibilityTitle,
          description: valueTitle.isEmpty ? nil : valueTitle
        )
      case .whenTruncated:
        guard titleLabel.bounds.width > 1 else { return nil }
        let measured = titleLabel.sizeThatFits(
          CGSize(width: CGFloat.greatestFiniteMagnitude, height: titleLabel.bounds.height)
        ).width
        guard measured > titleLabel.bounds.width + 1 else { return nil }
        return HaruTooltipContent(title: valueTitle)
      }
    }

    private func updateTooltip() {
      setHaruTooltip(tooltipContent)
    }

    private func refresh() {
      if let taskPriorityGlyph {
        dotView.isHidden = true
        iconView.isHidden = true
        glyphView.isHidden = false
        glyphView.image = taskPriorityGlyph.image(size: 12)
        glyphView.tintColor = taskPriorityGlyph.color
      } else if let dotColor {
        dotView.isHidden = false
        glyphView.isHidden = true
        iconView.isHidden = true
        dotView.backgroundColor = dotColor
      } else if let systemImage {
        dotView.isHidden = true
        glyphView.isHidden = true
        iconView.isHidden = false
        let config = UIImage.SymbolConfiguration(pointSize: HaruMetrics.iconSize, weight: .medium)
        iconView.image = UIImage(systemName: systemImage, withConfiguration: config)
        iconView.tintColor = iconColor ?? (isPlaceholder ? HaruColors.textTertiary : accent)
      } else {
        dotView.isHidden = true
        glyphView.isHidden = true
        iconView.isHidden = true
      }

      titleLabel.text = valueTitle
      titleLabel.font = scale.font
      titleLabel.textColor = isPlaceholder ? HaruColors.textTertiary : HaruColors.textPrimary

      chevronView.isHidden = !showChevron
      let chevronConfig = UIImage.SymbolConfiguration(pointSize: HaruMetrics.smallIconSize - 1, weight: .medium)
      chevronView.image = UIImage(systemName: chevron.rawValue, withConfiguration: chevronConfig)
      chevronView.tintColor = HaruColors.textTertiary
      chevronView.alpha = (variant == .inline && !isActive) ? 0.55 : 1.0

      HaruInputChrome.apply(
        to: self,
        variant: variant,
        isEnabled: isEnabled,
        isSelected: isActive,
        accent: accent
      )

      isAccessibilityElement = true
      accessibilityTraits = .button
      accessibilityLabel = accessibilityTitle
      accessibilityValue = valueTitle
      updateTooltip()
    }
  }
#endif

// MARK: - HaruSelectionRow

#if os(macOS)
  /// Native AppKit option row with trailing checkmark and optional hierarchy disclosure.
  final class HaruSelectionRow<ID: Hashable>: NSView {
    let option: HaruSelectionOption<ID>
    var isSelected: Bool { didSet { refresh() } }
    var isHighlighted: Bool { didSet { refresh() } }
    var onSelect: () -> Void
    var onHoverChanged: ((Bool) -> Void)?

    private let accent: NSColor
    private let titleLabel: NSTextField
    private let detailLabel: NSTextField?
    private let checkView: NSImageView
    private let checkImage: NSImage?
    private let selectButton = NSButton()
    private var disclosureButton: NSButton?
    private var tracking: NSTrackingArea?
    private let tipID = UUID()

    init(
      option: HaruSelectionOption<ID>,
      isSelected: Bool,
      isHighlighted: Bool,
      hierarchyDepth: Int = 0,
      hasChildren: Bool = false,
      isExpanded: Bool = true,
      reservesDisclosure: Bool = false,
      accent: NSColor = HaruColors.accent,
      onDisclosure: (() -> Void)? = nil,
      onSelect: @escaping () -> Void,
      onHoverChanged: ((Bool) -> Void)? = nil
    ) {
      self.option = option
      self.isSelected = isSelected
      self.isHighlighted = isHighlighted
      self.accent = accent
      self.onSelect = onSelect
      self.onHoverChanged = onHoverChanged
      self.titleLabel = NSTextField(labelWithString: option.title)
      let detailText = option.isEnabled ? option.subtitle : (option.disabledReason ?? option.subtitle)
      self.detailLabel = detailText.flatMap { $0.isEmpty ? nil : NSTextField(labelWithString: $0) }
      self.checkImage = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: HaruMetrics.Menu.accessorySize, weight: .semibold))
      self.checkView = NSImageView()
      super.init(frame: .zero)

      wantsLayer = true
      translatesAutoresizingMaskIntoConstraints = false
      setAccessibilityElement(false)

      let container = NSStackView()
      container.orientation = .horizontal
      container.alignment = .centerY
      container.spacing = HaruMetrics.Menu.iconTextSpacing
      container.translatesAutoresizingMaskIntoConstraints = false

      if let priority = option.taskPriorityGlyph {
        let img = NSImageView(image: TaskGlyphImages.priority(priority, size: HaruMetrics.Menu.iconSize))
        img.imageScaling = .scaleProportionallyUpOrDown
        img.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          img.widthAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
          img.heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
        ])
        container.addArrangedSubview(img)
      } else if let symbol = option.systemImage {
        let img = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        img.symbolConfiguration = .init(pointSize: HaruMetrics.Menu.iconSize, weight: .medium)
        img.contentTintColor = option.color ?? HaruColors.textSecondary
        img.imageScaling = .scaleProportionallyUpOrDown
        img.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          img.widthAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
          img.heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
        ])
        container.addArrangedSubview(img)
      } else if let color = option.color {
        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4.5
        dot.layer?.backgroundColor = color.cgColor
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          dot.widthAnchor.constraint(equalToConstant: 9),
          dot.heightAnchor.constraint(equalToConstant: 9),
        ])
        container.addArrangedSubview(dot)
      }

      titleLabel.lineBreakMode = .byTruncatingTail
      titleLabel.maximumNumberOfLines = 1
      titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      container.addArrangedSubview(titleLabel)

      if let detailLabel {
        detailLabel.font = .systemFont(ofSize: HaruMetrics.Menu.textSize)
        detailLabel.textColor = HaruColors.textTertiary
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        container.addArrangedSubview(detailLabel)
      }

      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      container.addArrangedSubview(spacer)

      checkView.imageScaling = .scaleProportionallyUpOrDown
      checkView.contentTintColor = accent
      checkView.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        checkView.widthAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
        checkView.heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
      ])
      container.addArrangedSubview(checkView)

      addSubview(container)

      let indent = CGFloat(hierarchyDepth) * HaruMetrics.Menu.hierarchyIndent
      let showsDisclosure = hasChildren && onDisclosure != nil
      let disclosureSlot = (showsDisclosure || reservesDisclosure) ? HaruMetrics.Menu.iconSize + 2 : 0

      if showsDisclosure, let onDisclosure {
        let button = NSButton(title: "", target: self, action: #selector(handleDisclosure))
        button.isBordered = false
        button.wantsLayer = true
        button.focusRingType = .none
        button.image = NSImage(
          systemSymbolName: isExpanded ? "chevron.down" : "chevron.right",
          accessibilityDescription: nil
        )?.withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        button.contentTintColor = HaruColors.textTertiary
        button.translatesAutoresizingMaskIntoConstraints = false
        button.setAccessibilityLabel(
          isExpanded
            ? String(localized: "Collapse \(option.title)")
            : String(localized: "Expand \(option.title)")
        )
        button.isEnabled = option.isEnabled
        self.onDisclosure = onDisclosure
        self.disclosureButton = button
      }

      selectButton.title = ""
      selectButton.image = nil
      selectButton.isBordered = false
      selectButton.focusRingType = .none
      selectButton.target = self
      selectButton.action = #selector(handleSelect)
      selectButton.isEnabled = option.isEnabled
      selectButton.translatesAutoresizingMaskIntoConstraints = false
      addSubview(selectButton)

      if let disclosureButton {
        addSubview(disclosureButton)
      }

      var constraints = [
        heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.rowHeight),
        container.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: HaruMetrics.Menu.rowInset + indent + disclosureSlot),
        container.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -HaruMetrics.Menu.rowInset),
        container.centerYAnchor.constraint(equalTo: centerYAnchor),
        selectButton.leadingAnchor.constraint(equalTo: leadingAnchor),
        selectButton.trailingAnchor.constraint(equalTo: trailingAnchor),
        selectButton.topAnchor.constraint(equalTo: topAnchor),
        selectButton.bottomAnchor.constraint(equalTo: bottomAnchor),
      ]
      if let disclosureButton {
        constraints += [
          disclosureButton.leadingAnchor.constraint(
            equalTo: leadingAnchor, constant: HaruMetrics.Menu.rowInset + indent),
          disclosureButton.widthAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
          disclosureButton.topAnchor.constraint(equalTo: topAnchor),
          disclosureButton.bottomAnchor.constraint(equalTo: bottomAnchor),
        ]
      }
      NSLayoutConstraint.activate(constraints)
      refresh()
    }

    private var onDisclosure: (() -> Void)?

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleSelect() {
      guard option.isEnabled else { return }
      onSelect()
    }

    @objc private func handleDisclosure() {
      onDisclosure?()
    }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero,
        options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
        owner: self,
        userInfo: nil
      )
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
      onHoverChanged?(true)
      requestTooltip()
    }

    override func mouseExited(with event: NSEvent) {
      onHoverChanged?(false)
      haruExitTooltip(id: tipID)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refresh()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if window != nil, newWindow == nil {
        haruInvalidateTooltip(id: tipID)
      }
      super.viewWillMove(toWindow: newWindow)
    }

    private func requestTooltip() {
      let content = option.tooltip
      guard !content.isEmpty else { return }
      _ = haruRequestTooltip(id: tipID, content: content, in: bounds)
    }

    private func refresh() {
      let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      titleLabel.font = .systemFont(ofSize: HaruMetrics.Menu.textSize, weight: isSelected ? .medium : .regular)
      titleLabel.textColor = option.isEnabled ? HaruColors.textPrimary : HaruColors.textTertiary
      detailLabel?.textColor = HaruColors.textTertiary
      checkView.image = isSelected ? checkImage : nil
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = (isHighlighted && option.isEnabled) ? HaruColors.surfaceHover.cgColor : NSColor.clear.cgColor
        layer?.borderColor = (isHighlighted && option.isEnabled && contrast) ? HaruColors.borderStrong.cgColor : NSColor.clear.cgColor
      }
      layer?.cornerRadius = HaruMetrics.Menu.rowRadius
      layer?.borderWidth = (isHighlighted && option.isEnabled && contrast) ? 1 : 0
      selectButton.setAccessibilityLabel(option.title)
      let detail = option.isEnabled ? option.subtitle : (option.disabledReason ?? option.subtitle)
      selectButton.setAccessibilityValue(isSelected ? String(localized: "Selected") : (detail ?? ""))
      selectButton.setAccessibilitySelected(isSelected)
      selectButton.setAccessibilityHelp(
        option.isEnabled ? "" : (option.disabledReason ?? String(localized: "Unavailable"))
      )
    }
  }
#else
  /// Native UIKit option row with trailing checkmark and optional hierarchy disclosure.
  final class HaruSelectionRow<ID: Hashable>: UIControl {
    let option: HaruSelectionOption<ID>
    var isSelectedRow: Bool { didSet { refresh() } }
    override var isHighlighted: Bool { didSet { refresh() } }
    var onSelect: () -> Void

    private let accent: UIColor
    private let titleLabel = UILabel()
    private let detailLabel: UILabel?
    private let checkView = UIImageView()
    private let checkImage: UIImage?
    private let selectButton = UIButton(type: .custom)
    private var disclosureButton: UIButton?
    private var onDisclosure: (() -> Void)?

    init(
      option: HaruSelectionOption<ID>,
      isSelected: Bool,
      isHighlighted: Bool = false,
      hierarchyDepth: Int = 0,
      hasChildren: Bool = false,
      isExpanded: Bool = true,
      reservesDisclosure: Bool = false,
      accent: UIColor = HaruColors.accent,
      onDisclosure: (() -> Void)? = nil,
      onSelect: @escaping () -> Void
    ) {
      self.option = option
      self.isSelectedRow = isSelected
      self.accent = accent
      self.onSelect = onSelect
      let detailText = option.isEnabled ? option.subtitle : (option.disabledReason ?? option.subtitle)
      let detail = detailText.flatMap { $0.isEmpty ? nil : $0 }
      self.detailLabel = detail.map { _ in UILabel() }
      self.checkImage = UIImage(
        systemName: "checkmark",
        withConfiguration: UIImage.SymbolConfiguration(
          pointSize: HaruMetrics.Menu.accessorySize, weight: .semibold))
      super.init(frame: .zero)
      self.isHighlighted = isHighlighted

      translatesAutoresizingMaskIntoConstraints = false
      isAccessibilityElement = false
      layer.cornerRadius = HaruMetrics.Menu.rowRadius
      layer.cornerCurve = .continuous

      let stack = UIStackView()
      stack.axis = .horizontal
      stack.alignment = .center
      stack.spacing = HaruMetrics.Menu.iconTextSpacing
      stack.isUserInteractionEnabled = false
      stack.translatesAutoresizingMaskIntoConstraints = false

      if let priority = option.taskPriorityGlyph {
        let img = UIImageView(image: priority.image(size: HaruMetrics.Menu.iconSize))
        img.tintColor = priority.color
        img.contentMode = .scaleAspectFit
        img.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          img.widthAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
          img.heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
        ])
        stack.addArrangedSubview(img)
      } else if let symbol = option.systemImage {
        let config = UIImage.SymbolConfiguration(pointSize: HaruMetrics.Menu.iconSize, weight: .medium)
        let img = UIImageView(image: UIImage(systemName: symbol, withConfiguration: config))
        img.tintColor = option.color ?? HaruColors.textSecondary
        img.contentMode = .scaleAspectFit
        img.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          img.widthAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
          img.heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
        ])
        stack.addArrangedSubview(img)
      } else if let color = option.color {
        let dot = UIView()
        dot.backgroundColor = color
        dot.layer.cornerRadius = 4.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
          dot.widthAnchor.constraint(equalToConstant: 9),
          dot.heightAnchor.constraint(equalToConstant: 9),
        ])
        stack.addArrangedSubview(dot)
      }

      titleLabel.text = option.title
      titleLabel.numberOfLines = 1
      titleLabel.lineBreakMode = .byTruncatingTail
      titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      stack.addArrangedSubview(titleLabel)

      if let detailLabel, let detail {
        detailLabel.text = detail
        detailLabel.font = .systemFont(ofSize: HaruMetrics.Menu.textSize)
        detailLabel.textColor = HaruColors.textTertiary
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(detailLabel)
      }

      let spacer = UIView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      stack.addArrangedSubview(spacer)

      checkView.contentMode = .scaleAspectFit
      checkView.tintColor = accent
      checkView.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        checkView.widthAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
        checkView.heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
      ])
      stack.addArrangedSubview(checkView)

      addSubview(stack)

      let indent = CGFloat(hierarchyDepth) * HaruMetrics.Menu.hierarchyIndent
      let showsDisclosure = hasChildren && onDisclosure != nil
      let disclosureSlot = (showsDisclosure || reservesDisclosure) ? HaruMetrics.Menu.iconSize + 2 : 0

      if showsDisclosure, let onDisclosure {
        let button = UIButton(type: .custom)
        let chevron = UIImage(
          systemName: isExpanded ? "chevron.down" : "chevron.right",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .semibold))
        button.setImage(chevron, for: .normal)
        button.tintColor = HaruColors.textTertiary
        button.translatesAutoresizingMaskIntoConstraints = false
        button.accessibilityLabel = isExpanded
          ? String(localized: "Collapse \(option.title)")
          : String(localized: "Expand \(option.title)")
        button.isEnabled = option.isEnabled
        button.addTarget(self, action: #selector(handleDisclosure), for: .touchUpInside)
        self.onDisclosure = onDisclosure
        self.disclosureButton = button
      }

      selectButton.backgroundColor = .clear
      selectButton.addTarget(self, action: #selector(handleSelect), for: .touchUpInside)
      selectButton.isEnabled = option.isEnabled
      selectButton.translatesAutoresizingMaskIntoConstraints = false
      addSubview(selectButton)
      if let disclosureButton {
        addSubview(disclosureButton)
      }

      var constraints = [
        heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.rowHeight),
        stack.leadingAnchor.constraint(
          equalTo: leadingAnchor, constant: indent + disclosureWidth + HaruMetrics.Menu.rowInset),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -HaruMetrics.Menu.rowInset),
        stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        selectButton.leadingAnchor.constraint(equalTo: leadingAnchor),
        selectButton.trailingAnchor.constraint(equalTo: trailingAnchor),
        selectButton.topAnchor.constraint(equalTo: topAnchor),
        selectButton.bottomAnchor.constraint(equalTo: bottomAnchor),
      ]
      if let disclosureButton {
        constraints += [
          disclosureButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: indent),
          disclosureButton.widthAnchor.constraint(equalToConstant: HaruMetrics.Menu.iconSize),
          disclosureButton.topAnchor.constraint(equalTo: topAnchor),
          disclosureButton.bottomAnchor.constraint(equalTo: bottomAnchor),
        ]
      }
      NSLayoutConstraint.activate(constraints)
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handleSelect() {
      guard option.isEnabled else { return }
      onSelect()
    }

    @objc private func handleDisclosure() {
      onDisclosure?()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      refresh()
    }

    private func refresh() {
      let contrast = traitCollection.accessibilityContrast == .high
      titleLabel.font = .systemFont(ofSize: HaruMetrics.Menu.textSize, weight: isSelectedRow ? .medium : .regular)
      titleLabel.textColor = option.isEnabled ? HaruColors.textPrimary : HaruColors.textTertiary
      detailLabel?.textColor = HaruColors.textTertiary
      checkView.tintColor = accent
      checkView.image = isSelectedRow ? checkImage : nil
      backgroundColor = (isHighlighted && option.isEnabled) ? HaruColors.surfaceHover : .clear
      layer.borderColor = (isHighlighted && option.isEnabled && contrast)
        ? HaruColors.borderStrong.cgColor : UIColor.clear.cgColor
      layer.borderWidth = (isHighlighted && option.isEnabled && contrast) ? 1 : 0
      layer.cornerRadius = HaruMetrics.Menu.rowRadius
      let detail = option.isEnabled ? option.subtitle : (option.disabledReason ?? option.subtitle)
      selectButton.accessibilityLabel = option.title
      selectButton.accessibilityValue = isSelectedRow ? String(localized: "Selected") : (detail ?? "")
      selectButton.accessibilityTraits = isSelectedRow ? [.button, .selected] : [.button]
      selectButton.accessibilityHint = option.isEnabled
        ? nil
        : (option.disabledReason ?? String(localized: "Unavailable"))
      setHaruTooltip(option.tooltip)
    }
  }
#endif

// MARK: - HaruSelect

#if os(macOS)
  /// Native AppKit single-value property selector presenting a consistent option list in a popover.
  final class HaruSelect<ID: Hashable>: NSView, NSPopoverDelegate {
    var selection: ID? { didSet { refreshTrigger() } }
    var options: [HaruSelectionOption<ID>] { didSet { refreshTrigger() } }
    var onSelect: (ID) -> Void

    private let label: String
    private let placeholder: String
    private let searchable: Bool
    private let popoverWidth: CGFloat?
    private let tooltipPolicy: HaruSelectionTooltip
    private let trigger: HaruSelectionTrigger
    private var popover: NSPopover?

    init(
      label: String,
      selection: ID?,
      options: [HaruSelectionOption<ID>],
      placeholder: String = "Select…",
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      searchable: Bool = false,
      popoverWidth: CGFloat? = nil,
      expand: Bool = false,
      tooltipPolicy: HaruSelectionTooltip = .labelAndValue,
      chevron: HaruSelectionChevron = .upDown,
      onSelect: @escaping (ID) -> Void
    ) {
      self.label = label
      self.selection = selection
      self.options = options
      self.placeholder = placeholder
      self.searchable = searchable
      self.popoverWidth = popoverWidth
      self.tooltipPolicy = tooltipPolicy
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        variant: variant,
        scale: scale,
        expand: expand,
        tooltipPolicy: tooltipPolicy,
        chevron: chevron
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.togglePopover() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshTrigger() {
      let chosen = selection.flatMap { id in options.first { $0.id == id } }
      trigger.valueTitle = chosen?.title ?? placeholder
      trigger.isPlaceholder = chosen == nil
      trigger.systemImage = chosen?.systemImage
      trigger.taskPriorityGlyph = chosen?.taskPriorityGlyph
      trigger.iconColor = chosen?.color
      trigger.dotColor = (chosen?.systemImage == nil && chosen?.taskPriorityGlyph == nil) ? chosen?.color : nil
      trigger.isActive = popover?.isShown ?? false
      invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize { trigger.intrinsicContentSize }

    func popoverDidClose(_ notification: Notification) {
      guard let closed = notification.object as? NSPopover, closed === popover else { return }
      popover?.delegate = nil
      popover = nil
      refreshTrigger()
    }

    private func closePopover() {
      let current = popover
      popover = nil
      current?.delegate = nil
      current?.close()
      refreshTrigger()
    }

    private func selectAndClose(_ id: ID) {
      closePopover()
      selection = id
      refreshTrigger()
      onSelect(id)
    }

    private func togglePopover() {
      if let popover, popover.isShown {
        closePopover()
        return
      }
      popover?.delegate = nil
      popover?.close()
      popover = nil
      let vc = NSViewController()
      let (content, searchField) = makePopoverList(controller: vc)
      vc.view = content
      let pop = NSPopover()
      pop.behavior = .transient
      pop.delegate = self
      pop.contentViewController = vc
      let size = vc.preferredContentSize
      if size.width > 0, size.height > 0 { pop.contentSize = size }
      pop.show(relativeTo: trigger.bounds, of: trigger, preferredEdge: .maxY)
      popover = pop
      refreshTrigger()
      DispatchQueue.main.async { [weak self, weak content] in
        guard let self, let content, self.popover?.isShown == true else { return }
        if let searchField { searchField.focus() }
        else { content.window?.makeFirstResponder(content) }
      }
    }

    private func makePopoverList(controller: NSViewController) -> (NSView, HaruSearchField?) {
      let width = popoverWidth ?? (searchable ? HaruMetrics.Menu.width : HaruMetrics.Menu.compactWidth)
      let padding = HaruMetrics.Menu.padding
      let container = HaruSelectionPanelView(frame: CGRect(x: 0, y: 0, width: width, height: 1))
      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = HaruMetrics.Menu.searchGap
      root.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(root)

      let listStack = NSStackView()
      listStack.orientation = .vertical
      listStack.alignment = .leading
      listStack.spacing = HaruMetrics.Menu.rowSpacing
      listStack.translatesAutoresizingMaskIntoConstraints = false

      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.borderType = .noBorder
      scroll.translatesAutoresizingMaskIntoConstraints = false
      scroll.documentView = listStack
      root.addArrangedSubview(scroll)

      let scrollHeight = scroll.heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.rowHeight)
      NSLayoutConstraint.activate([
        root.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: padding),
        root.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -padding),
        root.topAnchor.constraint(equalTo: container.topAnchor, constant: padding),
        root.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -padding),
        scroll.widthAnchor.constraint(equalTo: root.widthAnchor),
        scrollHeight,
        listStack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
        listStack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        listStack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
      ])

      var searchField: HaruSearchField?
      if searchable {
        let search = HaruSearchField(placeholder: "Search…", variant: .inline, scale: .compact)
        search.translatesAutoresizingMaskIntoConstraints = false
        root.insertArrangedSubview(search, at: 0)
        search.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        search.heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.searchHeight).isActive = true
        searchField = search
      }

      let isSearchable = searchable
      let resize: () -> Void = { [weak self, weak controller] in
        let contentHeight = scrollHeight.constant
        let searchSpace = isSearchable ? HaruMetrics.Menu.searchHeight + HaruMetrics.Menu.searchGap : 0
        let total = padding * 2 + searchSpace + contentHeight
        container.frame = CGRect(x: 0, y: 0, width: width, height: total)
        let size = CGSize(width: width, height: total)
        controller?.preferredContentSize = size
        if let pop = self?.popover, pop.isShown, pop.contentSize != size {
          pop.contentSize = size
        }
      }

      var state = HaruSelectionState<ID>(
        committedIDs: selection.map { [$0] } ?? [], highlightedID: selection, isPresented: true)
      state.reconcileHighlight(in: options)
      var visible: [HaruSelectionOption<ID>] = options
      var rows: [(ID, HaruSelectionRow<ID>)] = []
      let close: () -> Void = { [weak self] in self?.closePopover() }
      let choose: (ID) -> Void = { [weak self] in self?.selectAndClose($0) }

      func applyHighlight(scrollIntoView: Bool) {
        for (id, row) in rows {
          row.isHighlighted = state.highlightedID == id
        }
        guard scrollIntoView, state.source == .keyboard, let id = state.highlightedID,
          let row = rows.first(where: { $0.0 == id })?.1
        else { return }
        listStack.layoutSubtreeIfNeeded()
        listStack.scrollToVisible(row.frame)
      }

      func moveHighlight(by delta: Int) {
        state.moveHighlight(by: delta, in: visible)
        applyHighlight(scrollIntoView: true)
      }

      func commitHighlighted() {
        guard let id = state.highlightedID,
          visible.contains(where: { $0.id == id && $0.isEnabled })
        else { return }
        choose(id)
      }

      func rebuild() {
        for view in listStack.arrangedSubviews {
          listStack.removeArrangedSubview(view)
          view.removeFromSuperview()
        }
        rows.removeAll()
        visible = state.filteredOptions(from: options)
        state.reconcileHighlight(in: visible)
        if visible.isEmpty {
          let empty = NSTextField(labelWithString: options.isEmpty
            ? String(localized: "No items available")
            : String(localized: "No matching items"))
          empty.font = HaruTypography.supporting
          empty.textColor = HaruColors.textTertiary
          empty.alignment = .center
          empty.translatesAutoresizingMaskIntoConstraints = false
          listStack.addArrangedSubview(empty)
          NSLayoutConstraint.activate([
            empty.widthAnchor.constraint(equalTo: listStack.widthAnchor),
            empty.heightAnchor.constraint(equalToConstant: 44),
          ])
          scrollHeight.constant = 44
        } else {
          for option in visible {
            let row = HaruSelectionRow<ID>(
              option: option,
              isSelected: selection == option.id,
              isHighlighted: state.highlightedID == option.id,
              onSelect: { choose(option.id) },
              onHoverChanged: { hovering in
                guard hovering, option.isEnabled,
                  state.source != .pointer || state.highlightedID != option.id
                else { return }
                state.source = .pointer
                state.highlightedID = option.id
                applyHighlight(scrollIntoView: false)
              }
            )
            listStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
            rows.append((option.id, row))
          }
          let rowsHeight = CGFloat(visible.count) * HaruMetrics.Menu.rowHeight
            + CGFloat(max(0, visible.count - 1)) * HaruMetrics.Menu.rowSpacing
          scrollHeight.constant = min(rowsHeight, HaruMetrics.Menu.listHeight)
        }
        applyHighlight(scrollIntoView: false)
        resize()
      }

      container.onKey = { event in
        switch event.keyCode {
        case 125:
          moveHighlight(by: 1)
          return true
        case 126:
          moveHighlight(by: -1)
          return true
        case 36, 76:
          commitHighlighted()
          return true
        default:
          return false
        }
      }
      container.onEscape = close

      if let searchField {
        searchField.onChange = { query in
          state.query = query
          rebuild()
        }
        searchField.onMove = { delta in moveHighlight(by: delta) }
        searchField.onSubmit = { commitHighlighted() }
        searchField.onEscape = { close() }
      }

      rebuild()
      return (container, searchField)
    }
  }
#else
  /// Native UIKit single-value property selector presenting options in a sheet.
  final class HaruSelect<ID: Hashable>: UIView {
    var selection: ID? { didSet { refreshTrigger() } }
    var options: [HaruSelectionOption<ID>] { didSet { refreshTrigger() } }
    var onSelect: (ID) -> Void

    private let placeholder: String
    private let searchable: Bool
    private let tooltipPolicy: HaruSelectionTooltip
    private let trigger: HaruSelectionTrigger

    init(
      label: String,
      selection: ID?,
      options: [HaruSelectionOption<ID>],
      placeholder: String = "Select…",
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      searchable: Bool = false,
      popoverWidth: CGFloat? = nil,
      expand: Bool = false,
      tooltipPolicy: HaruSelectionTooltip = .labelAndValue,
      chevron: HaruSelectionChevron = .upDown,
      onSelect: @escaping (ID) -> Void
    ) {
      self.selection = selection
      self.options = options
      self.placeholder = placeholder
      self.searchable = searchable
      self.tooltipPolicy = tooltipPolicy
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        variant: variant,
        scale: scale,
        expand: expand,
        tooltipPolicy: tooltipPolicy,
        chevron: chevron
      )
      super.init(frame: .zero)
      trigger.onPress = { [weak self] in self?.presentSheet() }
      trigger.translatesAutoresizingMaskIntoConstraints = false
      addSubview(trigger)
      NSLayoutConstraint.activate([
        trigger.leadingAnchor.constraint(equalTo: leadingAnchor),
        trigger.trailingAnchor.constraint(equalTo: trailingAnchor),
        trigger.topAnchor.constraint(equalTo: topAnchor),
        trigger.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      refreshTrigger()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func refreshTrigger() {
      let chosen = selection.flatMap { id in options.first { $0.id == id } }
      trigger.valueTitle = chosen?.title ?? placeholder
      trigger.isPlaceholder = chosen == nil
      trigger.systemImage = chosen?.systemImage
      trigger.taskPriorityGlyph = chosen?.taskPriorityGlyph
      trigger.iconColor = chosen?.color
      trigger.dotColor = (chosen?.systemImage == nil && chosen?.taskPriorityGlyph == nil) ? chosen?.color : nil
    }

    private func presentSheet() {
      guard let presenter = nearestViewController() else { return }
      let sheet = UIViewController()
      sheet.view.backgroundColor = HaruColors.surfacePopover

      let root = UIStackView()
      root.axis = .vertical
      root.alignment = .fill
      root.spacing = 8
      root.translatesAutoresizingMaskIntoConstraints = false

      let listStack = UIStackView()
      listStack.axis = .vertical
      listStack.alignment = .fill
      listStack.spacing = 4
      let currentSelection = selection

      func populate(query: String) {
        for view in listStack.arrangedSubviews {
          listStack.removeArrangedSubview(view)
          view.removeFromSuperview()
        }
        let visible = HaruSelectionState<ID>(query: query).filteredOptions(from: options)
        guard !visible.isEmpty else {
          let empty = UILabel()
          empty.text = options.isEmpty
            ? String(localized: "No items available")
            : String(localized: "No matching items")
          empty.font = HaruTypography.supporting
          empty.textColor = HaruColors.textTertiary
          empty.textAlignment = .center
          empty.numberOfLines = 0
          empty.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
          listStack.addArrangedSubview(empty)
          return
        }
        for option in visible {
          let row = HaruSelectionRow(
            option: option,
            isSelected: currentSelection == option.id,
            onSelect: { [weak self, weak sheet] in
              self?.selection = option.id
              self?.onSelect(option.id)
              sheet?.dismiss(animated: true)
            }
          )
          listStack.addArrangedSubview(row)
        }
      }

      if searchable {
        let search = HaruSearchField(placeholder: "Search…", variant: .subtle, scale: .compact)
        search.onChange = { populate(query: $0) }
        root.addArrangedSubview(search)
      }
      populate(query: "")
      root.addArrangedSubview(listStack)

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(root)
      sheet.view.addSubview(scroll)
      NSLayoutConstraint.activate([
        scroll.leadingAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
        scroll.trailingAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
        scroll.topAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.topAnchor, constant: 12),
        scroll.bottomAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        root.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
        root.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
        root.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
        root.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        root.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
      ])
      sheet.modalPresentationStyle = .pageSheet
      if let detent = sheet.sheetPresentationController {
        detent.detents = [.medium(), .large()]
      }
      presenter.present(sheet, animated: true)
    }

    private func nearestViewController() -> UIViewController? {
      var responder: UIResponder? = next
      while let current = responder {
        if let vc = current as? UIViewController { return vc }
        responder = current.next
      }
      return nil
    }
  }
#endif

// MARK: - HaruSegmentedTabs

#if os(macOS)
  /// Native AppKit text tabs with a neutral capsule behind the current selection.
  final class HaruSegmentedTabs<Option: Hashable>: NSView {
    struct Item: Identifiable {
      let value: Option
      let title: String
      let help: String?
      var id: Option { value }

      init(_ value: Option, title: String, help: String? = nil) {
        self.value = value
        self.title = title
        self.help = help
      }
    }

    var selection: Option { didSet { refreshTabs() } }
    var onSelect: (Option) -> Void

    private let items: [Item]
    private let stack = NSStackView()
    private var buttons: [(Option, HaruSelectionTabButton)] = []
    private var hovered: Option?

    init(
      items: [Item],
      selection: Option,
      expand: Bool = false,
      onSelect: @escaping (Option) -> Void
    ) {
      self.items = items
      self.selection = selection
      self.onSelect = onSelect
      super.init(frame: .zero)

      translatesAutoresizingMaskIntoConstraints = false
      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.spacing = 4
      stack.distribution = expand ? .fillEqually : .gravityAreas
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      var constraints = [
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      ]
      if expand {
        constraints.append(stack.trailingAnchor.constraint(equalTo: trailingAnchor))
      } else {
        constraints.append(stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor))
      }
      NSLayoutConstraint.activate(constraints)

      for (index, item) in items.enumerated() {
        let btn = HaruSelectionTabButton(title: item.title, target: self, action: #selector(handlePress(_:)))
        btn.tag = index
        btn.isBordered = false
        btn.alignment = .center
        btn.wantsLayer = true
        btn.setAccessibilityLabel(item.title)
        if let help = item.help, !help.isEmpty {
          btn.toolTip = help
          btn.setAccessibilityHelp(help)
        }
        btn.onHoverChanged = { [weak self, weak btn] inside in
          guard let self, let btn else { return }
          let value = self.items[btn.tag].value
          let next: Option? = inside ? value : (self.hovered == value ? nil : self.hovered)
          guard next != self.hovered else { return }
          self.hovered = next
          self.refreshTabs()
        }
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        stack.addArrangedSubview(btn)
        buttons.append((item.value, btn))
      }
      refreshTabs()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handlePress(_ sender: NSButton) {
      guard items.indices.contains(sender.tag) else { return }
      let next = items[sender.tag].value
      selection = next
      onSelect(next)
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refreshTabs()
    }

    private func refreshTabs() {
      for (value, btn) in buttons {
        let active = value == selection
        let hover = !active && hovered == value
        effectiveAppearance.performAsCurrentDrawingAppearance {
          btn.layer?.backgroundColor = active ? HaruColors.primaryTone(opacity: 0.09).cgColor : NSColor.clear.cgColor
          btn.layer?.borderColor = hover ? HaruColors.primaryTone(opacity: 0.2).cgColor : NSColor.clear.cgColor
        }
        btn.layer?.borderWidth = hover ? 1 : 0
        btn.layer?.cornerRadius = max(12, btn.bounds.height / 2)
        btn.attributedTitle = NSAttributedString(
          string: btn.title,
          attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
            .foregroundColor: active ? HaruColors.textPrimary : HaruColors.textSecondary,
          ]
        )
        btn.setAccessibilitySelected(active)
      }
    }
  }
#else
  /// Native UIKit text tabs with a neutral capsule behind the current selection.
  final class HaruSegmentedTabs<Option: Hashable>: UIView {
    struct Item: Identifiable {
      let value: Option
      let title: String
      let help: String?
      var id: Option { value }

      init(_ value: Option, title: String, help: String? = nil) {
        self.value = value
        self.title = title
        self.help = help
      }
    }

    var selection: Option { didSet { refreshTabs() } }
    var onSelect: (Option) -> Void

    private let items: [Item]
    private let stack = UIStackView()
    private var buttons: [(Option, HaruSelectionTabButton)] = []

    init(
      items: [Item],
      selection: Option,
      expand: Bool = false,
      onSelect: @escaping (Option) -> Void
    ) {
      self.items = items
      self.selection = selection
      self.onSelect = onSelect
      super.init(frame: .zero)

      translatesAutoresizingMaskIntoConstraints = false
      stack.axis = .horizontal
      stack.alignment = .fill
      stack.spacing = 4
      stack.distribution = expand ? .fillEqually : .fill
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      var constraints = [
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      ]
      if expand {
        constraints.append(stack.trailingAnchor.constraint(equalTo: trailingAnchor))
      } else {
        constraints.append(stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor))
      }
      NSLayoutConstraint.activate(constraints)

      for item in items {
        let btn = HaruSelectionTabButton(frame: .zero)
        btn.setTitle(item.title, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .medium)
        btn.contentEdgeInsets = UIEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        btn.contentHorizontalAlignment = .center
        btn.accessibilityLabel = item.title
        if let help = item.help, !help.isEmpty {
          btn.accessibilityHint = help
          btn.setHaruTooltip(HaruTooltipContent(title: help))
        }
        btn.layer.cornerRadius = 12
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        btn.addAction(UIAction { [weak self] _ in
          self?.selection = item.value
          self?.onSelect(item.value)
        }, for: .touchUpInside)
        stack.addArrangedSubview(btn)
        buttons.append((item.value, btn))
      }
      refreshTabs()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      refreshTabs()
    }

    private func refreshTabs() {
      for (value, btn) in buttons {
        let active = value == selection
        btn.backgroundColor = active ? HaruColors.primaryTone(opacity: 0.09) : .clear
        btn.setTitleColor(active ? HaruColors.textPrimary : HaruColors.textSecondary, for: .normal)
        btn.isSelected = active
        btn.accessibilityTraits = active ? [.button, .selected] : [.button]
      }
    }
  }
#endif
