import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Menu-row style quick-date presets with actual resolved dates aligned on the right.
/// Applies `allowedDates` at day granularity and keeps resolved rows in sync with the selection.
#if os(macOS)
final class HaruDatePresets: NSView {
  let presets: [HaruDatePreset]
  var selectedDate: Date? { didSet { refresh() } }
  var referenceDate: Date { didSet { refresh() } }
  var calendar: Calendar
  var allowedDates: ClosedRange<Date>?
  let onSelect: (Date) -> Void

  private struct Resolved {
    let preset: HaruDatePreset
    let date: Date
    let isSelected: Bool
  }

  private var rows = [HaruDatePresetRow]()
  private let rowSpacing: CGFloat = 1

  init(
    presets: [HaruDatePreset],
    selectedDate: Date?,
    referenceDate: Date = Date(),
    calendar: Calendar = .current,
    allowedDates: ClosedRange<Date>? = nil,
    onSelect: @escaping (Date) -> Void
  ) {
    self.presets = presets
    self.selectedDate = selectedDate
    self.referenceDate = referenceDate
    self.calendar = calendar
    self.allowedDates = allowedDates
    self.onSelect = onSelect
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    refresh()
  }

  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }
  override var intrinsicContentSize: NSSize {
    let count = CGFloat(rows.count)
    let height = count * HaruCalendarMetrics.presetRowHeight + max(0, count - 1) * rowSpacing
    return NSSize(width: NSView.noIntrinsicMetric, height: height)
  }

  override func layout() {
    super.layout()
    layoutRows()
  }

  private var resolved: [Resolved] {
    presets.compactMap { preset in
      guard let date = preset.resolve(referenceDate, calendar), isAllowed(date) else { return nil }
      let selected = selectedDate.map { calendar.isDate($0, inSameDayAs: date) } ?? false
      return Resolved(preset: preset, date: date, isSelected: selected)
    }
  }

  private func refresh() {
    rows.forEach { $0.removeFromSuperview() }
    rows.removeAll()
    for item in resolved {
      let row = HaruDatePresetRow(
        preset: item.preset,
        dateLabel: shortDateLabel(for: item.date),
        isSelected: item.isSelected,
        accent: HaruColors.accent
      ) { [weak self] in self?.onSelect(item.date) }
      addSubview(row)
      rows.append(row)
    }
    invalidateIntrinsicContentSize()
    needsLayout = true
  }

  private func layoutRows() {
    var y: CGFloat = 0
    for row in rows {
      row.frame = CGRect(x: 0, y: y, width: bounds.width, height: HaruCalendarMetrics.presetRowHeight)
      y += HaruCalendarMetrics.presetRowHeight + rowSpacing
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

private final class HaruDatePresetRow: NSButton {
  private let iconView = NSImageView()
  private let titleLabel = NSTextField(labelWithString: "")
  private let dateLabel = NSTextField(labelWithString: "")
  private let accent: NSColor
  private let isSelectedRow: Bool
  private var isHovered = false
  private var actionHandler: () -> Void

  init(preset: HaruDatePreset, dateLabel: String, isSelected: Bool, accent: NSColor, action: @escaping () -> Void) {
    self.accent = accent
    self.isSelectedRow = isSelected
    self.actionHandler = action
    super.init(frame: .zero)
    isBordered = false
    title = ""
    imagePosition = .noImage
    wantsLayer = true
    layer?.cornerRadius = HaruMetrics.cornerRadius
    target = self
    self.action = #selector(invoke)

    iconView.image = NSImage(systemSymbolName: preset.systemImage, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: HaruMetrics.smallIconSize + 1, weight: .medium))
    iconView.contentTintColor = isSelected ? accent : HaruColors.textSecondary
    iconView.setAccessibilityElement(false)
    addSubview(iconView)

    titleLabel.stringValue = preset.title
    titleLabel.font = isSelected ? HaruTypography.compactControlMedium : HaruTypography.compactControl
    titleLabel.textColor = isSelected ? accent : HaruColors.textPrimary
    titleLabel.lineBreakMode = .byTruncatingTail
    addSubview(titleLabel)

    self.dateLabel.stringValue = dateLabel
    self.dateLabel.font = HaruTypography.supporting
    self.dateLabel.textColor = HaruColors.textTertiary
    self.dateLabel.alignment = .right
    addSubview(self.dateLabel)

    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityLabel("\(preset.title), \(dateLabel)")
    setAccessibilitySelected(isSelected)
    toolTip = preset.title

    addTrackingArea(NSTrackingArea(
      rect: .zero,
      options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
      owner: self,
      userInfo: nil
    ))
    updateBackground()
  }

  required init?(coder: NSCoder) { nil }

  override var isFlipped: Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    guard !isHidden, alphaValue > 0, isEnabled else { return nil }
    return bounds.contains(convert(point, from: superview)) ? self : nil
  }

  override func layout() {
    super.layout()
    let height = bounds.height
    iconView.frame = CGRect(x: 8, y: (height - 16) / 2, width: 16, height: 16)
    let dateSize = dateLabel.intrinsicContentSize
    let dateWidth = min(max(0, bounds.width - 48), ceil(dateSize.width))
    dateLabel.frame = CGRect(x: bounds.width - 8 - dateWidth, y: (height - ceil(dateSize.height)) / 2,
      width: dateWidth, height: ceil(dateSize.height))
    let titleX = 8 + 16 + HaruMetrics.iconTextSpacing
    titleLabel.frame = CGRect(x: titleX, y: (height - ceil(titleLabel.intrinsicContentSize.height)) / 2,
      width: max(0, dateLabel.frame.minX - 8 - titleX), height: ceil(titleLabel.intrinsicContentSize.height))
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    updateBackground()
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    updateBackground()
  }

  override var isHighlighted: Bool {
    didSet { updateBackground() }
  }

  private func updateBackground() {
    layer?.backgroundColor = (isHovered || isHighlighted) ? HaruColors.surfaceHover.cgColor : NSColor.clear.cgColor
  }

  @objc private func invoke() {
    actionHandler()
  }
}
#else
final class HaruDatePresets: UIView {
  let presets: [HaruDatePreset]
  var selectedDate: Date? { didSet { refresh() } }
  var referenceDate: Date { didSet { refresh() } }
  var calendar: Calendar
  var allowedDates: ClosedRange<Date>?
  let onSelect: (Date) -> Void

  private struct Resolved {
    let preset: HaruDatePreset
    let date: Date
    let isSelected: Bool
  }

  private var rows = [HaruDatePresetRow]()
  private let rowSpacing: CGFloat = 1

  init(
    presets: [HaruDatePreset],
    selectedDate: Date?,
    referenceDate: Date = Date(),
    calendar: Calendar = .current,
    allowedDates: ClosedRange<Date>? = nil,
    onSelect: @escaping (Date) -> Void
  ) {
    self.presets = presets
    self.selectedDate = selectedDate
    self.referenceDate = referenceDate
    self.calendar = calendar
    self.allowedDates = allowedDates
    self.onSelect = onSelect
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    refresh()
  }

  required init?(coder: NSCoder) { nil }

  override var intrinsicContentSize: CGSize {
    let count = CGFloat(rows.count)
    let height = count * HaruCalendarMetrics.presetRowHeight + max(0, count - 1) * rowSpacing
    return CGSize(width: UIView.noIntrinsicMetric, height: height)
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    layoutRows()
  }

  private var resolved: [Resolved] {
    presets.compactMap { preset in
      guard let date = preset.resolve(referenceDate, calendar), isAllowed(date) else { return nil }
      let selected = selectedDate.map { calendar.isDate($0, inSameDayAs: date) } ?? false
      return Resolved(preset: preset, date: date, isSelected: selected)
    }
  }

  private func refresh() {
    rows.forEach { $0.removeFromSuperview() }
    rows.removeAll()
    for item in resolved {
      let row = HaruDatePresetRow(
        preset: item.preset,
        dateLabel: shortDateLabel(for: item.date),
        isSelected: item.isSelected,
        accent: HaruColors.accent
      ) { [weak self] in self?.onSelect(item.date) }
      addSubview(row)
      rows.append(row)
    }
    invalidateIntrinsicContentSize()
    setNeedsLayout()
  }

  private func layoutRows() {
    var y: CGFloat = 0
    for row in rows {
      row.frame = CGRect(x: 0, y: y, width: bounds.width, height: HaruCalendarMetrics.presetRowHeight)
      y += HaruCalendarMetrics.presetRowHeight + rowSpacing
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

private final class HaruDatePresetRow: UIControl {
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let dateLabel = UILabel()
  private let accent: UIColor
  private let isSelectedRow: Bool
  private var actionHandler: () -> Void

  init(preset: HaruDatePreset, dateLabel: String, isSelected: Bool, accent: UIColor, action: @escaping () -> Void) {
    self.accent = accent
    self.isSelectedRow = isSelected
    self.actionHandler = action
    super.init(frame: .zero)
    layer.cornerRadius = HaruMetrics.cornerRadius
    layer.cornerCurve = .continuous

    let config = UIImage.SymbolConfiguration(pointSize: HaruMetrics.smallIconSize + 1, weight: .medium)
    iconView.image = UIImage(systemName: preset.systemImage, withConfiguration: config)
    iconView.tintColor = isSelected ? accent : HaruColors.textSecondary
    iconView.contentMode = .scaleAspectFit
    iconView.isAccessibilityElement = false
    addSubview(iconView)

    titleLabel.text = preset.title
    titleLabel.font = isSelected ? HaruTypography.compactControlMedium : HaruTypography.compactControl
    titleLabel.textColor = isSelected ? accent : HaruColors.textPrimary
    titleLabel.lineBreakMode = .byTruncatingTail
    addSubview(titleLabel)

    self.dateLabel.text = dateLabel
    self.dateLabel.font = HaruTypography.supporting
    self.dateLabel.textColor = HaruColors.textTertiary
    self.dateLabel.textAlignment = .right
    addSubview(self.dateLabel)

    isAccessibilityElement = true
    accessibilityTraits = isSelected ? [.button, .selected] : .button
    accessibilityLabel = "\(preset.title), \(dateLabel)"
    addAction(UIAction { [weak self] _ in self?.actionHandler() }, for: .touchUpInside)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isHighlighted: Bool {
    didSet { backgroundColor = isHighlighted ? HaruColors.surfaceHover : .clear }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    let height = bounds.height
    iconView.frame = CGRect(x: 8, y: (height - 16) / 2, width: 16, height: 16)
    let dateWidth = min(max(0, bounds.width - 48), ceil(dateLabel.intrinsicContentSize.width))
    let dateHeight = ceil(dateLabel.intrinsicContentSize.height)
    dateLabel.frame = CGRect(x: bounds.width - 8 - dateWidth, y: (height - dateHeight) / 2, width: dateWidth, height: dateHeight)
    let titleX = 8 + 16 + HaruMetrics.iconTextSpacing
    let titleHeight = ceil(titleLabel.intrinsicContentSize.height)
    titleLabel.frame = CGRect(x: titleX, y: (height - titleHeight) / 2,
      width: max(0, dateLabel.frame.minX - 8 - titleX), height: titleHeight)
  }
}
#endif
