import SwiftUI

// MARK: - HaruCheckboxStyle

/// Custom `ToggleStyle` for checklist and item-selection checkboxes.
/// Preserves native toggle semantics via `.accessibilityRepresentation`.
struct HaruCheckboxStyle: ToggleStyle {
  var scale: HaruControlScale = .compact

  func makeBody(configuration: Configuration) -> some View {
    HaruCheckboxBody(configuration: configuration, scale: scale)
  }
}

private struct HaruCheckboxBody: View {
  let configuration: ToggleStyleConfiguration
  let scale: HaruControlScale

  @SwiftUI.State private var isHovered = false
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.haruAccent) private var accent
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    Button {
      withAnimation(HaruMotion.interactive(reduceMotion: reduceMotion)) {
        configuration.isOn.toggle()
      }
    } label: {
      HStack(spacing: HaruMetrics.iconTextSpacing + 2) {
        Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
          .font(.system(size: HaruMetrics.iconSize + 2, weight: .medium))
          .foregroundStyle(
            configuration.isOn
              ? accent
              : (isHovered ? HaruColors.textSecondary : HaruColors.textTertiary)
          )
          .frame(minWidth: HaruMetrics.minHitTarget, minHeight: HaruMetrics.minHitTarget)
        configuration.label
          .font(scale.font)
          .foregroundStyle(HaruColors.textPrimary)
      }
      .frame(minHeight: scale.minHeight)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .haruTooltip(configuration.isOn ? "Uncheck" : "Check")
    .opacity(isEnabled ? 1.0 : 0.45)
    #if os(macOS)
      .onHover { isHovered = $0 }
    #endif
    .accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) {
        configuration.label
      }
      .toggleStyle(.switch)
    }
  }
}

extension ToggleStyle where Self == HaruCheckboxStyle {
  static var haruCheckbox: HaruCheckboxStyle { HaruCheckboxStyle() }

  static func haruCheckbox(scale: HaruControlScale) -> HaruCheckboxStyle {
    HaruCheckboxStyle(scale: scale)
  }
}

// MARK: - HaruSegmentedControl

/// Token-backed segmented control for switching between a small number of peer modes.
/// Respects Reduce Motion and Increased Contrast and adapts cleanly across macOS and iOS.
struct HaruSegmentedControl<Option: Hashable>: View {
  struct Segment: Identifiable {
    let value: Option
    let title: String
    let systemImage: String?
    let help: String?
    var id: Option { value }

    init(_ value: Option, title: String, systemImage: String? = nil, help: String? = nil) {
      self.value = value
      self.title = title
      self.systemImage = systemImage
      self.help = help
    }
  }

  let segments: [Segment]
  @Binding var selection: Option
  var scale: HaruControlScale = .compact
  var expand: Bool = false
  var iconOnly = false

  @SwiftUI.State private var hovered: Option?
  @Namespace private var activeIndicator
  @Environment(\.haruAccent) private var accent
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 2) {
      ForEach(segments) { segment in
        let active = selection == segment.value
        let isHovered = hovered == segment.value
        Button {
          withAnimation(HaruMotion.selection(reduceMotion: reduceMotion)) {
            selection = segment.value
          }
        } label: {
          HStack(spacing: HaruMetrics.iconTextSpacing - 1) {
            if let icon = segment.systemImage {
              Image(systemName: icon)
                .font(.system(size: HaruMetrics.iconSize - 1, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? accent : HaruColors.textSecondary)
                .accessibilityHidden(true)
            }
            if !iconOnly || segment.systemImage == nil {
              Text(segment.title)
                .font(active ? scale.mediumFont : scale.font)
                .foregroundStyle(active ? HaruColors.textPrimary : HaruColors.textSecondary)
                .lineLimit(1)
            }
          }
          .padding(.horizontal, iconOnly ? 4 : 10)
          .frame(maxWidth: expand ? .infinity : nil, minHeight: max(24, scale.minHeight - 4))
          .background {
            if active {
              RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
                .fill(HaruColors.surfaceBase)
                .shadow(color: HaruColors.blackOverlay(opacity: 0.08), radius: 2, y: 1)
                .overlay(
                  RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
                    .strokeBorder(
                      contrast == .increased ? HaruColors.borderStrong : HaruColors.borderSubtle,
                      lineWidth: 0.75
                    )
                )
                .matchedGeometryEffect(
                  id: "haru-segment-indicator",
                  in: activeIndicator,
                  isSource: true
                )
            } else if isHovered {
              RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
                .fill(HaruColors.surfaceHover)
            }
          }
          .contentShape(RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(segment.title)
        .haruTooltip(segment.help ?? segment.title)
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
        #if os(macOS)
          .onHover { hovering in
            hovered = hovering ? segment.value : (hovered == segment.value ? nil : hovered)
          }
        #endif
      }
    }
    .padding(3)
    .background(
      HaruColors.surfaceInput,
      in: RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius + 2, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius + 2, style: .continuous)
        .strokeBorder(HaruColors.borderSubtle, lineWidth: 0.75)
    )
  }
}

/// A binary preference with a domain-tinted track and a single, labeled hit target.
struct HaruSwitch: View {
  let title: LocalizedStringResource
  @Binding var isOn: Bool
  var scale: HaruControlScale = .regular
  var expand = true

  var body: some View {
    Toggle(isOn: $isOn) { Text(title) }
      .toggleStyle(HaruSwitchStyle(scale: scale, expand: expand))

  }
}

struct HaruSwitchStyle: ToggleStyle {
  var scale: HaruControlScale = .regular
  var expand = true

  func makeBody(configuration: Configuration) -> some View {
    HaruSwitchBody(configuration: configuration, scale: scale, expand: expand)
  }
}

private struct HaruSwitchBody: View {
  let configuration: ToggleStyleConfiguration
  let scale: HaruControlScale
  let expand: Bool

  @Environment(\.haruAccent) private var accent
  @Environment(\.isEnabled) private var enabled
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate
  @Environment(\.colorSchemeContrast) private var contrast
  @SwiftUI.State private var hovering = false

  private var height: CGFloat {
    #if os(macOS)
      scale == .compact ? 16 : 18
    #else
      scale == .compact ? 24 : 28
    #endif
  }

  var body: some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      HStack(spacing: HaruMetrics.iconTextSpacing + 2) {
        configuration.label
          .font(scale.font)
          .foregroundStyle(HaruColors.textPrimary)
          .multilineTextAlignment(.leading)
        if expand { Spacer(minLength: 0) }
        track
      }
      .frame(minHeight: scale.minHeight)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
    }
  }

  private var track: some View {
    Capsule()
      .fill(configuration.isOn ? accent : HaruColors.surfacePressed)
      .overlay {
        Capsule().strokeBorder(
          contrast == .increased ? HaruColors.textSecondary :
            hovering && enabled ? accent : HaruColors.borderStrong,
          lineWidth: HaruMetrics.borderWidth)
      }
      .overlay(alignment: configuration.isOn ? .trailing : .leading) {
        Circle()
          .fill(HaruColors.onDarkSurface)
          .overlay {
            if differentiate || contrast == .increased {
              Image(systemName: configuration.isOn ? "checkmark" : "minus")
                .font(.system(size: height * 0.48, weight: .bold))
                .foregroundStyle(HaruColors.canvasInk)
            }
          }
          .padding(2)
      }
      .frame(width: (height * 1.8).rounded(), height: height)
      .fixedSize()
      .animation(reduceMotion ? nil : HaruMotion.interactive(reduceMotion: false), value: configuration.isOn)
      .animation(HaruMotion.interactive(reduceMotion: reduceMotion), value: hovering)
  }
}
