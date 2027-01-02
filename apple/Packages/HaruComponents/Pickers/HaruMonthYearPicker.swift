#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class HaruMonthYearPicker: DateSurface {
  private let calendar: Calendar
  private let visibleMonth: Date
  private let referenceDate: Date
  private let onSelectMonth: (Date) -> Void
  private var displayedYear: Int
  private let grid = CalendarButtons.Grid(frame: .zero)
  private lazy var previous = CalendarCommandButton(String(localized: "Previous year"), symbol: "chevron.backward") { [weak self] in self?.step(-1) }
  private lazy var nextButton = CalendarCommandButton(String(localized: "Next year"), symbol: "chevron.forward") { [weak self] in self?.step(1) }
  private let year = CalendarCommandButton("") {}
  private let today: CalendarCommandButton
  private let size = HaruCalendarMetrics.headerButtonSize

  init(calendar: Calendar, visibleMonth: Date, referenceDate: Date = Date(), onSelectMonth: @escaping (Date) -> Void,
       onReturnToCurrentMonth: @escaping () -> Void) {
    self.calendar = calendar
    self.visibleMonth = visibleMonth
    self.referenceDate = referenceDate
    self.onSelectMonth = onSelectMonth
    displayedYear = calendar.component(.year, from: visibleMonth)
    today = CalendarCommandButton(String(localized: "Back to current month"), invoke: onReturnToCurrentMonth)
    super.init(frame: .zero)
    year.isEnabled = false
    addSubview(previous)
    addSubview(year)
    addSubview(nextButton)
    addSubview(grid)
    addSubview(today)
    step(0)
  }
  required init?(coder: NSCoder) { nil }
  private func step(_ delta: Int) {
    displayedYear += delta
    year.label(String(displayedYear), tint: HaruColors.textPrimary)
    let symbols = calendar.shortStandaloneMonthSymbols.count == 12 ? calendar.shortStandaloneMonthSymbols : calendar.shortMonthSymbols
    let items = (1...12).map { index -> CalendarButtons.Item in
      let label = symbols.indices.contains(index - 1) ? symbols[index - 1] : String(index)
      let date = CalendarMonth.month(year: displayedYear, month: index, calendar: calendar)
      return CalendarButtons.Item(title: label, label: label,
        selected: date?.isSameMonth(as: visibleMonth) == true, current: date?.isSameMonth(as: referenceDate) == true) { [onSelectMonth] in
          if let date { onSelectMonth(date.date) }
        }
    }
    let model = CalendarButtons(columns: 4, height: HaruCalendarMetrics.dayCellHeight + 2, gap: 4, items: items)
    grid.apply(model, accent: HaruColors.nativeAccent, fill: HaruColors.nativeAccent, enabled: true, rightToLeft: rtl)
  }
  #if os(macOS)
    private var rtl: Bool { userInterfaceLayoutDirection == .rightToLeft }
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); arrange() }
  #else
    private var rtl: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
    override func layoutSubviews() { super.layoutSubviews(); arrange() }
  #endif
  override var intrinsicContentSize: CGSize {
    CGSize(width: HaruCalendarMetrics.popoverWidth, height: grid.intrinsicContentSize.height + size * 2 + 16)
  }
  private func arrange() {
    previous.frame = CGRect(x: rtl ? bounds.width - size : 0, y: 0, width: size, height: size)
    nextButton.frame = CGRect(x: rtl ? 0 : bounds.width - size, y: 0, width: size, height: size)
    year.frame = CGRect(x: size, y: 0, width: max(0, bounds.width - 2 * size), height: size)
    grid.frame = CGRect(x: 0, y: size + 8, width: bounds.width, height: grid.intrinsicContentSize.height)
    today.frame = CGRect(x: 0, y: grid.frame.maxY + 8, width: bounds.width, height: size)
  }
}
