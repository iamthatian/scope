#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Standardized button roles for Haru's control system.
enum HaruButtonVariant: Hashable, Sendable {
  /// Commit the main operation. Use sparingly.
  case primary
  /// Alternative actions and cancellation.
  case secondary
  /// Inline actions and toolbar utilities.
  case ghost
  /// Delete and irreversible actions.
  case destructive
  /// Recognizable compact icon-only utilities.
  case iconOnly
  /// Persistent mode or formatting state.
  case toggle(isOn: Bool)
}

#if os(macOS)
  /// Native AppKit button unifying Haru's visual states, keyboard focus, and accessibility.
  class HaruButton: NSButton {
    var variant: HaruButtonVariant { didSet { refreshAppearance() } }
    var scale: HaruControlScale { didSet { refreshAppearance() } }
    var isPending: Bool = false { didSet { refreshPending() } }
    var accent: NSColor = HaruColors.accent { didSet { refreshAppearance() } }
    var primaryFill: NSColor = HaruColors.primaryAction { didSet { refreshAppearance() } }
    var expand: Bool { didSet { refreshExpansion() } }
    override var title: String {
      didSet { if oldValue != title { refreshAppearance() } }
    }

    private var onAction: (() -> Void)?
    private let systemImageName: String?
    private var symbolIsOn: Bool?
    private var tracking: NSTrackingArea?
    private var isHovered = false
    private var spinner: NSProgressIndicator?

    init(
      _ title: String = "",
      systemImage: String? = nil,
      variant: HaruButtonVariant = .secondary,
      scale: HaruControlScale = .regular,
      accent: NSColor = HaruColors.accent,
      expand: Bool = false,
      action: @escaping () -> Void
    ) {
      self.variant = variant
      self.scale = scale
      self.accent = accent
      self.expand = expand
      self.systemImageName = systemImage
      self.onAction = action
      super.init(frame: .zero)
      self.title = title
      if systemImage != nil {
        self.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
      }
      isBordered = false
      wantsLayer = true
      target = self
      self.action = #selector(handlePress)
      translatesAutoresizingMaskIntoConstraints = false
      refreshExpansion()
      refreshAppearance()
    }

    private func refreshExpansion() {
      setContentHuggingPriority(expand ? NSLayoutConstraint.Priority(1) : .defaultLow, for: .horizontal)
    }

    private func updateSymbolImage() {
      guard let systemImageName else { return }
      let isOn: Bool
      if case .toggle(let on) = variant { isOn = on } else { isOn = false }
      guard symbolIsOn != isOn else { return }
      symbolIsOn = isOn
      let configuration = NSImage.SymbolConfiguration(
        pointSize: HaruMetrics.iconSize, weight: isOn ? .semibold : .medium)
      image = NSImage(systemSymbolName: systemImageName, accessibilityDescription: title.isEmpty ? nil : title)?
        .withSymbolConfiguration(configuration)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handlePress() {
      guard !isPending else { return }
      onAction?()
    }

    override var intrinsicContentSize: NSSize {
      let base = super.intrinsicContentSize
      let minH = isIconOnly ? max(HaruMetrics.minHitTarget, scale.minHeight) : scale.minHeight
      if isIconOnly {
        return NSSize(width: max(minH, base.width), height: max(base.height, minH))
      }
      let padH: CGFloat = switch scale {
      case .compact: HaruMetrics.inputHorizontalPadding
      case .regular: 12
      case .large: 16
      }
      let iconExtra: CGFloat = (systemImageName != nil && !title.isEmpty) ? 6 : 0
      return NSSize(width: base.width + padH * 2 + iconExtra, height: max(base.height, minH))
    }

    private var isIconOnly: Bool {
      if case .iconOnly = variant { return true }
      return false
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
      refreshAppearance()
    }

    override func mouseExited(with event: NSEvent) {
      isHovered = false
      refreshAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refreshAppearance()
    }

    override var isHighlighted: Bool {
      didSet { refreshAppearance() }
    }

    override var isEnabled: Bool {
      didSet { refreshAppearance() }
    }

    private func refreshPending() {
      if isPending {
        if spinner == nil {
          let indicator = NSProgressIndicator()
          indicator.style = .spinning
          indicator.controlSize = .small
          indicator.setAccessibilityElement(false)
          indicator.translatesAutoresizingMaskIntoConstraints = false
          addSubview(indicator)
          NSLayoutConstraint.activate([
            indicator.centerXAnchor.constraint(equalTo: centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: centerYAnchor),
          ])
          spinner = indicator
        }
        spinner?.startAnimation(nil)
        spinner?.isHidden = false
      } else {
        spinner?.stopAnimation(nil)
        spinner?.isHidden = true
      }
      refreshAppearance()
    }

    private func refreshAppearance() {
      guard let layer else { return }
      let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
      let fg = foregroundColor(contrast: contrast, isDark: isDark)
      let bg = backgroundColor(contrast: contrast)
      let border = borderColor(contrast: contrast)

      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer.backgroundColor = bg.cgColor
        layer.borderColor = border.cgColor
      }
      layer.cornerRadius = HaruMetrics.cornerRadius
      layer.cornerCurve = .continuous
      layer.borderWidth = HaruMetrics.borderWidth
      alphaValue = (isEnabled || isPending) ? 1.0 : 0.45
      updateSymbolImage()

      contentTintColor = isPending ? .clear : fg
      let style = NSMutableParagraphStyle()
      style.alignment = .center
      let displayTitle = (systemImageName != nil && !title.isEmpty) ? " " + title : title
      attributedTitle = NSAttributedString(
        string: displayTitle,
        attributes: [
          .font: scale.mediumFont,
          .foregroundColor: isPending ? NSColor.clear : fg,
          .paragraphStyle: style,
        ]
      )
      if case .toggle(let isOn) = variant {
        setAccessibilityValue(isOn ? String(localized: "On") : String(localized: "Off"))
        setAccessibilitySelected(isOn)
      } else {
        setAccessibilityValue(nil)
        setAccessibilitySelected(false)
      }
      invalidateIntrinsicContentSize()
    }

    private func foregroundColor(contrast: Bool, isDark: Bool) -> NSColor {
      switch variant {
      case .primary:
        return (!contrast && isDark) ? HaruColors.canvasInk : HaruColors.onPrimaryAction
      case .secondary:
        return HaruColors.textPrimary
      case .ghost, .iconOnly:
        return (isHovered || isHighlighted) ? HaruColors.textPrimary : HaruColors.textSecondary
      case .destructive:
        return HaruColors.destructive
      case .toggle(let isOn):
        return isOn ? accent : HaruColors.textSecondary
      }
    }

    private func backgroundColor(contrast: Bool) -> NSColor {
      switch variant {
      case .primary:
        let fill = contrast ? primaryFill : accent
        if isHighlighted { return fill.withAlphaComponent(0.84) }
        if isHovered { return fill.withAlphaComponent(0.92) }
        return fill
      case .secondary:
        if isHighlighted { return HaruColors.surfacePressed }
        if isHovered { return HaruColors.surfaceHover }
        return HaruColors.surfaceInput
      case .ghost, .iconOnly:
        if isHighlighted { return HaruColors.surfacePressed }
        if isHovered { return HaruColors.surfaceHover }
        return .clear
      case .destructive:
        if isHighlighted { return HaruColors.destructive.withAlphaComponent(0.18) }
        if isHovered { return HaruColors.destructive.withAlphaComponent(0.12) }
        return HaruColors.destructive.withAlphaComponent(0.06)
      case .toggle(let isOn):
        if isOn {
          return isHighlighted ? accent.withAlphaComponent(0.20) : accent.withAlphaComponent(0.14)
        }
        if isHighlighted { return HaruColors.surfacePressed }
        if isHovered { return HaruColors.surfaceHover }
        return .clear
      }
    }

    private func borderColor(contrast: Bool) -> NSColor {
      switch variant {
      case .primary:
        return contrast ? HaruColors.borderStrong : .clear
      case .secondary:
        return (isHovered || contrast) ? HaruColors.borderStrong : HaruColors.borderSubtle
      case .ghost, .iconOnly:
        return (contrast && isHovered) ? HaruColors.borderSubtle : .clear
      case .destructive:
        return (isHovered || contrast)
          ? HaruColors.destructive.withAlphaComponent(0.36)
          : HaruColors.destructive.withAlphaComponent(0.18)
      case .toggle(let isOn):
        if isOn { return contrast ? HaruColors.borderStrong : .clear }
        return (contrast && isHovered) ? HaruColors.borderSubtle : .clear
      }
    }
  }

  /// Native macOS sidebar destination button.
  final class HaruSidebarButton: NSButton {
    var isSelectedRow: Bool { didSet { refreshAppearance() } }
    private let labelTitle: String
    private var onAction: (() -> Void)?
    private var tracking: NSTrackingArea?
    private var isHovered = false

    init(title: String, icon: String, selected: Bool, action: @escaping () -> Void) {
      self.labelTitle = title
      self.isSelectedRow = selected
      self.onAction = action
      super.init(frame: .zero)
      self.title = title
      self.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: HaruMetrics.iconSize, weight: .regular))
      self.imagePosition = .imageLeading
      self.alignment = .left
      self.isBordered = false
      self.wantsLayer = true
      self.setAccessibilityLabel(title)
      self.target = self
      self.action = #selector(handlePress)
      self.translatesAutoresizingMaskIntoConstraints = false
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.largeControlHeight).isActive = true
      refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func handlePress() { onAction?() }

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

    override func mouseEntered(with event: NSEvent) { isHovered = true; refreshAppearance() }
    override func mouseExited(with event: NSEvent) { isHovered = false; refreshAppearance() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshAppearance() }

    private func refreshAppearance() {
      guard let layer else { return }
      let bg: NSColor = isSelectedRow ? HaruColors.surfaceSelected : (isHovered ? HaruColors.surfaceHover : .clear)
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer.backgroundColor = bg.cgColor
      }
      layer.cornerRadius = HaruMetrics.surfaceRadius
      let fg = isSelectedRow ? HaruColors.textPrimary : HaruColors.textSecondary
      contentTintColor = fg
      attributedTitle = NSAttributedString(
        string: labelTitle,
        attributes: [
          .font: isSelectedRow ? HaruTypography.controlMedium : HaruTypography.input,
          .foregroundColor: HaruColors.textPrimary,
        ]
      )
      setAccessibilitySelected(isSelectedRow)
      setAccessibilityLabel(labelTitle)
    }
  }
#else
  /// Native UIKit button unifying Haru's visual states and accessibility.
  final class HaruButton: UIButton {
    var variant: HaruButtonVariant { didSet { refreshAppearance() } }
    var scale: HaruControlScale { didSet { refreshAppearance() } }
    var isPending: Bool = false { didSet { refreshPending() } }
    var accent: UIColor = HaruColors.accent { didSet { refreshAppearance() } }
    var primaryFill: UIColor = HaruColors.primaryAction { didSet { refreshAppearance() } }
    var expand: Bool { didSet { refreshExpansion() } }

    private var onAction: (() -> Void)?
    private let systemImageName: String?
    private var symbolIsOn: Bool?
    private var spinner: UIActivityIndicatorView?

    init(
      _ title: String = "",
      systemImage: String? = nil,
      variant: HaruButtonVariant = .secondary,
      scale: HaruControlScale = .regular,
      accent: UIColor = HaruColors.accent,
      expand: Bool = false,
      action: @escaping () -> Void
    ) {
      self.variant = variant
      self.scale = scale
      self.accent = accent
      self.expand = expand
      self.systemImageName = systemImage
      self.onAction = action
      super.init(frame: .zero)
      setTitle(title, for: .normal)
      translatesAutoresizingMaskIntoConstraints = false
      addAction(UIAction { [weak self] _ in
        guard let self, !self.isPending else { return }
        self.onAction?()
      }, for: .touchUpInside)
      refreshExpansion()
      refreshAppearance()
    }

    private func refreshExpansion() {
      setContentHuggingPriority(expand ? .init(1) : .defaultLow, for: .horizontal)
    }

    private func updateSymbolImage() {
      guard let systemImageName else { return }
      let isOn: Bool
      if case .toggle(let on) = variant { isOn = on } else { isOn = false }
      guard symbolIsOn != isOn else { return }
      symbolIsOn = isOn
      let configuration = UIImage.SymbolConfiguration(
        pointSize: HaruMetrics.iconSize, weight: isOn ? .semibold : .medium)
      setImage(UIImage(systemName: systemImageName, withConfiguration: configuration), for: .normal)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isHighlighted: Bool { didSet { refreshAppearance() } }
    override var isEnabled: Bool { didSet { refreshAppearance() } }

    private var isIconOnly: Bool {
      if case .iconOnly = variant { return true }
      return false
    }

    override var intrinsicContentSize: CGSize {
      let base = super.intrinsicContentSize
      let minH = isIconOnly ? max(HaruMetrics.minHitTarget, scale.minHeight) : scale.minHeight
      if isIconOnly {
        return CGSize(width: max(minH, base.width), height: max(base.height, minH))
      }
      let padH: CGFloat = switch scale {
      case .compact: HaruMetrics.inputHorizontalPadding
      case .regular: 12
      case .large: 16
      }
      return CGSize(width: base.width + padH * 2, height: max(base.height, minH))
    }

    private func refreshPending() {
      if isPending {
        if spinner == nil {
          let indicator = UIActivityIndicatorView(style: .medium)
          indicator.isAccessibilityElement = false
          indicator.translatesAutoresizingMaskIntoConstraints = false
          addSubview(indicator)
          NSLayoutConstraint.activate([
            indicator.centerXAnchor.constraint(equalTo: centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: centerYAnchor),
          ])
          spinner = indicator
        }
        spinner?.startAnimating()
        spinner?.isHidden = false
      } else {
        spinner?.stopAnimating()
        spinner?.isHidden = true
      }
      refreshAppearance()
    }

    private func refreshAppearance() {
      let contrast = traitCollection.accessibilityContrast == .high
      let isDark = traitCollection.userInterfaceStyle == .dark
      let fg = foregroundColor(contrast: contrast, isDark: isDark)
      let bg = backgroundColor(contrast: contrast)
      let border = borderColor(contrast: contrast)

      backgroundColor = bg
      layer.cornerRadius = HaruMetrics.cornerRadius
      layer.cornerCurve = .continuous
      layer.borderColor = border.cgColor
      layer.borderWidth = HaruMetrics.borderWidth
      alpha = (isEnabled || isPending) ? 1.0 : 0.45
      updateSymbolImage()

      titleLabel?.font = scale.mediumFont
      setTitleColor(isPending ? .clear : fg, for: .normal)
      tintColor = isPending ? .clear : fg
      spinner?.color = fg
      if case .toggle(let isOn) = variant {
        accessibilityValue = isOn ? String(localized: "On") : String(localized: "Off")
        if isOn { accessibilityTraits.insert(.selected) } else { accessibilityTraits.remove(.selected) }
      } else {
        accessibilityValue = nil
      }
      invalidateIntrinsicContentSize()
    }

    private func foregroundColor(contrast: Bool, isDark: Bool) -> UIColor {
      switch variant {
      case .primary:
        return (!contrast && isDark) ? HaruColors.canvasInk : HaruColors.onPrimaryAction
      case .secondary:
        return HaruColors.textPrimary
      case .ghost, .iconOnly:
        return isHighlighted ? HaruColors.textPrimary : HaruColors.textSecondary
      case .destructive:
        return HaruColors.destructive
      case .toggle(let isOn):
        return isOn ? accent : HaruColors.textSecondary
      }
    }

    private func backgroundColor(contrast: Bool) -> UIColor {
      switch variant {
      case .primary:
        let fill = contrast ? primaryFill : accent
        return isHighlighted ? fill.withAlphaComponent(0.84) : fill
      case .secondary:
        return isHighlighted ? HaruColors.surfacePressed : HaruColors.surfaceInput
      case .ghost, .iconOnly:
        return isHighlighted ? HaruColors.surfacePressed : .clear
      case .destructive:
        return HaruColors.destructive.withAlphaComponent(isHighlighted ? 0.18 : 0.06)
      case .toggle(let isOn):
        if isOn {
          return accent.withAlphaComponent(isHighlighted ? 0.20 : 0.14)
        }
        return isHighlighted ? HaruColors.surfacePressed : .clear
      }
    }

    private func borderColor(contrast: Bool) -> UIColor {
      switch variant {
      case .primary:
        return contrast ? HaruColors.borderStrong : .clear
      case .secondary:
        return contrast ? HaruColors.borderStrong : HaruColors.borderSubtle
      case .ghost, .iconOnly:
        return .clear
      case .destructive:
        return HaruColors.destructive.withAlphaComponent(contrast ? 0.36 : 0.18)
      case .toggle(let isOn):
        return (isOn && contrast) ? HaruColors.borderStrong : .clear
      }
    }
  }
#endif
