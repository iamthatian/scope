import SwiftUI

/// Interactive month header with clickable month/year title and previous, today, and next controls.
struct HaruCalendarHeader: View {
  let month: CalendarMonth
  let isPickingMonthYear: Bool
  let referenceDate: Date
  let onToggleMonthYearPicker: () -> Void
  let onPreviousMonth: () -> Void
  let onToday: () -> Void
  let onNextMonth: () -> Void

  @SwiftUI.State private var hoveredControl: String? = nil
  @Environment(\.haruAccent) private var accent

  private var isViewingCurrentMonth: Bool {
    month.isSameMonth(as: referenceDate)
  }

  var body: some View {
    HStack(spacing: 4) {
      Button(action: onToggleMonthYearPicker) {
        HStack(spacing: 4) {
          Text(month.title)
            .font(HaruCalendarMetrics.monthTitleFont)
            .foregroundStyle(HaruColors.textPrimary)
            .lineLimit(1)

          Image(systemName: isPickingMonthYear ? "chevron.up" : "chevron.down")
            .font(.system(size: HaruMetrics.smallIconSize - 1, weight: .semibold))
            .foregroundStyle(HaruColors.textTertiary)
        }
        .padding(.horizontal, 6)
        .frame(height: HaruCalendarMetrics.headerButtonSize)
        .background(
          RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
            .fill(
              hoveredControl == "title" || isPickingMonthYear
                ? HaruColors.surfaceHover
                : Color.clear
            )
        )
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .haruTooltip(isPickingMonthYear ? "Close month and year picker" : "Choose month and year")
      #if os(macOS)
        .onHover { hoveredControl = $0 ? "title" : (hoveredControl == "title" ? nil : hoveredControl) }
      #endif
      .accessibilityLabel(isPickingMonthYear ? "Close month and year picker" : "Choose month and year")
      .accessibilityValue(month.title)

      Spacer(minLength: 4)

      HStack(spacing: 2) {
        navButton(
          id: "prev",
          systemImage: "chevron.left",
          accessibilityLabel: "Previous month",
          action: onPreviousMonth
        )

        Button(action: onToday) {
          Circle()
            .fill(isViewingCurrentMonth ? HaruColors.textTertiary.opacity(0.45) : accent)
            .frame(width: 6, height: 6)
            .frame(
              width: HaruCalendarMetrics.headerButtonSize,
              height: HaruCalendarMetrics.headerButtonSize
            )
            .background(
              RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
                .fill(hoveredControl == "today" ? HaruColors.surfaceHover : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
          .onHover { hoveredControl = $0 ? "today" : (hoveredControl == "today" ? nil : hoveredControl) }
        #endif
        .haruTooltip(command: .returnToToday, placement: .top, group: "calendar-header")
        .accessibilityLabel("Return to today")

        navButton(
          id: "next",
          systemImage: "chevron.right",
          accessibilityLabel: "Next month",
          action: onNextMonth
        )
      }
    }
  }

  private func navButton(
    id: String,
    systemImage: String,
    accessibilityLabel: String,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      Image(systemName: systemImage)
        .font(.system(size: HaruMetrics.smallIconSize, weight: .semibold))
        .foregroundStyle(HaruColors.textSecondary)
        .frame(
          width: HaruCalendarMetrics.headerButtonSize,
          height: HaruCalendarMetrics.headerButtonSize
        )
        .background(
          RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
            .fill(hoveredControl == id ? HaruColors.surfaceHover : Color.clear)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    #if os(macOS)
      .onHover { hoveredControl = $0 ? id : (hoveredControl == id ? nil : hoveredControl) }
    #endif
    .accessibilityLabel(accessibilityLabel)
    .haruTooltip(accessibilityLabel, placement: .top, group: "calendar-header")
  }
}
