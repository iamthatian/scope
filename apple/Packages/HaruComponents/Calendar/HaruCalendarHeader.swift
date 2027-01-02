#if os(macOS)
import AppKit
typealias CalendarButtonBase = NSButton
#else
import UIKit
typealias CalendarButtonBase = UIButton
#endif

final class CalendarCommandButton: CalendarButtonBase {
  private let invoke: () -> Void
  init(_ name: String, symbol: String? = nil, invoke: @escaping () -> Void) {
    self.invoke = invoke
    super.init(frame: .zero)
    #if os(macOS)
      isBordered = false
      bezelStyle = .inline
      target = self
      action = #selector(performAction)
      toolTip = name
      setAccessibilityLabel(name)
      font = HaruCalendarMetrics.monthTitleFont
      if let symbol { image = NSImage(systemSymbolName: symbol, accessibilityDescription: name) }
      else { title = name }
      wantsLayer = true
      layer?.cornerRadius = 6
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited], owner: self))
    #else
      accessibilityLabel = name
      if let symbol { setImage(UIImage(systemName: symbol), for: .normal) }
      else { setTitle(name, for: .normal) }
      titleLabel?.font = HaruCalendarMetrics.monthTitleFont
      addTarget(self, action: #selector(performAction), for: .touchUpInside)
      isPointerInteractionEnabled = true
    #endif
  }
  required init?(coder: NSCoder) { nil }
  @objc private func performAction() { invoke() }
  #if os(macOS)
    override func mouseEntered(with event: NSEvent) { layer?.backgroundColor = HaruColors.surfaceHover.cgColor }
    override func mouseExited(with event: NSEvent) { layer?.backgroundColor = nil }
  #endif
  func label(_ text: String, tint: DateColor) {
    #if os(macOS)
      title = text
      contentTintColor = tint
      setAccessibilityLabel(text)
    #else
      setTitle(text, for: .normal)
      setTitleColor(tint, for: .normal)
      accessibilityLabel = text
    #endif
  }
  func color(_ tint: DateColor) {
    #if os(macOS)
      contentTintColor = tint
    #else
      tintColor = tint
    #endif
  }
}

final class HaruCalendarHeader: DateSurface {
  enum Action { case toggle, previous, today, next }
  private let monthButton: CalendarCommandButton
  private let controls: [CalendarCommandButton]
  init(_ perform: @escaping (Action) -> Void) {
    monthButton = CalendarCommandButton("") { perform(.toggle) }
    controls = [
      CalendarCommandButton(String(localized: "Previous month"), symbol: "chevron.backward") { perform(.previous) },
      CalendarCommandButton(String(localized: "Today"), symbol: "circle.fill") { perform(.today) },
      CalendarCommandButton(String(localized: "Next month"), symbol: "chevron.forward") { perform(.next) }
    ]
    super.init(frame: .zero)
    addSubview(monthButton)
    for item in controls { addSubview(item); item.color(HaruColors.textSecondary) }
  }
  required init?(coder: NSCoder) { nil }
  func configure(month: CalendarMonth, picking: Bool, today: Date) {
    monthButton.label(month.title + (picking ? "  ⌃" : "  ⌄"), tint: HaruColors.textPrimary)
    controls[1].color(month.isSameMonth(as: today) ? HaruColors.textTertiary.withAlphaComponent(0.45) : HaruColors.nativeAccent)
  }
  private func arrange(_ rtl: Bool) {
    let size = HaruCalendarMetrics.headerButtonSize
    let remaining = max(0, bounds.width - 3 * (size + 4))
    monthButton.frame = CGRect(x: rtl ? bounds.width - remaining : 0, y: 0, width: remaining, height: size)
    for (index, item) in controls.enumerated() {
      let x = remaining + 4 + CGFloat(index) * (size + 4)
      item.frame = CGRect(x: rtl ? bounds.width - x - size : x, y: 0, width: size, height: size)
    }
  }
  #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); arrange(userInterfaceLayoutDirection == .rightToLeft) }
  #else
    override func layoutSubviews() { super.layoutSubviews(); arrange(effectiveUserInterfaceLayoutDirection == .rightToLeft) }
  #endif
}
