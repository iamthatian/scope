import SwiftUI

/// Individual day cell button in `HaruCalendarGrid`.
/// Keeps Today, Selected, Range, Hover, Keyboard Focus, and Disabled visually distinct.
struct HaruCalendarDayCell: View {
  let day: CalendarDay
  let calendar: Calendar
  var isHovered: Bool = false
  let onHoverChanged: (Bool) -> Void
  let onSelect: () -> Void

  @Environment(\.haruAccent) private var accent
  @Environment(\.haruPrimaryFill) private var primaryFill
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var isEndpoint: Bool {
    day.isSelected || day.isRangeStart || day.isRangeEnd
  }

  private var foregroundColor: Color {
    if day.isDisabled {
      return HaruColors.textTertiary.opacity(0.45)
    }
    if isEndpoint {
      return HaruColors.onPrimaryAction
    }
    if day.isToday {
      return accent
    }
    if day.isOutsideMonth {
      return HaruColors.textTertiary
    }
    return HaruColors.textPrimary
  }

  private var backgroundFill: Color {
    if day.isDisabled {
      return .clear
    }
    if isEndpoint {
      return primaryFill
    }
    if day.isInSelectedRange {
      return accent.opacity(0.14)
    }
    if isHovered {
      return HaruColors.surfaceHover
    }
    if day.isToday {
      return accent.opacity(0.10)
    }
    return .clear
  }

  private var accessibilityDateLabel: String {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = calendar.locale ?? .current
    formatter.timeZone = calendar.timeZone
    formatter.dateStyle = .full
    formatter.timeStyle = .none
    return formatter.string(from: day.date)
  }

  private var accessibilityValueText: String {
    var parts: [String] = []
    if day.isToday { parts.append("Today") }
    if day.isRangeStart { parts.append("Range start") }
    if day.isRangeEnd { parts.append("Range end") }
    if day.isOutsideMonth { parts.append("Outside current month") }
    return parts.joined(separator: ", ")
  }

  var body: some View {
    Button(action: onSelect) {
      VStack(spacing: 1.5) {
        Text("\(day.dayNumber)")
          .font((isEndpoint || day.isToday) ? HaruCalendarMetrics.dayFontMedium : HaruCalendarMetrics.dayFont)
          .foregroundStyle(foregroundColor)
          .lineLimit(1)

        if let decoration = day.decoration, decoration.dotCount > 0 {
          HStack(spacing: 2) {
            ForEach(0..<decoration.dotCount, id: \.self) { _ in
              Circle()
                .fill(dotColor(for: decoration))
                .frame(
                  width: HaruCalendarMetrics.decorationDotSize,
                  height: HaruCalendarMetrics.decorationDotSize
                )
            }
          }
          .accessibilityHidden(true)
        }
      }
      .frame(maxWidth: .infinity)
      .frame(height: HaruCalendarMetrics.dayCellHeight)
      .background(
        RoundedRectangle(cornerRadius: HaruCalendarMetrics.selectionRadius, style: .continuous)
          .fill(backgroundFill)
      )
      .overlay {
        if day.isToday && !isEndpoint && !day.isDisabled {
          RoundedRectangle(cornerRadius: HaruCalendarMetrics.selectionRadius, style: .continuous)
            .strokeBorder(accent.opacity(0.45), lineWidth: 1)
        }
      }
      .overlay {
        if day.isFocused && !day.isDisabled {
          RoundedRectangle(cornerRadius: HaruCalendarMetrics.selectionRadius, style: .continuous)
            .strokeBorder(HaruColors.focusRing(accent: accent), lineWidth: HaruMetrics.focusRingWidth)
        }
      }
      .contentShape(
        RoundedRectangle(cornerRadius: HaruCalendarMetrics.selectionRadius, style: .continuous)
      )
    }
    .buttonStyle(.plain)
    .haruTooltip(accessibilityDateLabel)
    .disabled(day.isDisabled)
    #if os(macOS)
      .onHover { hovering in
        onHoverChanged(hovering)
      }
    #endif
    .animation(HaruMotion.interactive(reduceMotion: reduceMotion), value: isHovered)
    .animation(HaruMotion.selection(reduceMotion: reduceMotion), value: isEndpoint)
    .accessibilityLabel(accessibilityDateLabel)
    .accessibilityValue(accessibilityValueText)
    .accessibilityAddTraits(isEndpoint ? .isSelected : [])
  }

  private func dotColor(for decoration: CalendarDayDecoration) -> Color {
    if isEndpoint {
      return HaruColors.onDarkSurfaceStrongText
    }
    if day.isDisabled {
      return HaruColors.textTertiary.opacity(0.35)
    }
    return decoration.customColor ?? accent.opacity(day.isOutsideMonth ? 0.45 : 0.8)
  }
}
