#if TASKS
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Symbol-only actions also appear in dense contexts such as the day agenda.
struct TaskRowSymbol {
  let name: String
  let label: String
  let size: CGFloat
  let tint: HaruColors.Native
  var minimum = CGSize.zero
  let action: () -> Void
  @MainActor func makeControl() -> CalendarCommandButton {
    let button = CalendarCommandButton(label, symbol: name, invoke: action)
    button.color(tint)
    #if os(macOS)
      button.image = button.image?.withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    #else
      button.setPreferredSymbolConfiguration(.init(pointSize: size), forImageIn: .normal)
    #endif
    button.frame.size = CGSize(width: max(size, minimum.width), height: max(size, minimum.height))
    return button
  }
}

struct AgendaTitle {
  let name: String
  let current: Bool
  let due: Bool
  var size: CGFloat = 12.5
  let open: () -> Void
  private var badge: String { String(localized: "Due") }
  private var accessibility: String { due ? name + ", " + badge : name }
}

#if os(macOS)
import AppKit

@MainActor extension AgendaTitle {
  final class Control: NSButton {
    var open: (() -> Void)?
    @objc func activate() { open?() }
    var badge: NSAttributedString?
    var text = NSAttributedString()
    var badgeWidth: CGFloat { badge.map { ceil($0.size().width) + 10 } ?? 0 }
    override func draw(_ dirtyRect: NSRect) {
      let rtl = userInterfaceLayoutDirection == .rightToLeft
      let reserve = badge == nil ? 0 : badgeWidth + 6
      let width = max(0, bounds.width - reserve)
      let height = ceil(text.size().height)
      text.draw(with: CGRect(x: rtl ? reserve : 0, y: bounds.midY - height / 2, width: width, height: height),
        options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
      if let badge {
        let h = ceil(badge.size().height) + 2
        let rect = CGRect(x: rtl ? 0 : bounds.width - badgeWidth, y: bounds.midY - h/2, width: badgeWidth, height: h)
        HaruColors.statusWaiting.withAlphaComponent(0.12).setFill()
        NSBezierPath(roundedRect: rect, xRadius: h/2, yRadius: h/2).fill()
        badge.draw(at: CGPoint(x: rect.minX + 5, y: rect.minY + 1))
      }
    }
  }
  func makeControl() -> Control {
    let button = Control(frame: .zero)
    button.isBordered = false
    button.target = button
    button.action = #selector(Control.activate)
    return button
  }
  func configure(_ button: Control, enabled: Bool) {
    button.open = open
    button.isEnabled = enabled
    button.setAccessibilityLabel(accessibility)
    button.text = NSAttributedString(string: name, attributes: [
      .font: NSFont.systemFont(ofSize: size, weight: current ? .semibold : .regular), .foregroundColor: NSColor.labelColor])
    button.badge = due ? NSAttributedString(string: badge, attributes: [
      .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: HaruColors.statusWaiting]) : nil
    button.needsDisplay = true
  }
  func width(_ nsView: Control) -> CGFloat {
    let size = nsView.text.size()
    let width = ceil(size.width) + (due ? nsView.badgeWidth + 6 : 0)
    return width
  }
}
#elseif os(iOS)
import UIKit

@MainActor extension AgendaTitle {
  final class Control: UIControl {
    var open: (() -> Void)?
    let name = UILabel(), badge = UILabel()
    var badgeWidth: CGFloat { badge.isHidden ? 0 : ceil(badge.intrinsicContentSize.width) + 10 }
    override init(frame: CGRect) {
      super.init(frame: frame)
      badge.font = .systemFont(ofSize: 10, weight: .semibold)
      badge.textAlignment = .center
      badge.textColor = HaruColors.statusWaiting
      badge.backgroundColor = badge.textColor.withAlphaComponent(0.12)
      badge.clipsToBounds = true
      addSubview(name)
      addSubview(badge)
      isAccessibilityElement = true
      accessibilityTraits = .button
      addTarget(self, action: #selector(activate), for: .touchUpInside)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func activate() { open?() }
    override func layoutSubviews() {
      super.layoutSubviews()
      let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let reserve = badge.isHidden ? 0 : badgeWidth + 6
      name.frame = CGRect(x: rtl ? reserve : 0, y: 0, width: max(0, bounds.width - reserve), height: bounds.height)
      let h = ceil(badge.font.lineHeight) + 2
      badge.frame = CGRect(x: rtl ? 0 : bounds.width - badgeWidth, y: bounds.midY - h/2, width: badgeWidth, height: h)
      badge.layer.cornerRadius = h/2
    }
  }
  func makeControl() -> Control { Control() }
  func configure(_ view: Control, enabled: Bool) {
    view.open = open
    view.isEnabled = enabled
    view.name.font = .systemFont(ofSize: size, weight: current ? .semibold : .regular)
    view.name.text = name
    view.badge.text = badge
    view.badge.isHidden = !due
    view.accessibilityLabel = accessibility
    view.setNeedsLayout()
  }
  func width(_ uiView: Control) -> CGFloat {
    let size = uiView.name.intrinsicContentSize
    let width = ceil(size.width) + (due ? uiView.badgeWidth + 6 : 0)
    return width
  }
}
#endif
#endif
