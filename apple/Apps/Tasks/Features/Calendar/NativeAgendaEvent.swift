#if TASKS
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(macOS)
import AppKit
private typealias AgendaFont = NSFont
private typealias AgendaColor = NSColor
#else
import UIKit
private typealias AgendaFont = UIFont
private typealias AgendaColor = UIColor
#endif

/// Read-only events have the same layout as linked tasks but no button trait.
struct NativeAgendaEvent {
  let event: AppleCalendar.Appointment
  let accent: HaruColors.Native
  let open: (() -> Void)?

  private var times: [String] {
    event.allDay ? [String(localized: "All day")] :
      [event.start, event.end].map { $0.formatted(date: .omitted, time: .shortened) }
  }
  private var description: String { (times + [event.title, event.calendar]).joined(separator: ", ") }

  private func text(_ string: String, size: CGFloat, color: HaruColors.Native, time: Bool = false,
                    medium: Bool = false) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    let weight: AgendaFont.Weight = medium ? .medium : .regular
    let font = time ? AgendaFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                    : AgendaFont.systemFont(ofSize: size, weight: weight)
    return NSAttributedString(string: string, attributes: [
      .font: font, .foregroundColor: color, .paragraphStyle: style
    ])
  }

  func measure(_ width: CGFloat, draw: Bool = false, rtl: Bool = false) -> CGSize {
    let title = text(event.title, size: 12.5, color: HaruColors.textPrimary, medium: true)
    let source = text(event.calendar, size: 10.5, color: HaruColors.textSecondary)
    let stamps = times.enumerated().map { index, time in
      text(time, size: index == 0 ? 11 : 10, color: HaruColors.textSecondary, time: true, medium: index == 0)
    }
    let column = max(52, ceil(stamps.map { $0.size().width }.max() ?? 0))
    let available = max(1, width - column - 19)
    let lines = title.boundingRect(with: CGSize(width: available, height: 100), options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    let titleHeight = min(ceil(lines.height), ceil(title.size().height) * 2)
    let height = max(30, titleHeight + 2 + ceil(source.size().height))
    if draw {
      var y: CGFloat = 0
      for stamp in stamps {
        stamp.draw(at: CGPoint(x: rtl ? width - column : column - stamp.size().width, y: y))
        y += ceil(stamp.size().height) + 1
      }
      let x: CGFloat = rtl ? 0 : column + 19
      title.draw(with: CGRect(x: x, y: 0, width: available, height: titleHeight), options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
      source.draw(in: CGRect(x: x, y: titleHeight + 2, width: available, height: ceil(source.size().height)))
      accent.withAlphaComponent(0.8).setFill()
      let stripe = CGRect(x: rtl ? width - column - 11 : column + 8, y: 1, width: 3, height: height - 2)
      #if os(macOS)
      NSBezierPath(roundedRect: stripe, xRadius: 1.5, yRadius: 1.5).fill()
      #else
      UIBezierPath(roundedRect: stripe, cornerRadius: 1.5).fill()
      #endif
    }
    return CGSize(width: width, height: height)
  }
}

#if os(macOS)
extension NativeAgendaEvent {
  final class Row: NSButton {
    var model: NativeAgendaEvent?
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: CGRect) {
      _ = model?.measure(bounds.width, draw: true, rtl: userInterfaceLayoutDirection == .rightToLeft)
    }
    @objc func activate() { model?.open?() }
    override func hitTest(_ point: CGPoint) -> NSView? { model?.open == nil ? nil : super.hitTest(point) }
  }
  @MainActor func makeRow() -> Row {
    let row = Row(frame: .zero)
    row.isBordered = false
    row.target = row
    row.action = #selector(Row.activate)
    row.model = self
    row.isEnabled = open != nil
    row.setAccessibilityRole(open == nil ? .staticText : .button)
    row.setAccessibilityLabel(description)
    row.needsDisplay = true
    return row
  }
}
#else
extension NativeAgendaEvent {
  final class Row: UIControl {
    var model: NativeAgendaEvent?
    override func draw(_ rect: CGRect) {
      _ = model?.measure(bounds.width, draw: true, rtl: effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }
    @objc func activate() { model?.open?() }
  }
  @MainActor func makeRow() -> Row {
    let row = Row()
    row.isOpaque = false
    row.contentMode = .redraw
    row.isAccessibilityElement = true
    row.addTarget(row, action: #selector(Row.activate), for: .touchUpInside)
    row.model = self
    row.isUserInteractionEnabled = open != nil
    row.accessibilityTraits = open == nil ? .staticText : .button
    row.accessibilityLabel = description
    row.setNeedsDisplay()
    return row
  }
}
#endif
#endif
