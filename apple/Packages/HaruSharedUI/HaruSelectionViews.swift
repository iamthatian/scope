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

// MARK: - HaruSelectionTrigger

#if os(macOS)
  /// Native AppKit trigger button for single-select, date, color, and reference pickers.
  final class HaruSelectionTrigger: NSControl {
    var accessibilityTitle: String { didSet { refresh() } }
    var valueTitle: String { didSet { refresh() } }
    var isPlaceholder: Bool { didSet { refresh() } }
    var systemImage: String? { didSet { refresh() } }
    var iconColor: NSColor? { didSet { refresh() } }
    var dotColor: NSColor? { didSet { refresh() } }
    var variant: HaruInputVariant { didSet { refresh() } }
    var scale: HaruControlScale { didSet { refresh() } }
    var isActive: Bool { didSet { refresh() } }
    var showChevron: Bool { didSet { refresh() } }
    var chevron: HaruSelectionChevron { didSet { refresh() } }
    var accent: NSColor = HaruColors.accent { didSet { refresh() } }
    var onPress: (() -> Void)?

    private let stack = NSStackView()
    private let dotView = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let spacer = NSView()
    private let chevronView = NSImageView()
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private let expand: Bool

    init(
      accessibilityTitle: String,
      valueTitle: String,
      isPlaceholder: Bool = false,
      systemImage: String? = nil,
      iconColor: NSColor? = nil,
      dotColor: NSColor? = nil,
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      isActive: Bool = false,
      showChevron: Bool = true,
      expand: Bool = false,
      chevron: HaruSelectionChevron = .upDown,
      onPress: (() -> Void)? = nil
    ) {
      self.accessibilityTitle = accessibilityTitle
      self.valueTitle = valueTitle
      self.isPlaceholder = isPlaceholder
      self.systemImage = systemImage
      self.iconColor = iconColor
      self.dotColor = dotColor
      self.variant = variant
      self.scale = scale
      self.isActive = isActive
      self.showChevron = showChevron
      self.expand = expand
      self.chevron = chevron
      self.onPress = onPress
      super.init(frame: .zero)

      wantsLayer = true
      translatesAutoresizingMaskIntoConstraints = false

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

      iconView.symbolConfiguration = .init(pointSize: HaruMetrics.iconSize, weight: .medium)
      titleLabel.lineBreakMode = .byTruncatingTail
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      chevronView.symbolConfiguration = .init(pointSize: HaruMetrics.smallIconSize - 1, weight: .medium)

      stack.addArrangedSubview(dotView)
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

    override func mouseEntered(with event: NSEvent) { isHovered = true; refresh() }
    override func mouseExited(with event: NSEvent) { isHovered = false; refresh() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }

    private func refresh() {
      if let dotColor {
        dotView.isHidden = false
        iconView.isHidden = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
          dotView.layer?.backgroundColor = dotColor.cgColor
        }
      } else if let systemImage {
        dotView.isHidden = true
        iconView.isHidden = false
        iconView.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
        iconView.contentTintColor = iconColor ?? (isPlaceholder ? HaruColors.textTertiary : accent)
      } else {
        dotView.isHidden = true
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
        isSelected: isActive
      )

      setAccessibilityElement(true)
      setAccessibilityRole(.popUpButton)
      setAccessibilityLabel(accessibilityTitle)
      setAccessibilityValue(valueTitle)
    }
  }
#else
  /// Native UIKit trigger control for single-select, date, color, and reference pickers.
  final class HaruSelectionTrigger: UIControl {
    var accessibilityTitle: String { didSet { refresh() } }
    var valueTitle: String { didSet { refresh() } }
    var isPlaceholder: Bool { didSet { refresh() } }
    var systemImage: String? { didSet { refresh() } }
    var iconColor: UIColor? { didSet { refresh() } }
    var dotColor: UIColor? { didSet { refresh() } }
    var variant: HaruInputVariant { didSet { refresh() } }
    var scale: HaruControlScale { didSet { refresh() } }
    var isActive: Bool { didSet { refresh() } }
    var showChevron: Bool { didSet { refresh() } }
    var chevron: HaruSelectionChevron { didSet { refresh() } }
    var accent: UIColor = HaruColors.accent { didSet { refresh() } }
    var onPress: (() -> Void)?

    private let stack = UIStackView()
    private let dotView = UIView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let spacer = UIView()
    private let chevronView = UIImageView()

    init(
      accessibilityTitle: String,
      valueTitle: String,
      isPlaceholder: Bool = false,
      systemImage: String? = nil,
      iconColor: UIColor? = nil,
      dotColor: UIColor? = nil,
      variant: HaruInputVariant = .inline,
      scale: HaruControlScale = .compact,
      isActive: Bool = false,
      showChevron: Bool = true,
      expand: Bool = false,
      chevron: HaruSelectionChevron = .upDown,
      onPress: (() -> Void)? = nil
    ) {
      self.accessibilityTitle = accessibilityTitle
      self.valueTitle = valueTitle
      self.isPlaceholder = isPlaceholder
      self.systemImage = systemImage
      self.iconColor = iconColor
      self.dotColor = dotColor
      self.variant = variant
      self.scale = scale
      self.isActive = isActive
      self.showChevron = showChevron
      self.chevron = chevron
      self.onPress = onPress
      super.init(frame: .zero)

      translatesAutoresizingMaskIntoConstraints = false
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

      iconView.contentMode = .scaleAspectFit
      titleLabel.numberOfLines = 1
      titleLabel.lineBreakMode = .byTruncatingTail
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      chevronView.contentMode = .scaleAspectFit

      stack.addArrangedSubview(dotView)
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

    private func refresh() {
      if let dotColor {
        dotView.isHidden = false
        iconView.isHidden = true
        dotView.backgroundColor = dotColor
      } else if let systemImage {
        dotView.isHidden = true
        iconView.isHidden = false
        let config = UIImage.SymbolConfiguration(pointSize: HaruMetrics.iconSize, weight: .medium)
        iconView.image = UIImage(systemName: systemImage, withConfiguration: config)
        iconView.tintColor = iconColor ?? (isPlaceholder ? HaruColors.textTertiary : accent)
      } else {
        dotView.isHidden = true
        iconView.isHidden = true
      }

      titleLabel.text = valueTitle
      titleLabel.font = scale.font
      titleLabel.textColor = isPlaceholder ? HaruColors.textTertiary : HaruColors.textPrimary

      chevronView.isHidden = !showChevron
      let chevronConfig = UIImage.SymbolConfiguration(pointSize: HaruMetrics.smallIconSize - 1, weight: .medium)
      chevronView.image = UIImage(systemName: chevron.rawValue, withConfiguration: chevronConfig)
      chevronView.tintColor = HaruColors.textTertiary

      HaruInputChrome.apply(to: self, variant: variant, isEnabled: isEnabled, isSelected: isActive)

      isAccessibilityElement = true
      accessibilityTraits = .button
      accessibilityLabel = accessibilityTitle
      accessibilityValue = valueTitle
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
    private let rowButton = NSButton()
    private var tracking: NSTrackingArea?

    init(
      option: HaruSelectionOption<ID>,
      isSelected: Bool,
      isHighlighted: Bool,
      hierarchyDepth: Int = 0,
      hasChildren: Bool = false,
      isExpanded: Bool = true,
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
      super.init(frame: .zero)

      wantsLayer = true
      translatesAutoresizingMaskIntoConstraints = false

      let container = NSStackView()
      container.orientation = .horizontal
      container.alignment = .centerY
      container.spacing = HaruMetrics.Menu.iconTextSpacing
      container.translatesAutoresizingMaskIntoConstraints = false

      if hasChildren, let onDisclosure {
        let disc = HaruButton(
          "",
          systemImage: isExpanded ? "chevron.down" : "chevron.right",
          variant: .ghost,
          scale: .compact,
          action: onDisclosure
        )
        container.addArrangedSubview(disc)
      }

      if let symbol = option.systemImage {
        let img = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        img.contentTintColor = option.color ?? HaruColors.textSecondary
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

      let titleLabel = NSTextField(labelWithString: option.title)
      titleLabel.font = .systemFont(ofSize: HaruMetrics.Menu.textSize, weight: isSelected ? .medium : .regular)
      titleLabel.textColor = option.isEnabled ? HaruColors.textPrimary : HaruColors.textTertiary
      titleLabel.lineBreakMode = .byTruncatingTail
      container.addArrangedSubview(titleLabel)

      let detail = option.isEnabled ? option.subtitle : (option.disabledReason ?? option.subtitle)
      if let detail, !detail.isEmpty {
        let subLabel = NSTextField(labelWithString: detail)
        subLabel.font = .systemFont(ofSize: HaruMetrics.Menu.textSize)
        subLabel.textColor = HaruColors.textTertiary
        subLabel.lineBreakMode = .byTruncatingTail
        container.addArrangedSubview(subLabel)
      }

      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      container.addArrangedSubview(spacer)

      if isSelected {
        let check = NSImageView(image: NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil) ?? NSImage())
        check.symbolConfiguration = .init(pointSize: HaruMetrics.Menu.accessorySize, weight: .semibold)
        check.contentTintColor = accent
        container.addArrangedSubview(check)
      }

      addSubview(container)
      let indent = CGFloat(hierarchyDepth) * HaruMetrics.Menu.hierarchyIndent + HaruMetrics.Menu.rowInset
      NSLayoutConstraint.activate([
        heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.rowHeight),
        container.leadingAnchor.constraint(equalTo: leadingAnchor, constant: indent),
        container.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -HaruMetrics.Menu.rowInset),
        container.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func mouseDown(with event: NSEvent) {
      guard option.isEnabled else { return }
      onSelect()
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

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refresh() }

    private func refresh() {
      let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = (isHighlighted && option.isEnabled) ? HaruColors.surfaceHover.cgColor : NSColor.clear.cgColor
        layer?.borderColor = (isHighlighted && option.isEnabled && contrast) ? HaruColors.borderStrong.cgColor : NSColor.clear.cgColor
      }
      layer?.cornerRadius = HaruMetrics.Menu.rowRadius
      layer?.borderWidth = (isHighlighted && option.isEnabled && contrast) ? 1 : 0
    }
  }
#else
  /// Native UIKit option row with trailing checkmark and optional hierarchy disclosure.
  final class HaruSelectionRow<ID: Hashable>: UIControl {
    let option: HaruSelectionOption<ID>
    var isSelectedRow: Bool
    var onSelect: () -> Void

    init(
      option: HaruSelectionOption<ID>,
      isSelected: Bool,
      isHighlighted: Bool = false,
      hierarchyDepth: Int = 0,
      hasChildren: Bool = false,
      isExpanded: Bool = true,
      accent: UIColor = HaruColors.accent,
      onDisclosure: (() -> Void)? = nil,
      onSelect: @escaping () -> Void
    ) {
      self.option = option
      self.isSelectedRow = isSelected
      self.onSelect = onSelect
      super.init(frame: .zero)

      translatesAutoresizingMaskIntoConstraints = false
      backgroundColor = (isHighlighted && option.isEnabled) ? HaruColors.surfaceHover : .clear
      layer.cornerRadius = HaruMetrics.Menu.rowRadius
      layer.cornerCurve = .continuous

      let stack = UIStackView()
      stack.axis = .horizontal
      stack.alignment = .center
      stack.spacing = HaruMetrics.Menu.iconTextSpacing
      stack.isUserInteractionEnabled = false
      stack.translatesAutoresizingMaskIntoConstraints = false

      if let symbol = option.systemImage {
        let img = UIImageView(image: UIImage(systemName: symbol))
        img.tintColor = option.color ?? HaruColors.textSecondary
        img.contentMode = .scaleAspectFit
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

      let titleLabel = UILabel()
      titleLabel.text = option.title
      titleLabel.font = .systemFont(ofSize: HaruMetrics.Menu.textSize, weight: isSelected ? .medium : .regular)
      titleLabel.textColor = option.isEnabled ? HaruColors.textPrimary : HaruColors.textTertiary
      stack.addArrangedSubview(titleLabel)

      let spacer = UIView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      stack.addArrangedSubview(spacer)

      if isSelected {
        let check = UIImageView(image: UIImage(systemName: "checkmark"))
        check.tintColor = accent
        stack.addArrangedSubview(check)
      }

      addSubview(stack)
      let indent = CGFloat(hierarchyDepth) * HaruMetrics.Menu.hierarchyIndent + HaruMetrics.Menu.rowInset
      NSLayoutConstraint.activate([
        heightAnchor.constraint(equalToConstant: HaruMetrics.Menu.rowHeight),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: indent),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -HaruMetrics.Menu.rowInset),
        stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      ])

      isEnabled = option.isEnabled
      addAction(UIAction { [weak self] _ in self?.onSelect() }, for: .touchUpInside)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  }
#endif

// MARK: - HaruSelect

#if os(macOS)
  /// Native AppKit single-value property selector presenting a consistent option list in a popover.
  final class HaruSelect<ID: Hashable>: NSView {
    var selection: ID? { didSet { refreshTrigger() } }
    var options: [HaruSelectionOption<ID>] { didSet { refreshTrigger() } }
    var onSelect: (ID) -> Void

    private let label: String
    private let placeholder: String
    private let searchable: Bool
    private let popoverWidth: CGFloat?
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
      chevron: HaruSelectionChevron = .upDown,
      onSelect: @escaping (ID) -> Void
    ) {
      self.label = label
      self.selection = selection
      self.options = options
      self.placeholder = placeholder
      self.searchable = searchable
      self.popoverWidth = popoverWidth
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        variant: variant,
        scale: scale,
        expand: expand,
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
      trigger.iconColor = chosen?.color
      trigger.dotColor = chosen?.systemImage == nil ? chosen?.color : nil
      trigger.isActive = popover?.isShown ?? false
    }

    private func togglePopover() {
      if let popover, popover.isShown {
        popover.close()
        self.popover = nil
        refreshTrigger()
        return
      }
      let vc = NSViewController()
      vc.view = makePopoverList()
      let pop = NSPopover()
      pop.behavior = .transient
      pop.contentViewController = vc
      pop.show(relativeTo: trigger.bounds, of: trigger, preferredEdge: .maxY)
      popover = pop
      refreshTrigger()
    }

    private func makePopoverList() -> NSView {
      let root = NSStackView()
      root.orientation = .vertical
      root.alignment = .leading
      root.spacing = HaruMetrics.Menu.searchGap
      root.translatesAutoresizingMaskIntoConstraints = false

      let listStack = NSStackView()
      listStack.orientation = .vertical
      listStack.alignment = .leading
      listStack.spacing = HaruMetrics.Menu.rowSpacing
      listStack.translatesAutoresizingMaskIntoConstraints = false

      func populate(query: String) {
        for v in listStack.arrangedSubviews {
          listStack.removeArrangedSubview(v)
          v.removeFromSuperview()
        }
        let state = HaruSelectionState<ID>(query: query)
        let visible = state.filteredOptions(from: options)
        for option in visible {
          let row = HaruSelectionRow(
            option: option,
            isSelected: selection == option.id,
            isHighlighted: false,
            onSelect: { [weak self] in
              self?.selection = option.id
              self?.onSelect(option.id)
              self?.popover?.close()
              self?.popover = nil
              self?.refreshTrigger()
            }
          )
          listStack.addArrangedSubview(row)
          row.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }
      }

      if searchable {
        let search = HaruSearchField(placeholder: "Search…", variant: .inline, scale: .compact)
        search.onChange = { populate(query: $0) }
        search.onEscape = { [weak self] in
          self?.popover?.close()
          self?.popover = nil
          self?.refreshTrigger()
        }
        root.addArrangedSubview(search)
        search.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
      }

      populate(query: "")
      root.addArrangedSubview(listStack)
      listStack.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

      let width = popoverWidth ?? (searchable ? HaruMetrics.Menu.width : HaruMetrics.Menu.compactWidth)
      let container = NSView()
      container.addSubview(root)
      NSLayoutConstraint.activate([
        container.widthAnchor.constraint(equalToConstant: width),
        root.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: HaruMetrics.Menu.padding),
        root.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -HaruMetrics.Menu.padding),
        root.topAnchor.constraint(equalTo: container.topAnchor, constant: HaruMetrics.Menu.padding),
        root.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -HaruMetrics.Menu.padding),
      ])
      return container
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
      chevron: HaruSelectionChevron = .upDown,
      onSelect: @escaping (ID) -> Void
    ) {
      self.selection = selection
      self.options = options
      self.placeholder = placeholder
      self.searchable = searchable
      self.onSelect = onSelect
      self.trigger = HaruSelectionTrigger(
        accessibilityTitle: label,
        valueTitle: placeholder,
        isPlaceholder: true,
        variant: variant,
        scale: scale,
        expand: expand,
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
      trigger.iconColor = chosen?.color
      trigger.dotColor = chosen?.systemImage == nil ? chosen?.color : nil
    }

    private func presentSheet() {
      guard let presenter = nearestViewController() else { return }
      let sheet = UIViewController()
      sheet.view.backgroundColor = HaruColors.surfacePopover

      let stack = UIStackView()
      stack.axis = .vertical
      stack.spacing = 4
      stack.translatesAutoresizingMaskIntoConstraints = false

      for option in options {
        let row = HaruSelectionRow(
          option: option,
          isSelected: selection == option.id,
          onSelect: { [weak self, weak sheet] in
            self?.selection = option.id
            self?.onSelect(option.id)
            sheet?.dismiss(animated: true)
          }
        )
        stack.addArrangedSubview(row)
      }

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)
      sheet.view.addSubview(scroll)
      NSLayoutConstraint.activate([
        scroll.leadingAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.leadingAnchor, constant: 12),
        scroll.trailingAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.trailingAnchor, constant: -12),
        scroll.topAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.topAnchor, constant: 12),
        scroll.bottomAnchor.constraint(equalTo: sheet.view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
        stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
        stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
        stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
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
    private var buttons: [(Option, NSButton)] = []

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
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])

      for (index, item) in items.enumerated() {
        let btn = NSButton(title: item.title, target: self, action: #selector(handlePress(_:)))
        btn.tag = index
        btn.isBordered = false
        btn.wantsLayer = true
        btn.toolTip = item.help ?? ""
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
        effectiveAppearance.performAsCurrentDrawingAppearance {
          btn.layer?.backgroundColor = active ? HaruColors.primaryTone(opacity: 0.09).cgColor : NSColor.clear.cgColor
        }
        btn.layer?.cornerRadius = 12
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
    private var buttons: [(Option, UIButton)] = []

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
      stack.distribution = expand ? .fillEqually : .fillProportionally
      stack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])

      for item in items {
        let btn = UIButton(type: .system)
        btn.setTitle(item.title, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 12.5, weight: .medium)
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

    private func refreshTabs() {
      for (value, btn) in buttons {
        let active = value == selection
        btn.backgroundColor = active ? HaruColors.primaryTone(opacity: 0.09) : .clear
        btn.setTitleColor(active ? HaruColors.textPrimary : HaruColors.textSecondary, for: .normal)
        btn.isSelected = active
      }
    }
  }
#endif
