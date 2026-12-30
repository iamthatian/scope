import SwiftUI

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

/// Shared SwiftUI `ButtonStyle` preserving native button activation, keyboard focus,
/// and accessibility semantics while unifying Haru's visual states.
struct HaruButtonStyle: ButtonStyle {
  var variant: HaruButtonVariant = .secondary
  var scale: HaruControlScale = .regular
  var isPending: Bool = false
  var expand: Bool = false

  func makeBody(configuration: Configuration) -> some View {
    HaruButtonBody(
      label: configuration.label,
      variant: configuration.role == .destructive ? .destructive : variant,
      scale: scale,
      isPressed: configuration.isPressed,
      isPending: isPending,
      expand: expand
    )
  }
}

private struct HaruButtonBody<Label: View>: View {
  let label: Label
  let variant: HaruButtonVariant
  let scale: HaruControlScale
  let isPressed: Bool
  let isPending: Bool
  let expand: Bool

  @SwiftUI.State private var isHovered = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.haruAccent) private var accent
  @Environment(\.colorScheme) private var scheme
  @Environment(\.haruPrimaryFill) private var primaryFill
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    ZStack {
      // Keep the label in layout while pending so button width never collapses.
      label
        .opacity(isPending ? 0 : 1)

      if isPending {
        ProgressView()
          .controlSize(.small)
          .tint(foregroundColor)
          .environment(\.isEnabled, true)
          .accessibilityHidden(true)
      }
    }
    .font(scale.mediumFont)
    .foregroundStyle(foregroundColor)
    .padding(.horizontal, horizontalPadding)
    .frame(
      minWidth: minWidth,
      maxWidth: expand ? .infinity : nil,
      minHeight: minHeight
    )
    .background {
      RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
        .fill(backgroundColor)
    }
    .overlay {
      RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
        .strokeBorder(borderColor, lineWidth: HaruMetrics.borderWidth)
        .allowsHitTesting(false)
    }
    .contentShape(RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous))
    .opacity(isEnabled || isPending ? 1.0 : 0.45)
    .allowsHitTesting(!isPending)
    .animation(HaruMotion.interactive(reduceMotion: reduceMotion), value: isHovered)
    .animation(HaruMotion.interactive(reduceMotion: reduceMotion), value: isPressed)
    #if os(macOS)
      .onHover { isHovered = $0 }
    #endif
  }

  private var isIconOnly: Bool {
    if case .iconOnly = variant { return true }
    return false
  }

  private var minHeight: CGFloat {
    isIconOnly ? max(HaruMetrics.minHitTarget, scale.minHeight) : scale.minHeight
  }

  private var minWidth: CGFloat? {
    isIconOnly ? minHeight : nil
  }

  private var horizontalPadding: CGFloat {
    if isIconOnly { return 0 }
    switch scale {
    case .compact: return HaruMetrics.inputHorizontalPadding
    case .regular: return 12
    case .large: return 16
    }
  }

  private var foregroundColor: Color {
    switch variant {
    case .primary:
      if contrast != .increased && (scheme == .dark || accent == HaruColors.accent) { return HaruColors.canvasInk }
      return HaruColors.onPrimaryAction
    case .secondary:
      return HaruColors.textPrimary
    case .ghost:
      return isHovered || isPressed ? HaruColors.textPrimary : HaruColors.textSecondary
    case .destructive:
      return HaruColors.destructive
    case .iconOnly:
      return isHovered || isPressed ? HaruColors.textPrimary : HaruColors.textSecondary
    case .toggle(let isOn):
      return isOn ? accent : HaruColors.textSecondary
    }
  }

  private var backgroundColor: Color {
    switch variant {
    case .primary:
      let fill = contrast == .increased ? primaryFill : accent
      if isPressed { return fill.opacity(0.84) }
      if isHovered { return fill.opacity(0.92) }
      return fill
    case .secondary:
      if isPressed { return HaruColors.surfacePressed }
      if isHovered { return HaruColors.surfaceHover }
      return HaruColors.surfaceInput
    case .ghost, .iconOnly:
      if isPressed { return HaruColors.surfacePressed }
      if isHovered { return HaruColors.surfaceHover }
      return .clear
    case .destructive:
      if isPressed { return HaruColors.destructive.opacity(0.18) }
      if isHovered { return HaruColors.destructive.opacity(0.12) }
      return HaruColors.destructive.opacity(0.06)
    case .toggle(let isOn):
      if isOn {
        return isPressed ? accent.opacity(0.20) : accent.opacity(0.14)
      }
      if isPressed { return HaruColors.surfacePressed }
      if isHovered { return HaruColors.surfaceHover }
      return .clear
    }
  }

  private var borderColor: Color {
    switch variant {
    case .primary:
      return contrast == .increased ? HaruColors.borderStrong : .clear
    case .secondary:
      return (isHovered || contrast == .increased) ? HaruColors.borderStrong : HaruColors.borderSubtle
    case .ghost, .iconOnly:
      return (contrast == .increased && isHovered) ? HaruColors.borderSubtle : .clear
    case .destructive:
      return (isHovered || contrast == .increased)
        ? HaruColors.destructive.opacity(0.36)
        : HaruColors.destructive.opacity(0.18)
    case .toggle(let isOn):
      if isOn { return contrast == .increased ? HaruColors.borderStrong : .clear }
      return (contrast == .increased && isHovered) ? HaruColors.borderSubtle : .clear
    }
  }
}

extension ButtonStyle where Self == HaruButtonStyle {
  static func haru(
    _ variant: HaruButtonVariant = .secondary,
    scale: HaruControlScale = .regular,
    isPending: Bool = false,
    expand: Bool = false
  ) -> HaruButtonStyle {
    HaruButtonStyle(variant: variant, scale: scale, isPending: isPending, expand: expand)
  }
}

/// Compact icon-only button whose hit area is decoupled from its glyph size.
struct HaruIconButton: View {
  let systemImage: String
  let label: String
  var command: HaruCommandID? = nil
  var shortcut: HaruKeyboardShortcut? = nil
  var tooltipDescription: String? = nil
  var tooltipPlacement: TooltipPlacement = .automatic
  var tooltipGroup: String? = nil
  var scale: HaruControlScale = .compact
  var isPending: Bool = false
  let action: () -> Void

  @Environment(\.haruCommandRegistry) private var registry

  private var resolvedLabel: String {
    if !label.isEmpty { return label }
    if let command { return (registry ?? .shared).title(for: command) }
    return ""
  }

  private var tooltipContent: HaruTooltipContent {
    if let command {
      return .command(
        command,
        titleOverride: label.isEmpty ? nil : label,
        description: tooltipDescription,
        preferredPlacement: tooltipPlacement
      )
    }
    return HaruTooltipContent(
      title: resolvedLabel,
      description: tooltipDescription,
      shortcut: shortcut,
      preferredPlacement: tooltipPlacement
    )
  }

  var body: some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.system(size: HaruMetrics.iconSize, weight: .medium))
    }
    .buttonStyle(.haru(.iconOnly, scale: scale, isPending: isPending))
    .accessibilityLabel(resolvedLabel)
    .haruTooltip(tooltipContent, group: tooltipGroup)
  }
}

/// Mode or formatting toggle button that exposes proper toggle semantics to assistive tech.
struct HaruToggleButton: View {
  let title: String
  var systemImage: String? = nil
  @Binding var isOn: Bool
  var scale: HaruControlScale = .compact

  var body: some View {
    Button {
      isOn.toggle()
    } label: {
      HStack(spacing: HaruMetrics.iconTextSpacing) {
        if let systemImage {
          Image(systemName: systemImage)
            .font(.system(size: HaruMetrics.iconSize, weight: isOn ? .semibold : .medium))
            .accessibilityHidden(true)
        }
        Text(title)
      }
    }
    .buttonStyle(.haru(.toggle(isOn: isOn), scale: scale))
    .accessibilityAddTraits(isOn ? .isSelected : [])
    .accessibilityValue(isOn ? "On" : "Off")
  }
}

/// A visible text label needs no duplicate hover help.
/// Use row, navigation, and sidebar for full-width interactive rows.
struct HaruButton: View {
  private let title: String
  private let systemImage: String?
  private let role: ButtonRole?
  private let action: () -> Void

  init(
    _ title: LocalizedStringResource, systemImage: String? = nil,
    role: ButtonRole? = nil, action: @escaping () -> Void
  ) {
    self.init(verbatim: String(localized: title), systemImage: systemImage, role: role, action: action)
  }

  init<S: StringProtocol>(
    verbatim title: S, systemImage: String? = nil,
    role: ButtonRole? = nil, action: @escaping () -> Void
  ) {
    self.title = String(title)
    self.systemImage = systemImage
    self.role = role
    self.action = action
  }

  var body: some View {
    Button(role: role, action: action) {
      if let systemImage {
        Label(title, systemImage: systemImage)
      } else {
        Text(title)
      }
    }
  }
}

extension HaruButton {
  static func row<Content: View>(
    tooltip: String, action: @escaping () -> Void, @ViewBuilder label: () -> Content
  ) -> some View {
    Button(action: action) {
      label()
        .font(HaruTypography.input)
        .foregroundStyle(HaruColors.textPrimary)
        .frame(maxWidth: .infinity, minHeight: HaruMetrics.largeControlHeight, alignment: .leading)
    }
    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
    .haruTooltip(tooltip)
  }

  static func navigation(
    title: LocalizedStringResource, icon: String, action: @escaping () -> Void
  ) -> some View {
    navigation(verbatim: String(localized: title), icon: icon, action: action)
  }

  static func navigation(
    verbatim title: String, icon: String, action: @escaping () -> Void
  ) -> some View {
    HaruNavigationButton(title: title, icon: icon, action: action)
  }
}

private struct HaruNavigationButton: View {
  let title: String
  let icon: String
  let action: () -> Void
  @Environment(\.haruAccent) private var accent

  var body: some View {
    Button(action: action) {
      HStack(spacing: HaruMetrics.iconTextSpacing + 2) {
        Image(systemName: icon)
          .font(.system(size: HaruMetrics.iconSize))
          .foregroundStyle(accent).frame(width: 18).accessibilityHidden(true)
        Text(title).font(HaruTypography.input).foregroundStyle(HaruColors.textPrimary)
        Spacer()
        Image(systemName: "chevron.forward")
          .font(.system(size: HaruMetrics.smallIconSize))
          .foregroundStyle(HaruColors.textSecondary).accessibilityHidden(true)
      }
      .frame(minHeight: HaruMetrics.Settings.rowHeight)
      .contentShape(Rectangle())
    }
    .buttonStyle(.haru(.ghost, scale: .compact, expand: true))
    .padding(.horizontal, -HaruMetrics.inputHorizontalPadding)
  }
}

#if os(macOS)
  struct HaruSidebarButton: View {
    let kind: Kind
    let title: String
    let icon: String
    let selected: Bool
    let action: () -> Void
    var body: some View {
      Button(action: action) {
        HStack(spacing: HaruMetrics.iconTextSpacing + 2) {
          Image(systemName: icon)
            .font(.system(size: HaruMetrics.iconSize))
            .frame(width: 18)
            .foregroundStyle(selected ? HaruColors.textPrimary : HaruColors.textSecondary)
            .accessibilityHidden(true)
          Text(title).font(selected ? HaruTypography.controlMedium : HaruTypography.input)
        }
        .padding(.horizontal, HaruMetrics.inputHorizontalPadding)
        .frame(minHeight: HaruMetrics.largeControlHeight)
        .modifier(SidebarRow(selected: selected, kind: kind))
      }
      .buttonStyle(.plain)
      .haruTooltip(title)
      .accessibilityAddTraits(selected ? .isSelected : [])
    }
  }
#endif
