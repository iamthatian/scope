import SwiftUI

/// Menu-row style quick-date presets with actual resolved dates aligned on the right.
struct HaruDatePresets: View {
  let presets: [HaruDatePreset]
  let selectedDate: Date?
  let referenceDate: Date
  let calendar: Calendar
  let allowedDates: ClosedRange<Date>?
  let onSelect: (Date) -> Void

  @Environment(\.haruAccent) private var accent

  var body: some View {
    VStack(spacing: 1) {
      ForEach(presets) { preset in
        if let resolved = preset.resolve(referenceDate, calendar), isAllowed(resolved) {
          let isSelected = selectedDate.map { calendar.isDate($0, inSameDayAs: resolved) } ?? false
          HaruHoverRow(id: preset.id) { isHovered in
            Button {
              onSelect(resolved)
            } label: {
              HStack(spacing: HaruMetrics.iconTextSpacing) {
                Image(systemName: preset.systemImage)
                  .font(.system(size: HaruMetrics.smallIconSize + 1, weight: .medium))
                  .foregroundStyle(isSelected ? accent : HaruColors.textSecondary)
                  .frame(width: 16)
                  .accessibilityHidden(true)

                Text(preset.title)
                  .font(isSelected ? HaruTypography.compactControlMedium : HaruTypography.compactControl)
                  .foregroundStyle(isSelected ? accent : HaruColors.textPrimary)

                Spacer(minLength: 8)

                Text(shortDateLabel(for: resolved))
                  .font(HaruTypography.supporting.monospacedDigit())
                  .foregroundStyle(HaruColors.textTertiary)
              }
              .padding(.horizontal, 8)
              .frame(height: HaruCalendarMetrics.presetRowHeight)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(
                RoundedRectangle(cornerRadius: HaruMetrics.cornerRadius, style: .continuous)
                  .fill(isHovered ? HaruColors.surfaceHover : Color.clear)
              )
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .haruTooltip(preset.title)
          }
          .accessibilityLabel("\(preset.title), \(shortDateLabel(for: resolved))")
          .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
      }
    }
  }

  private func isAllowed(_ date: Date) -> Bool {
    guard let allowedDates else { return true }
    let day = calendar.startOfDay(for: date)
    let lower = calendar.startOfDay(for: allowedDates.lowerBound)
    let upper = calendar.startOfDay(for: allowedDates.upperBound)
    return day >= lower && day <= upper
  }

  private func shortDateLabel(for date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.locale = calendar.locale ?? .current
    formatter.timeZone = calendar.timeZone
    if calendar.isDate(date, equalTo: referenceDate, toGranularity: .year) {
      formatter.setLocalizedDateFormatFromTemplate("MMMd")
    } else {
      formatter.setLocalizedDateFormatFromTemplate("yMMMd")
    }
    return formatter.string(from: date)
  }
}
