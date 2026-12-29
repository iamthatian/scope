import SwiftUI

/// Compact month and year selector rendered inside the same calendar surface.
/// Choosing a month updates `visibleMonth` without altering the selected date.
struct HaruMonthYearPicker: View {
  let calendar: Calendar
  let visibleMonth: Date
  let referenceDate: Date
  let onSelectMonth: (Date) -> Void
  let onReturnToCurrentMonth: () -> Void

  @SwiftUI.State private var displayedYear: Int
  @SwiftUI.State private var hoveredMonth: Int? = nil
  @SwiftUI.State private var hoveredYearButton: String? = nil
  @Environment(\.haruAccent) private var accent
  @Environment(\.haruPrimaryFill) private var primaryFill

  private let columns = Array(
    repeating: GridItem(.flexible(minimum: 0), spacing: 4),
    count: 4
  )

  init(
    calendar: Calendar,
    visibleMonth: Date,
    referenceDate: Date = Date(),
    onSelectMonth: @escaping (Date) -> Void,
    onReturnToCurrentMonth: @escaping () -> Void
  ) {
    self.calendar = calendar
    self.visibleMonth = visibleMonth
    self.referenceDate = referenceDate
    self.onSelectMonth = onSelectMonth
    self.onReturnToCurrentMonth = onReturnToCurrentMonth
    _displayedYear = SwiftUI.State(initialValue: calendar.component(.year, from: visibleMonth))
  }

  private var monthSymbols: [String] {
    let symbols = calendar.shortStandaloneMonthSymbols
    return symbols.count == 12 ? symbols : calendar.shortMonthSymbols
  }

  private var visibleYear: Int {
    calendar.component(.year, from: visibleMonth)
  }

  private var visibleMonthIndex: Int {
    calendar.component(.month, from: visibleMonth)
  }

  private var currentYear: Int {
    calendar.component(.year, from: referenceDate)
  }

  private var currentMonthIndex: Int {
    calendar.component(.month, from: referenceDate)
  }

  var body: some View {
    VStack(spacing: 8) {
      HStack {
        yearButton(id: "prev-year", systemImage: "chevron.left", label: "Previous year") {
          displayedYear -= 1
        }
        Spacer()
        Text(String(displayedYear))
          .font(HaruCalendarMetrics.monthTitleFont.monospacedDigit())
          .foregroundStyle(HaruColors.textPrimary)
        Spacer()
        yearButton(id: "next-year", systemImage: "chevron.right", label: "Next year") {
          displayedYear += 1
        }
      }

      LazyVGrid(columns: columns, spacing: 4) {
        ForEach(1...12, id: \.self) { monthIndex in
          let label = monthSymbols.indices.contains(monthIndex - 1)
            ? monthSymbols[monthIndex - 1]
            : "\(monthIndex)"
          let isSelectedMonth = displayedYear == visibleYear && monthIndex == visibleMonthIndex
          let isCurrentMonth = displayedYear == currentYear && monthIndex == currentMonthIndex
          let isHovered = hoveredMonth == monthIndex

          Button {
            if let target = CalendarMonth.month(year: displayedYear, month: monthIndex, calendar: calendar) {
              onSelectMonth(target.date)
            }
          } label: {
            Text(label)
              .font(
                (isSelectedMonth || isCurrentMonth)
                  ? HaruCalendarMetrics.dayFontMedium
                  : HaruCalendarMetrics.dayFont
              )
              .foregroundStyle(
                isSelectedMonth
                  ? HaruColors.onPrimaryAction
                  : (isCurrentMonth ? accent : HaruColors.textPrimary)
              )
              .frame(maxWidth: .infinity)
              .frame(height: HaruCalendarMetrics.dayCellHeight + 2)
              .background(
                RoundedRectangle(cornerRadius: HaruCalendarMetrics.selectionRadius, style: .continuous)
                  .fill(
                    isSelectedMonth
                      ? primaryFill
                      : (isHovered
                        ? HaruColors.surfaceHover
                        : (isCurrentMonth ? accent.opacity(0.10) : Color.clear))
                  )
              )
              .overlay {
                if isCurrentMonth && !isSelectedMonth {
                  RoundedRectangle(cornerRadius: HaruCalendarMetrics.selectionRadius, style: .continuous)
                    .strokeBorder(accent.opacity(0.45), lineWidth: 1)
                }
              }
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .haruTooltip(label)
          #if os(macOS)
            .onHover { hovering in
              hoveredMonth = hovering ? monthIndex : (hoveredMonth == monthIndex ? nil : hoveredMonth)
            }
          #endif
        }
      }

      Button(action: onReturnToCurrentMonth) {
        Text("Back to current month")
          .font(HaruTypography.supporting)
          .foregroundStyle(accent)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 5)
          .background(
            RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
              .fill(hoveredYearButton == "current" ? HaruColors.surfaceHover : Color.clear)
          )
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .haruTooltip(String(localized: "Back to current month"))
      #if os(macOS)
        .onHover { hoveredYearButton = $0 ? "current" : (hoveredYearButton == "current" ? nil : hoveredYearButton) }
      #endif
    }
    .onChange(of: visibleMonth) { _, next in
      displayedYear = calendar.component(.year, from: next)
    }
  }

  private func yearButton(
    id: String,
    systemImage: String,
    label: String,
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
            .fill(hoveredYearButton == id ? HaruColors.surfaceHover : Color.clear)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .haruTooltip(label)
    #if os(macOS)
      .onHover { hoveredYearButton = $0 ? id : (hoveredYearButton == id ? nil : hoveredYearButton) }
    #endif
    .accessibilityLabel(label)
  }
}
