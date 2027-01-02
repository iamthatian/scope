#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Visual prominence level for Haru inputs, chosen by context rather than data type.
enum HaruInputVariant: String, CaseIterable, Hashable, Sendable {
  /// Transparent at rest, hover-highlighted. Use for inspectors, metadata, titles, table cells.
  case inline
  /// Neutral filled background. Use for search, quick capture, popovers, compact editors.
  case subtle
  /// Visible boundary and label. Use for settings, account setup, structured forms.
  case form
}

/// Control height scale that adapts between macOS pointer ergonomics and iOS touch targets.
enum HaruControlScale: String, CaseIterable, Hashable, Sendable {
  case compact
  case regular
  case large

  var minHeight: CGFloat {
    switch self {
    case .compact: HaruMetrics.compactControlHeight
    case .regular: HaruMetrics.controlHeight
    case .large: HaruMetrics.largeControlHeight
    }
  }

  #if os(macOS)
    var font: NSFont {
      switch self {
      case .compact: HaruTypography.compactControl
      case .regular: HaruTypography.input
      case .large: HaruTypography.body
      }
    }

    var mediumFont: NSFont {
      switch self {
      case .compact: HaruTypography.compactControlMedium
      case .regular: HaruTypography.controlMedium
      case .large: HaruTypography.controlMedium
      }
    }
  #else
    var font: UIFont {
      switch self {
      case .compact: HaruTypography.compactControl
      case .regular: HaruTypography.input
      case .large: HaruTypography.body
      }
    }

    var mediumFont: UIFont {
      switch self {
      case .compact: HaruTypography.compactControlMedium
      case .regular: HaruTypography.controlMedium
      case .large: HaruTypography.controlMedium
      }
    }
  #endif
}

/// Local or domain validation state displayed inline beneath a field.
enum HaruFieldValidation: Equatable, Hashable, Sendable {
  case valid
  case warning(String)
  case error(String)

  var isError: Bool {
    if case .error = self { return true }
    return false
  }

  var isWarning: Bool {
    if case .warning = self { return true }
    return false
  }

  var message: String? {
    switch self {
    case .valid: nil
    case .warning(let text), .error(let text): text
    }
  }

  var borderColor: HaruColors.Native? {
    switch self {
    case .valid: nil
    case .warning: HaruColors.validationWarning
    case .error: HaruColors.validationError
    }
  }

  var iconName: String? {
    switch self {
    case .valid: nil
    case .warning: "exclamationmark.triangle.fill"
    case .error: "exclamationmark.circle.fill"
    }
  }
}

// MARK: - HaruInputChrome

/// Shared native visual chrome styling for text, search, numeric, and trigger inputs.
enum HaruInputChrome {
  static func backgroundColor(
    variant: HaruInputVariant,
    isEnabled: Bool = true,
    isFocused: Bool = false,
    isHovered: Bool = false,
    isPressed: Bool = false,
    isSelected: Bool = false
  ) -> HaruColors.Native {
    if !isEnabled {
      return variant == .inline ? .clear : HaruColors.surfaceInput.withAlphaComponent(0.6)
    }
    if isPressed {
      return HaruColors.surfacePressed
    }
    if isSelected {
      return HaruColors.surfaceSelected
    }
    switch variant {
    case .inline:
      return (isHovered || isFocused) ? HaruColors.surfaceHover : .clear
    case .subtle:
      return isHovered && !isFocused ? HaruColors.surfaceHover : HaruColors.surfaceInput
    case .form:
      return HaruColors.surfaceInput
    }
  }

  static func borderColor(
    variant: HaruInputVariant,
    isEnabled: Bool = true,
    isFocused: Bool = false,
    isHovered: Bool = false,
    isSelected: Bool = false,
    validation: HaruFieldValidation = .valid,
    accent: HaruColors.Native = HaruColors.accent,
    increasedContrast: Bool = false
  ) -> HaruColors.Native {
    if !isEnabled {
      return variant == .form ? HaruColors.borderSubtle.withAlphaComponent(0.5) : .clear
    }
    if let validationColor = validation.borderColor {
      return validationColor
    }
    if isFocused { return HaruColors.focusRing(accent: accent) }
    if increasedContrast {
      return (variant == .inline && !isHovered && !isSelected)
        ? .clear
        : HaruColors.borderStrong
    }
    switch variant {
    case .inline:
      return .clear
    case .subtle:
      return isHovered ? HaruColors.borderSubtle : .clear
    case .form:
      return isHovered ? HaruColors.borderStrong : HaruColors.borderSubtle
    }
  }

  static func borderWidth(
    isFocused: Bool = false,
    validation: HaruFieldValidation = .valid
  ) -> CGFloat {
    if isFocused {
      return HaruMetrics.focusRingWidth
    }
    if validation.isError {
      return HaruMetrics.focusRingWidth
    }
    return HaruMetrics.borderWidth
  }

  #if os(macOS)
    @MainActor
    static func apply(
      to view: NSView,
      variant: HaruInputVariant = .subtle,
      isEnabled: Bool = true,
      isFocused: Bool = false,
      isHovered: Bool = false,
      isPressed: Bool = false,
      isSelected: Bool = false,
      validation: HaruFieldValidation = .valid,
      accent: NSColor = HaruColors.accent,
      cornerRadius: CGFloat = HaruMetrics.cornerRadius
    ) {
      view.wantsLayer = true
      guard let layer = view.layer else { return }
      let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      let bg = backgroundColor(
        variant: variant,
        isEnabled: isEnabled,
        isFocused: isFocused,
        isHovered: isHovered,
        isPressed: isPressed,
        isSelected: isSelected
      )
      let border = borderColor(
        variant: variant,
        isEnabled: isEnabled,
        isFocused: isFocused,
        isHovered: isHovered,
        isSelected: isSelected,
        validation: validation,
        accent: accent,
        increasedContrast: contrast
      )
      view.effectiveAppearance.performAsCurrentDrawingAppearance {
        layer.backgroundColor = bg.cgColor
        layer.borderColor = border.cgColor
      }
      layer.cornerRadius = cornerRadius
      layer.cornerCurve = .continuous
      layer.borderWidth = borderWidth(isFocused: isFocused, validation: validation)
      view.alphaValue = isEnabled ? 1.0 : 0.5
    }
  #else
    @MainActor
    static func apply(
      to view: UIView,
      variant: HaruInputVariant = .subtle,
      isEnabled: Bool = true,
      isFocused: Bool = false,
      isHovered: Bool = false,
      isPressed: Bool = false,
      isSelected: Bool = false,
      validation: HaruFieldValidation = .valid,
      accent: UIColor = HaruColors.accent,
      cornerRadius: CGFloat = HaruMetrics.cornerRadius
    ) {
      let contrast = view.traitCollection.accessibilityContrast == .high
      let bg = backgroundColor(
        variant: variant,
        isEnabled: isEnabled,
        isFocused: isFocused,
        isHovered: isHovered,
        isPressed: isPressed,
        isSelected: isSelected
      )
      let border = borderColor(
        variant: variant,
        isEnabled: isEnabled,
        isFocused: isFocused,
        isHovered: isHovered,
        isSelected: isSelected,
        validation: validation,
        accent: accent,
        increasedContrast: contrast
      )
      view.backgroundColor = bg
      view.layer.cornerRadius = cornerRadius
      view.layer.cornerCurve = .continuous
      view.layer.borderColor = border.cgColor
      view.layer.borderWidth = borderWidth(isFocused: isFocused, validation: validation)
      view.alpha = isEnabled ? 1.0 : 0.5
    }
  #endif
}

// MARK: - HaruFieldMessage

#if os(macOS)
  /// Inline validation message with both icon and text (never color-only).
  final class HaruFieldMessage: NSView {
    var validation: HaruFieldValidation {
      didSet { refresh() }
    }

    private let stack = NSStackView()
    private let iconView = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")

    init(validation: HaruFieldValidation = .valid) {
      self.validation = validation
      super.init(frame: .zero)
      setup()
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
      stack.orientation = .horizontal
      stack.alignment = .firstBaseline
      stack.spacing = 5
      stack.translatesAutoresizingMaskIntoConstraints = false

      iconView.symbolConfiguration = .init(pointSize: HaruMetrics.smallIconSize, weight: .regular)
      iconView.setAccessibilityElement(false)
      label.font = HaruTypography.supporting
      label.maximumNumberOfLines = 0

      stack.addArrangedSubview(iconView)
      stack.addArrangedSubview(label)
      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    private func refresh() {
      guard let message = validation.message, let color = validation.borderColor else {
        isHidden = true
        return
      }
      isHidden = false
      if let icon = validation.iconName {
        iconView.image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)
        iconView.contentTintColor = color
        iconView.isHidden = false
      } else {
        iconView.isHidden = true
      }
      label.stringValue = message
      label.textColor = color
      setAccessibilityElement(true)
      setAccessibilityRole(.staticText)
      setAccessibilityLabel(validation.isError ? "Error: \(message)" : "Warning: \(message)")
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      refresh()
    }
  }
#else
  /// Inline validation message with both icon and text (never color-only).
  final class HaruFieldMessage: UIView {
    var validation: HaruFieldValidation {
      didSet { refresh() }
    }

    private let stack = UIStackView()
    private let iconView = UIImageView()
    private let label = UILabel()

    init(validation: HaruFieldValidation = .valid) {
      self.validation = validation
      super.init(frame: .zero)
      setup()
      refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setup() {
      stack.axis = .horizontal
      stack.alignment = .firstBaseline
      stack.spacing = 5
      stack.translatesAutoresizingMaskIntoConstraints = false

      iconView.contentMode = .scaleAspectFit
      iconView.isAccessibilityElement = false
      label.font = HaruTypography.supporting
      label.numberOfLines = 0

      stack.addArrangedSubview(iconView)
      stack.addArrangedSubview(label)
      addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    private func refresh() {
      guard let message = validation.message, let color = validation.borderColor else {
        isHidden = true
        return
      }
      isHidden = false
      if let icon = validation.iconName {
        let config = UIImage.SymbolConfiguration(pointSize: HaruMetrics.smallIconSize)
        iconView.image = UIImage(systemName: icon, withConfiguration: config)
        iconView.tintColor = color
        iconView.isHidden = false
      } else {
        iconView.isHidden = true
      }
      label.text = message
      label.textColor = color
      isAccessibilityElement = true
      accessibilityLabel = validation.isError ? "Error: \(message)" : "Warning: \(message)"
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      refresh()
    }
  }
#endif

// MARK: - HaruPropertyRow

#if os(macOS)
  /// Standardized aligned metadata/inspector row shared across Tasks, Notes, and Journal.
  final class HaruPropertyRow: NSView {
    private let labelField = NSTextField(labelWithString: "")
    private let stack = NSStackView()

    init(
      label: String,
      labelWidth: CGFloat = HaruMetrics.propertyLabelWidth,
      alignment: NSLayoutConstraint.Attribute = .centerY,
      content: NSView
    ) {
      super.init(frame: .zero)
      labelField.stringValue = label
      labelField.font = HaruTypography.propertyLabel
      labelField.textColor = HaruColors.textSecondary
      labelField.lineBreakMode = .byTruncatingTail
      labelField.translatesAutoresizingMaskIntoConstraints = false
      labelField.widthAnchor.constraint(equalToConstant: labelWidth).isActive = true

      let spacer = NSView()
      spacer.setContentHuggingPriority(.init(100), for: .horizontal)
      spacer.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

      stack.orientation = .horizontal
      stack.alignment = alignment
      stack.spacing = 8
      stack.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(labelField)
      stack.addArrangedSubview(content)
      stack.addArrangedSubview(spacer)

      addSubview(stack)
      NSLayoutConstraint.activate([
        heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  }
#else
  /// Standardized aligned metadata/inspector row shared across Tasks, Notes, and Journal.
  /// Adapts vertically at Accessibility Dynamic Type sizes on iOS so labels never truncate.
  final class HaruPropertyRow: UIView {
    private let labelView = UILabel()
    private let stack = UIStackView()
    private var labelWidthConstraint: NSLayoutConstraint?
    private let labelWidth: CGFloat

    init(
      label: String,
      labelWidth: CGFloat = HaruMetrics.propertyLabelWidth,
      content: UIView
    ) {
      self.labelWidth = labelWidth
      super.init(frame: .zero)
      labelView.text = label
      labelView.font = HaruTypography.propertyLabel
      labelView.textColor = HaruColors.textSecondary
      labelView.translatesAutoresizingMaskIntoConstraints = false
      labelWidthConstraint = labelView.widthAnchor.constraint(equalToConstant: labelWidth)

      stack.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(labelView)
      stack.addArrangedSubview(content)

      addSubview(stack)
      NSLayoutConstraint.activate([
        heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      ])
      updateLayoutAxis()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
      super.traitCollectionDidChange(previousTraitCollection)
      updateLayoutAxis()
    }

    private func updateLayoutAxis() {
      let isAccessibility = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
      if isAccessibility {
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        labelView.numberOfLines = 0
        labelWidthConstraint?.isActive = false
      } else {
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = 8
        labelView.numberOfLines = 1
        labelWidthConstraint?.isActive = true
      }
    }
  }
#endif
