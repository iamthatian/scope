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

  var onMove: ((Int) -> Void)? = nil
  @SwiftUI.State private var isFocused = false

  var body: some View {
    PopoverField(text: $text, placeholder: placeholder, search: true, autoFocus: autoFocus,
      inline: variant == .inline, focusChanged: { isFocused = $0 }, move: onMove, escape: onEscape,
      submit: { onSubmit?() })
      .frame(minHeight: scale.minHeight)
      .overlay(alignment: .trailing) {
        if let shortcutHint, text.isEmpty && !isFocused {
          Text(shortcutHint)
            .font(HaruTypography.supporting.monospaced())
            .foregroundStyle(HaruColors.textTertiary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(HaruColors.surfaceHover, in: RoundedRectangle(cornerRadius: 4))
            .padding(.trailing, 6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
      }
  }
}
