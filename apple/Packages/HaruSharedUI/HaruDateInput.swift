import SwiftUI

/// Compact natural-language date input with short placeholder, live parsed preview,
/// auto-focus on macOS, and Korean/CJK IME safety.
struct HaruDateInput: View {
  @Binding var text: String
  let parsedPreview: HaruParsedDate?
  let errorMessage: String?
  let calendar: Calendar
  let includeTime: Bool
  var autoFocus: Bool = true
  let onCommit: () -> Void
  let onCommitDate: (HaruParsedDate) -> Void

  @FocusState private var isFocused: Bool
  @SwiftUI.State private var isHovered = false
  @SwiftUI.State private var isPreviewHovered = false
  @Environment(\.haruAccent) private var accent

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: HaruMetrics.iconTextSpacing) {
        Image(systemName: "magnifyingglass")
          .font(.system(size: HaruMetrics.smallIconSize + 1))
          .foregroundStyle(isFocused ? HaruColors.textSecondary : HaruColors.textTertiary)
          .accessibilityHidden(true)

        TextField(
          "Date",
          text: $text,
          prompt: Text("Type a date…")
            .foregroundStyle(HaruColors.textTertiary)
        )
        .textFieldStyle(.plain)
        .font(HaruTypography.compactControl)
        .foregroundStyle(HaruColors.textPrimary)
        .focused($isFocused)
        .onSubmit {
          guard !HaruIMEState.hasMarkedText else { return }
          onCommit()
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
          .haruTooltip(String(localized: "Clear date input"))
          .accessibilityLabel("Clear date input")
        }
      }
      .haruInputChrome(
        variant: .subtle,
        scale: .compact,
        isFocused: isFocused,
        isHovered: isHovered,
        validation: errorMessage.map { .error($0) } ?? .valid
      )
      .onTapGesture {
        isFocused = true
      }
      #if os(macOS)
        .onHover { isHovered = $0 }
        .onAppear {
          if autoFocus {
            DispatchQueue.main.async {
              isFocused = true
            }
          }
        }
      #endif

      if let errorMessage {
        Text(errorMessage)
          .font(HaruTypography.supporting)
          .foregroundStyle(HaruColors.validationError)
          .padding(.horizontal, 2)
      } else if let preview = parsedPreview {
        Button {
          onCommitDate(preview)
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "return")
              .font(.system(size: HaruMetrics.smallIconSize - 1, weight: .medium))
              .foregroundStyle(accent)
              .accessibilityHidden(true)

            Text(
              HaruDateInputParser.displayLabel(
                for: preview.date,
                includeTime: includeTime || preview.hasTime,
                calendar: calendar
              )
            )
            .font(HaruTypography.compactControlMedium)
            .foregroundStyle(HaruColors.textPrimary)
            .lineLimit(1)

            Spacer(minLength: 4)

            Text(formattedFullDate(preview.date))
              .font(HaruTypography.supporting.monospacedDigit())
              .foregroundStyle(HaruColors.textTertiary)
              .lineLimit(1)
          }
          .padding(.horizontal, 8)
          .frame(height: HaruCalendarMetrics.presetRowHeight)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
              .fill(isPreviewHovered ? HaruColors.surfaceHover : accent.opacity(0.08))
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .haruTooltip(formattedFullDate(preview.date))
        #if os(macOS)
          .onHover { isPreviewHovered = $0 }
        #endif
        .accessibilityLabel("Apply parsed date \(formattedFullDate(preview.date))")
      }
    }
  }

  private func formattedFullDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = calendar.locale ?? .current
    formatter.timeZone = calendar.timeZone
    formatter.setLocalizedDateFormatFromTemplate("yMMMd")
    return formatter.string(from: date)
  }
}
