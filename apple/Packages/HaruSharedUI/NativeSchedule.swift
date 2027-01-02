#if TASKS
#if os(macOS)
import AppKit
#else
import UIKit
#endif

#if os(macOS)
import AppKit
private typealias ScheduleColor = NSColor
private typealias ScheduleFont = NSFont
private typealias SchedulePath = NSBezierPath
typealias ScheduleSurface = NSView
#else
import UIKit
private typealias ScheduleColor = UIColor
private typealias ScheduleFont = UIFont
private typealias SchedulePath = UIBezierPath
typealias ScheduleSurface = UIView
#endif

// The tracking surface and drag handles stay in the schedule coordinate
// space. A mark owns its fill, end indicators and clipped title in one view.
struct NativeMark {
  let title: String
  let tint: HaruColors.Native
  let selected: Bool
  let hovered: Bool
  let closed: Bool
  let barWidth: CGFloat?
  let leading: [String]
  let trailing: [String]
  let statusWidth: CGFloat
  let infoWidth: CGFloat
}

final class ScheduleMarkView: ScheduleSurface {
  var mark: NativeMark? {
    didSet {
      #if os(macOS)
      needsDisplay = true
      #else
      setNeedsDisplay()
      #endif
    }
  }

  #if os(macOS)
  override var isFlipped: Bool { true }
  override func hitTest(_ point: CGPoint) -> NSView? { nil }
  private var rtl: Bool { userInterfaceLayoutDirection == .rightToLeft }
  #else
  private var rtl: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
  #endif

  private func box(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: rtl ? bounds.width - x - width : x, y: bounds.midY - height / 2, width: width, height: height)
  }

  private func pill(_ rect: CGRect) -> SchedulePath {
    #if os(macOS)
    NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
    #else
    UIBezierPath(roundedRect: rect, cornerRadius: 6)
    #endif
  }

  private func icon(_ name: String, x: CGFloat) {
    let color: HaruColors.Native = name == "flag.fill" ? HaruColors.statusWaiting : HaruColors.textPrimary
    let rect = box(x, 13, 13)
    #if os(macOS)
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(paletteColors: [color]))?
      .draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    #else
    UIImage(systemName: name)?.withTintColor(color, renderingMode: .alwaysOriginal).draw(in: rect)
    #endif
  }

  override func draw(_ dirtyRect: CGRect) {
    guard let mark else { return }
    let color = mark.tint
    let highlight = mark.hovered || mark.selected
    if highlight {
      color.withAlphaComponent(0.08).setFill()
      pill(bounds).fill()
    }
    if let width = mark.barWidth {
      color.withAlphaComponent(width < 10 ? 0.55 : highlight ? 0.23 : 0.14).setFill()
      pill(box(0, min(bounds.width, max(4, width)), bounds.height)).fill()
    }
    if mark.selected {
      Kind.tasks.tint.withAlphaComponent(0.7).setStroke()
      pill(bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
    var start: CGFloat = 8
    for symbol in mark.leading { icon(symbol, x: start); start += 18 }
    start += mark.statusWidth
    var end = bounds.width - 8
    for symbol in mark.trailing.reversed() { end -= 18; icon(symbol, x: end + 5) }
    end -= mark.infoWidth
    guard end > start else { return }
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    style.alignment = rtl ? .right : .left
    let text = NSAttributedString(string: mark.title, attributes: [
      .font: ScheduleFont.systemFont(ofSize: 13, weight: .medium),
      .foregroundColor: HaruColors.textPrimary, .paragraphStyle: style,
      .strikethroughStyle: mark.closed ? NSUnderlineStyle.single.rawValue : 0
    ])
    text.draw(in: box(start, end - start, ceil(text.size().height)))
  }
}
#endif
