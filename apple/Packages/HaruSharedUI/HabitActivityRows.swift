#if TASKS
import SwiftUI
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
struct HabitActivityRows {
  let entries: ArraySlice<HabitCheckIn>
  let habit: HabitDefinition?

  private func summary(_ entry: HabitCheckIn) -> String {
    if habit?.goal(on: entry.day)?.unit == .minutes { return String(localized: "\(entry.amount) min") }
    if entry.amount == 1 { return String(localized: "Checked in") }
    return String(localized: "\(entry.amount) check-ins")
  }

  @MainActor private func label() -> ActivityLabel {
    #if os(macOS)
    let label = NSTextField(wrappingLabelWithString: "")
    label.font = .preferredFont(forTextStyle: .callout)
    label.textColor = .secondaryLabelColor
    #else
    let label = UILabel()
    label.font = .preferredFont(forTextStyle: .callout)
    label.adjustsFontForContentSizeCategory = true
    label.numberOfLines = 0
    label.textColor = .secondaryLabel
    #endif
    return label
  }

  // Rebind changed rows and append the next page without reformatting
  // previous pages or disturbing the inspector's scroll position.
  final class Coordinator {
    struct Row: Equatable {
      let day: String
      let amount: Int
      let minutes: Bool
    }
    var locale: Locale?
    var rows = [Row]()
  }
  func makeCoordinator() -> Coordinator { Coordinator() }

  @MainActor func update(_ stack: ActivityStack, locale: Locale, cache: Coordinator) {
    if cache.locale != locale {
      cache.rows.removeAll()
      cache.locale = locale
    }
    var i = 0
    for entry in entries {
      let key = Coordinator.Row(day: entry.day, amount: entry.amount,
        minutes: habit?.goal(on: entry.day)?.unit == .minutes)
      if i < cache.rows.count, cache.rows[i] == key {
        i += 1
        continue
      }
      guard let date = HabitGoal.localDate(entry.day) else { continue }
      let row = (date.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(locale)), summary(entry))
      if i < cache.rows.count { cache.rows[i] = key } else { cache.rows.append(key) }
      defer { i += 1 }
      if stack.arrangedSubviews.count == i {
        #if os(macOS)
        let line = ActivityStack()
        #else
        let line = ActivityLine()
        #endif
        line.spacing = 8
        #if os(macOS)
        line.orientation = .horizontal
        line.alignment = .centerY
        #else
        line.alignment = .center
        #endif
        let day = label()
        day.setContentHuggingPriority(.defaultLow, for: .horizontal)
        day.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line.addArrangedSubview(day)
        let value = label()
        value.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        line.addArrangedSubview(value)
        stack.addArrangedSubview(line)
        #if os(macOS)
        line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        #endif
      }
      guard let line = stack.arrangedSubviews[i] as? ActivityStack,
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
    cache.rows.removeLast(cache.rows.count - i)
    while stack.arrangedSubviews.count > i {
      guard let last = stack.arrangedSubviews.last else { break }
      stack.removeArrangedSubview(last)
      last.removeFromSuperview()
    }
  }
}

#if os(macOS)
extension HabitActivityRows: NSViewRepresentable {
  func makeNSView(context: Context) -> NSStackView {
    let stack = NSStackView()
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    return stack
  }
  func updateNSView(_ stack: NSStackView, context: Context) { update(stack, locale: context.environment.locale, cache: context.coordinator) }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView stack: NSStackView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    stack.setFrameSize(CGSize(width: width, height: stack.frame.height))
    return CGSize(width: width, height: stack.fittingSize.height)
  }
}
#else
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
extension HabitActivityRows: UIViewRepresentable {
  func makeUIView(context: Context) -> UIStackView {
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 10
    return stack
  }
  func updateUIView(_ stack: UIStackView, context: Context) { update(stack, locale: context.environment.locale, cache: context.coordinator) }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView stack: UIStackView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    return stack.systemLayoutSizeFitting(CGSize(width: width, height: 0),
      withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
  }
}
#endif
#endif
