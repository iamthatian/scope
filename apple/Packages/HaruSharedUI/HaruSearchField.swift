import SwiftUI

/// Dedicated search input shared across global search, popovers, reference pickers,
/// tag pickers, mood pickers, and command palettes.
struct HaruSearchField: View {
  @Binding var text: String
  var placeholder: String = "Search…"
  var shortcutHint: String? = nil
  var variant: HaruInputVariant = .subtle
  var scale: HaruControlScale = .compact
  var autoFocus: Bool = false
  var onSubmit: (() -> Void)? = nil
  var onEscape: (() -> Void)? = nil

  @FocusState private var isFocused: Bool
  @SwiftUI.State private var isHovered = false

  var body: some View {
    HStack(spacing: HaruMetrics.iconTextSpacing) {
      Image(systemName: "magnifyingglass")
        .font(.system(size: HaruMetrics.smallIconSize + 1, weight: .medium))
        .foregroundStyle(isFocused ? HaruColors.textSecondary : HaruColors.textTertiary)
        .accessibilityHidden(true)

      TextField(
        placeholder,
        text: $text,
        prompt: Text(placeholder).foregroundStyle(HaruColors.textTertiary)
      )
      .textFieldStyle(.plain)
      .font(scale.font)
      .foregroundStyle(HaruColors.textPrimary)
      .focused($isFocused)
      .onSubmit {
        guard !HaruIMEState.hasMarkedText else { return }
        onSubmit?()
      }
      .onKeyPress(.escape) {
        guard !HaruIMEState.hasMarkedText else { return .ignored }
        if !text.isEmpty {
          text = ""
          return .handled
        }
        if let onEscape {
          onEscape()
          return .handled
        }
        return .ignored
      }

      if !text.isEmpty {
        Button {
          text = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
            .font(.system(size: HaruMetrics.smallIconSize + 1))
            .foregroundStyle(HaruColors.textTertiary)
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Clear search"))
        .accessibilityLabel("Clear search")
      } else if let shortcutHint, !isFocused {
        Text(shortcutHint)
          .font(HaruTypography.supporting.monospaced())
          .foregroundStyle(HaruColors.textTertiary)
          .padding(.horizontal, 5)
          .padding(.vertical, 2)
          .background(
            HaruColors.surfaceHover,
            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
          )
          .accessibilityHidden(true)
      }
    }
    .haruInputChrome(
      variant: variant,
      scale: scale,
      isFocused: isFocused,
      isHovered: isHovered
    )
    .onTapGesture {
      isFocused = true
    }
    .onAppear {
      if autoFocus {
        isFocused = true
      }
    }
    #if os(macOS)
      .onHover { isHovered = $0 }
    #endif
  }
}
