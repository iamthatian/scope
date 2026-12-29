import SwiftUI

/// Compact, Sonner-inspired toast card supporting Haru's four feedback variants:
/// informational, reversible (Undo), asynchronous progress, and recoverable failure.
struct ToastCard: View {
  let toast: ToastModel
  let onAction: (FeedbackAction) -> Void
  let onDismiss: () -> Void
  let onFocusChanged: (Bool) -> Void

  @FocusState private var isFocused: Bool

  private var hasDescription: Bool {
    guard let description = toast.description else { return false }
    return !description.isEmpty
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: hasDescription ? .top : .center, spacing: 8) {
        leadingIndicator
          .padding(.top, hasDescription ? 2 : 0)

        VStack(alignment: .leading, spacing: 2) {
          Text(toast.displayTitle)
            #if os(macOS)
              .font(.system(size: 12.5, weight: .medium))
            #else
              .font(.subheadline.weight(.medium))
            #endif
            .foregroundStyle(.primary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)

          if hasDescription, let description = toast.description {
            Text(description)
              #if os(macOS)
                .font(.system(size: 12))
              #else
                .font(.footnote)
              #endif
              .foregroundStyle(.secondary)
              .lineLimit(2)
              .fixedSize(horizontal: false, vertical: true)
          }
        }
        .layoutPriority(1)

        if let action = toast.action {
          actionButton(action)
        } else if case .determinate(let fraction) = toast.progress {
          Text("\(Int(fraction * 100))%")
            #if os(macOS)
              .font(.system(size: 12, weight: .medium).monospacedDigit())
            #else
              .font(.footnote.weight(.medium).monospacedDigit())
            #endif
            .foregroundStyle(.secondary)
        }

        if toast.dismissible {
          Button {
            onDismiss()
          } label: {
            Image(systemName: "xmark")
              .font(.system(size: 10, weight: .semibold))
              .foregroundStyle(.secondary)
              .frame(width: 20, height: 20)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Dismiss"))
          .accessibilityLabel("Dismiss")
        }
      }

      if case .determinate(let fraction) = toast.progress {
        ProgressView(value: fraction)
          .progressViewStyle(.linear)
          .tint(ToastStyle.iconColor(for: toast.severity))
          .accessibilityValue("\(Int(fraction * 100)) percent")
      }
    }
    .padding(.horizontal, ToastStyle.horizontalPadding)
    .padding(.vertical, ToastStyle.verticalPadding)
    .frame(minHeight: ToastStyle.minHeight, alignment: .leading)
    .fixedSize(horizontal: !hasDescription && toast.progress == nil, vertical: false)
    #if os(macOS)
      .frame(maxWidth: ToastStyle.desktopMaxWidth, alignment: .leading)
    #else
      .frame(maxWidth: ToastStyle.mobileMaxWidth, alignment: .leading)
    #endif
    .background(
      ToastStyle.cardBackground,
      in: RoundedRectangle(cornerRadius: ToastStyle.cornerRadius, style: .continuous)
    )
    .overlay(
      RoundedRectangle(cornerRadius: ToastStyle.cornerRadius, style: .continuous)
        .stroke(HaruSemantic.divider, lineWidth: 1)
    )
    .shadow(
      color: HaruColors.blackOverlay(opacity: 0.08),
      radius: 10,
      x: 0,
      y: 3
    )
    .contentShape(RoundedRectangle(cornerRadius: ToastStyle.cornerRadius, style: .continuous))
    .focused($isFocused)
    .onChange(of: isFocused) { _, focused in
      onFocusChanged(focused)
    }
    .accessibilityElement(children: .contain)
  }

  private func actionButton(_ action: FeedbackAction) -> some View {
    HaruButton(verbatim: action.title) { onAction(action) }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .fixedSize()
  }

  @ViewBuilder
  private var leadingIndicator: some View {
    if toast.progress != nil {
      ProgressView()
        .controlSize(.small)
        .frame(width: 14, height: 14)
        .accessibilityHidden(true)
    } else {
      Image(systemName: toast.symbol)
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(ToastStyle.iconColor(for: toast.severity))
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
  }
}
