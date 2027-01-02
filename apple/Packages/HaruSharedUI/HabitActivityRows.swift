#if TASKS
import Foundation
#if os(macOS)
import AppKit
typealias ActivityStack = NSStackView
private typealias ActivityLabel = NSTextField
#else
import UIKit
typealias ActivityStack = UIStackView
private typealias ActivityLabel = UILabel
#endif

/// The inspector owns scrolling. Grow its document by one page at a time.
/// Rebinds changed rows and appends the next page without reformatting
/// previous pages or disturbing the scroll position.
final class HabitActivityRowsView: ActivityStack {
  private struct RowKey: Equatable {
    let day: String
    let amount: Int
    let minutes: Bool
  }

  private var cachedLocale: Locale?
  private var cachedRows = [RowKey]()

  init() {
    super.init(frame: .zero)
    #if os(macOS)
    orientation = .vertical
    alignment = .leading
    spacing = 10
    #else
    axis = .vertical
    alignment = .fill
    spacing = 10
    #endif
  }

  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { super.init(coder: coder) }
  #endif

  private func summary(_ entry: HabitCheckIn, habit: HabitDefinition?) -> String {
    if habit?.goal(on: entry.day)?.unit == .minutes { return String(localized: "\(entry.amount) min") }
    if entry.amount == 1 { return String(localized: "Checked in") }
    return String(localized: "\(entry.amount) check-ins")
  }

  private func makeLabel() -> ActivityLabel {
    #if os(macOS)
    let label = NSTextField(wrappingLabelWithString: "")
    label.font = .preferredFont(forTextStyle: .callout)
    label.textColor = HaruColors.textSecondary
    #else
    let label = UILabel()
    label.font = .preferredFont(forTextStyle: .callout)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.textColor = HaruColors.textSecondary
    #endif
    return label
  }

  func update(entries: ArraySlice<HabitCheckIn>, habit: HabitDefinition?, locale: Locale = .current) {
    if cachedLocale != locale {
      cachedRows.removeAll()
      cachedLocale = locale
    }
    var i = 0
    for entry in entries {
      let key = RowKey(day: entry.day, amount: entry.amount,
        minutes: habit?.goal(on: entry.day)?.unit == .minutes)
      if i < cachedRows.count, cachedRows[i] == key {
        i += 1
        continue
      }
      guard let date = HabitGoal.localDate(entry.day) else { continue }
      let row = (date.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(locale)), summary(entry, habit: habit))
      if i < cachedRows.count { cachedRows[i] = key } else { cachedRows.append(key) }
      defer { i += 1 }
      if arrangedSubviews.count == i {
        #if os(macOS)
        let line = ActivityStack()
        line.orientation = .horizontal
        line.alignment = .centerY
        #else
        let line = ActivityLine()
        line.alignment = .center
        #endif
        line.spacing = 8
        let day = makeLabel()
        day.setContentHuggingPriority(.defaultLow, for: .horizontal)
        day.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line.addArrangedSubview(day)
        let value = makeLabel()
        value.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        line.addArrangedSubview(value)
        addArrangedSubview(line)
        #if os(macOS)
        line.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        #endif
      }
      guard let line = arrangedSubviews[i] as? ActivityStack,
        let day = line.arrangedSubviews.first as? ActivityLabel,
        let value = line.arrangedSubviews.last as? ActivityLabel else { continue }
      #if os(macOS)
      day.stringValue = row.0
      value.stringValue = row.1
      #else
      day.text = row.0
      value.text = row.1
      line.isAccessibilityElement = true
      line.accessibilityLabel = row.0
      line.accessibilityValue = row.1
      #endif
    }
    cachedRows.removeLast(cachedRows.count - i)
    while arrangedSubviews.count > i {
      guard let last = arrangedSubviews.last else { break }
      removeArrangedSubview(last)
      last.removeFromSuperview()
    }
  }
}

#if !os(macOS)
private final class ActivityLine: UIStackView {
  override func didMoveToWindow() {
    super.didMoveToWindow()
    updateAxis()
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (line: ActivityLine, _) in
      line.updateAxis()
    }
  }
  required init(coder: NSCoder) { super.init(coder: coder) }

  private func updateAxis() {
    let vertical = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    if vertical != (axis == .vertical) {
      axis = vertical ? .vertical : .horizontal
      alignment = vertical ? .leading : .center
    }
  }
}
#endif
#endif
