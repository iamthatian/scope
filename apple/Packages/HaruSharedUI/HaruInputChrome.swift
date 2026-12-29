import SwiftUI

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

  var font: Font {
    switch self {
    case .compact: HaruTypography.compactControl
    case .regular: HaruTypography.input
    case .large: HaruTypography.body
    }
  }

  var mediumFont: Font {
    switch self {
    case .compact: HaruTypography.compactControlMedium
    case .regular: HaruTypography.controlMedium
    case .large: HaruTypography.controlMedium
    }
  }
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

  var borderColor: Color? {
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

/// Inline validation message with both icon and text (never color-only).
struct HaruFieldMessage: View {
  let validation: HaruFieldValidation

  var body: some View {
    if let message = validation.message, let color = validation.borderColor {
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        if let icon = validation.iconName {
          Image(systemName: icon)
            .font(.system(size: HaruMetrics.smallIconSize))
            .accessibilityHidden(true)
        }
        Text(message)
          .font(HaruTypography.supporting)
          .fixedSize(horizontal: false, vertical: true)
      }
      .foregroundStyle(color)
      .accessibilityElement(children: .combine)
      .accessibilityLabel(validation.isError ? "Error: \(message)" : "Warning: \(message)")
    }
  }
}

/// Shared visual chrome for text, search, numeric, and trigger inputs.
struct HaruInputChrome: ViewModifier {
  let variant: HaruInputVariant
  var scale: HaruControlScale = .regular
  var isFocused: Bool = false
  var isHovered: Bool = false
  var isPressed: Bool = false
  var isSelected: Bool = false
  var validation: HaruFieldValidation = .valid
  var cornerRadius: CGFloat = HaruMetrics.cornerRadius
  var horizontalPadding: CGFloat = HaruMetrics.inputHorizontalPadding

  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.haruAccent) private var accent
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    content
      .padding(.horizontal, horizontalPadding)
      .frame(minHeight: scale.minHeight)
      .background {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
          .fill(backgroundColor)
      }
      .overlay {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
          .strokeBorder(borderColor, lineWidth: borderWidth)
          .allowsHitTesting(false)
      }
      .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
      .opacity(isEnabled ? 1.0 : 0.5)
      .animation(HaruMotion.interactive(reduceMotion: reduceMotion), value: isHovered)
      .animation(HaruMotion.interactive(reduceMotion: reduceMotion), value: isFocused)
      .animation(HaruMotion.interactive(reduceMotion: reduceMotion), value: isPressed)
  }

  private var backgroundColor: Color {
    if !isEnabled {
      return variant == .inline ? .clear : HaruColors.surfaceInput.opacity(0.6)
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

  private var borderColor: Color {
    if !isEnabled {
      return variant == .form ? HaruColors.borderSubtle.opacity(0.5) : .clear
    }
    if let validationColor = validation.borderColor {
      return validationColor
    }
    #if !os(macOS)
      if isFocused { return HaruColors.focusRing(accent: accent) }
    #endif
    if contrast == .increased {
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

  private var borderWidth: CGFloat {
    #if !os(macOS)
      if isFocused { return HaruMetrics.focusRingWidth }
    #endif
    if validation.isError {
      return HaruMetrics.focusRingWidth
    }
    return HaruMetrics.borderWidth
  }
}

extension View {
  func haruInputChrome(
    variant: HaruInputVariant = .subtle,
    scale: HaruControlScale = .regular,
    isFocused: Bool = false,
    isHovered: Bool = false,
    isPressed: Bool = false,
    isSelected: Bool = false,
    validation: HaruFieldValidation = .valid,
    cornerRadius: CGFloat = HaruMetrics.cornerRadius,
    horizontalPadding: CGFloat = HaruMetrics.inputHorizontalPadding
  ) -> some View {
    modifier(
      HaruInputChrome(
        variant: variant,
        scale: scale,
        isFocused: isFocused,
        isHovered: isHovered,
        isPressed: isPressed,
        isSelected: isSelected,
        validation: validation,
        cornerRadius: cornerRadius,
        horizontalPadding: horizontalPadding
      )
    )
  }
}

/// Standardized aligned metadata/inspector row shared across Tasks, Notes, and Journal.
/// Adapts vertically at Accessibility Dynamic Type sizes on iOS so labels never truncate.
struct HaruPropertyRow<Content: View>: View {
  let label: String
  var labelWidth: CGFloat = HaruMetrics.propertyLabelWidth
  var alignment: VerticalAlignment = .center
  @ViewBuilder let content: () -> Content

  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    if dynamicTypeSize.isAccessibilitySize {
      VStack(alignment: .leading, spacing: 4) {
        Text(label)
          .font(HaruTypography.propertyLabel)
          .foregroundStyle(HaruColors.textSecondary)
        content()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(minHeight: HaruMetrics.compactControlHeight)
    } else {
      HStack(alignment: alignment, spacing: 8) {
        Text(label)
          .font(HaruTypography.propertyLabel)
          .foregroundStyle(HaruColors.textSecondary)
          .lineLimit(1)
          .frame(width: labelWidth, alignment: .leading)
        content()
        Spacer(minLength: 0)
      }
      .frame(minHeight: HaruMetrics.compactControlHeight)
    }
  }
}
