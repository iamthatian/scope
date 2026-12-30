#if TASKS
import SwiftUI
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
  let accent: Color
  let open: (() -> Void)?

  private var times: [String] {
    event.allDay ? [String(localized: "All day")] :
      [event.start, event.end].map { $0.formatted(date: .omitted, time: .shortened) }
  }
  private var description: String { (times + [event.title, event.calendar]).joined(separator: ", ") }

  private func text(_ string: String, size: CGFloat, color: Color, time: Bool = false,
                    medium: Bool = false) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    let weight: AgendaFont.Weight = medium ? .medium : .regular
    let font = time ? AgendaFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                    : AgendaFont.systemFont(ofSize: size, weight: weight)
    return NSAttributedString(string: string, attributes: [
      .font: font, .foregroundColor: AgendaColor(color), .paragraphStyle: style
    ])
  }

  func measure(_ width: CGFloat, draw: Bool = false, rtl: Bool = false) -> CGSize {
    let title = text(event.title, size: 12.5, color: .primary, medium: true)
    let source = text(event.calendar, size: 10.5, color: .secondary)
    let stamps = times.enumerated().map { index, time in
      text(time, size: index == 0 ? 11 : 10, color: .secondary, time: true, medium: index == 0)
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
      AgendaColor(accent).withAlphaComponent(0.8).setFill()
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
extension NativeAgendaEvent: NSViewRepresentable {
  final class Row: NSButton {
    var model: NativeAgendaEvent?
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: CGRect) {
      _ = model?.measure(bounds.width, draw: true, rtl: userInterfaceLayoutDirection == .rightToLeft)
    }
    @objc func activate() { model?.open?() }
    override func hitTest(_ point: CGPoint) -> NSView? { model?.open == nil ? nil : super.hitTest(point) }
  }
  func makeNSView(context: Context) -> Row {
    let row = Row(frame: .zero)
    row.isBordered = false
    row.target = row
    row.action = #selector(Row.activate)
    return row
  }
  func updateNSView(_ row: Row, context: Context) {
    row.model = self
    row.isEnabled = context.environment.isEnabled && open != nil
    row.setAccessibilityRole(open == nil ? .staticText : .button)
    row.setAccessibilityLabel(description)
    row.needsDisplay = true
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: Row, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    return measure(width)
  }
}
#else
extension NativeAgendaEvent: UIViewRepresentable {
  final class Row: UIControl {
    var model: NativeAgendaEvent?
    override func draw(_ rect: CGRect) {
      _ = model?.measure(bounds.width, draw: true, rtl: effectiveUserInterfaceLayoutDirection == .rightToLeft)
    }
    @objc func activate() { model?.open?() }
  }
  func makeUIView(context: Context) -> Row {
    let row = Row()
    row.isOpaque = false
    row.contentMode = .redraw
    row.isAccessibilityElement = true
    row.addTarget(row, action: #selector(Row.activate), for: .touchUpInside)
    return row
  }
  func updateUIView(_ row: Row, context: Context) {
    row.model = self
    row.isUserInteractionEnabled = context.environment.isEnabled && open != nil
    row.accessibilityTraits = open == nil ? .staticText : .button
    row.accessibilityLabel = description
    row.setNeedsDisplay()
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Row, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    return measure(width)
  }
}
#endif
#endif
