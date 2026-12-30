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

  @Environment(\.haruAccent) private var accent

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      #if os(macOS)
      let focus = autoFocus
      #else
      // Keep the day grid visible until the user asks for the keyboard.
      let focus = false
      #endif
      PopoverField(text: $text, placeholder: String(localized: "Type a date…"),
        label: String(localized: "Date"), search: true, autoFocus: focus, submit: onCommit)

      if let errorMessage {
        Text(errorMessage)
          .font(HaruTypography.supporting)
          .foregroundStyle(HaruColors.validationError)
          .padding(.horizontal, 2)
      } else if let preview = parsedPreview {
        let title = HaruDateInputParser.displayLabel(for: preview.date,
          includeTime: includeTime || preview.hasTime, calendar: calendar)
        let fullDate = formattedFullDate(preview.date)
        NativeChoice(label: String(localized: "Apply parsed date \(fullDate)"),
          title: title, subtitle: fullDate, symbol: "return", tint: accent, expand: true,
          action: { onCommitDate(preview) })
          .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius))
          .haruTooltip(fullDate)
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
