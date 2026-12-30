import SwiftUI

/// Visual tokens for Haru's custom tooltip surface.
enum TooltipStyle {
  static let horizontalPadding: CGFloat = 9
  static let verticalPadding: CGFloat = 5
  static let richHorizontalPadding: CGFloat = 11
  static let richVerticalPadding: CGFloat = 8
  static let cornerRadius: CGFloat = 8
  static let borderWidth: CGFloat = 1
  static let maxWidth: CGFloat = 280
  static let estimatedHeight: CGFloat = 32
  static let shadowRadius: CGFloat = 4

  static var titleFont: Font {
    #if os(macOS)
      .system(size: 12, weight: .medium)
    #else
      .subheadline.weight(.medium)
    #endif
  }

  static var descriptionFont: Font {
    #if os(macOS)
      .system(size: 11.5, weight: .regular)
    #else
      .callout
    #endif
  }

  static var detailLabelFont: Font {
    #if os(macOS)
      .system(size: 10.5, weight: .medium)
    #else
      .caption.weight(.medium)
    #endif
  }

  static var detailValueFont: Font {
    #if os(macOS)
      .system(size: 11.5, weight: .regular)
    #else
      .callout
    #endif
  }

  static var surfaceBackground: Color { HaruColors.tooltipSurface }

  static func borderColor(contrast: ColorSchemeContrast) -> Color {
    contrast == .increased ? HaruColors.borderStrong : HaruColors.borderSubtle
  }

  static func shadowColor(colorScheme: ColorScheme) -> Color {
    HaruColors.tooltipShadow(colorScheme: colorScheme)
  }
}

/// Visual rendering surface for every Haru tooltip variant.
/// Intentionally compact, arrow-free, neutral, and non-interactive.
struct TooltipBubble: View {
  let content: HaruTooltipContent
  var onHoverChanged: ((Bool) -> Void)? = nil

  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.haruCommandRegistry) private var registry

  private var resolved: HaruTooltipContent {
    content.resolved(using: registry ?? .shared)
  }

  var body: some View {
    let item = resolved
    let trimmedDescription = item.description?.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasDescription = !(trimmedDescription?.isEmpty ?? true)
    let isRich = !item.details.isEmpty || hasDescription

    TooltipBubbleLayout(maxWidth: TooltipStyle.maxWidth) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          if !item.title.isEmpty {
            Text(item.title)
              .font(TooltipStyle.titleFont)
              .foregroundStyle(HaruColors.textPrimary)
              .lineLimit(3)
              .multilineTextAlignment(.leading)
              .fixedSize(horizontal: false, vertical: true)
          }

          if let shortcut = item.shortcut, !shortcut.isEmpty {
            HaruShortcutLabel(shortcut, compact: true)
              .fixedSize()
          }
        }

        if let description = trimmedDescription, !description.isEmpty {
          Text(description)
            .font(TooltipStyle.descriptionFont)
            .foregroundStyle(HaruColors.textSecondary)
            .lineLimit(6)
            .lineSpacing(1.5)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        if !item.details.isEmpty {
          Divider()
          VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(item.details.enumerated()), id: \.offset) { _, detail in
              detailRow(detail)
            }
          }
        }
      }
      .padding(.horizontal, isRich ? TooltipStyle.richHorizontalPadding : TooltipStyle.horizontalPadding)
      .padding(.vertical, isRich ? TooltipStyle.richVerticalPadding : TooltipStyle.verticalPadding)
    }
    .background(
      RoundedRectangle(cornerRadius: TooltipStyle.cornerRadius, style: .continuous)
        .fill(TooltipStyle.surfaceBackground)
    )
    .overlay(
      RoundedRectangle(cornerRadius: TooltipStyle.cornerRadius, style: .continuous)
        .strokeBorder(TooltipStyle.borderColor(contrast: contrast), lineWidth: TooltipStyle.borderWidth)
    )
    .shadow(
      color: TooltipStyle.shadowColor(colorScheme: colorScheme),
      radius: TooltipStyle.shadowRadius,
      x: 0,
      y: 2
    )
    .focusable(false)
    .accessibilityHidden(true)
    .onHover { hovering in
      onHoverChanged?(hovering)
    }
  }

  @ViewBuilder
  private func detailRow(_ detail: HaruTooltipDetail) -> some View {
    HStack(alignment: .top, spacing: 7) {
      Image(systemName: detail.systemImage)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(detail.isWarning ? HaruColors.statusWaiting : HaruColors.textTertiary)
        .frame(width: 14, height: 16)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 1) {
        Text(detail.label)
          .font(TooltipStyle.detailLabelFont)
          .foregroundStyle(detail.isWarning ? HaruColors.statusWaiting : HaruColors.textSecondary)
        Text(detail.value)
          .font(TooltipStyle.detailValueFont)
          .foregroundStyle(HaruColors.textPrimary)
          .fixedSize(horizontal: false, vertical: true)
          .lineLimit(3)
      }
    }
  }
}


/// Sizes the bubble to its natural content width up to `maxWidth`, then re-measures
/// with that width so long copy wraps without ever expanding to the container width.
private struct TooltipBubbleLayout: Layout {
  let maxWidth: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let content = subviews.first else { return .zero }
    let cap = min(maxWidth, proposal.width ?? maxWidth)
    let ideal = content.sizeThatFits(ProposedViewSize(width: nil, height: nil))
    let width = min(cap, ceil(ideal.width))
    let fitted = content.sizeThatFits(ProposedViewSize(width: width, height: proposal.height))
    return CGSize(width: min(cap, ceil(fitted.width)), height: ceil(fitted.height))
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    subviews.first?.place(
      at: CGPoint(x: bounds.minX, y: bounds.minY),
      anchor: .topLeading,
      proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
    )
  }
}
