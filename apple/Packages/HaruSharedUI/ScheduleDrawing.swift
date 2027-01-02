#if TASKS
#if os(macOS)
import AppKit
#else
import UIKit
#endif


typealias ScheduleDrawing = NativeDrawing

extension ScheduleDrawing {
  static func dragPreview(_ title: String, at point: CGPoint, span: CGRect?, tint: HaruColors.Native) -> Self {
    Self { context, size, _ in
      if let span {
        context.setFillColor(tint.withAlphaComponent(0.28).cgColor)
        context.addPath(CGPath(roundedRect: span, cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.fillPath()
      }
      #if os(macOS)
      let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
      let background = NSColor.controlBackgroundColor
      #else
      let font = UIFont.preferredFont(forTextStyle: .caption1)
      let background = UIColor.secondarySystemBackground
      #endif
      let label = NSAttributedString(string: title,
        attributes: [.font: font, .foregroundColor: HaruColors.textPrimary])
      let width = min(size.width, ceil(label.size().width) + 10)
      let height = ceil(label.size().height) + 10
      let box = CGRect(x: min(max(0, point.x - width / 2), size.width - width),
        y: min(max(0, point.y), max(0, size.height - height)), width: width, height: height)
      context.setFillColor(background.cgColor)
      context.addPath(CGPath(roundedRect: box, cornerWidth: 5, cornerHeight: 5, transform: nil))
      context.fillPath()
      label.draw(in: box.insetBy(dx: 5, dy: 5))
    }
  }

  static func hours(_ hours: Range<Int>, pitch: CGFloat) -> Self {
    Self { context, size, rtl in
      let font = ChartFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
      let rule = HaruColors.primaryTone(opacity: 0.07).cgColor
      for (index, hour) in hours.enumerated() {
        let y = CGFloat(index) * pitch
        context.setFillColor(rule)
        context.fill(CGRect(x: rtl ? 0 : 40, y: y, width: max(0, size.width - 40), height: 0.5))
        let stamp = NSAttributedString(string: String(format: "%02d:00", hour),
          attributes: [.font: font, .foregroundColor: HaruColors.textTertiary])
        stamp.draw(at: CGPoint(x: rtl ? size.width - 34 : 34 - stamp.size().width, y: max(0, y - 5)))
      }
    }
  }

  static func event(_ title: String, detail: String, tint: HaruColors.Native, preview: Bool = false, outlined: Bool = true) -> Self {
    Self { context, size, rtl in
      let color = tint
      let box = CGRect(origin: .zero, size: size).insetBy(dx: 0.6, dy: 0.6)
      guard box.width > 18, box.height > 8 else { return }
      context.setFillColor(color.withAlphaComponent(0.14).cgColor)
      context.setStrokeColor(color.withAlphaComponent(preview ? 0.75 : 0.4).cgColor)
      context.setLineWidth(preview ? 1.2 : 0.8)
      if preview { context.setLineDash(phase: 0, lengths: [4, 2]) }
      context.addPath(CGPath(roundedRect: box, cornerWidth: 6, cornerHeight: 6, transform: nil))
      context.drawPath(using: outlined ? .fillStroke : .fill)
      context.setFillColor(color.cgColor)
      context.fill(CGRect(x: rtl ? size.width - 9 : 6, y: 4, width: 3, height: size.height - 8))
      let style = NSMutableParagraphStyle()
      style.lineBreakMode = .byTruncatingTail
      style.alignment = rtl ? .right : .left
      func line(_ value: String, _ y: CGFloat, _ font: ChartFont, _ ink: ChartColor) {
        (value as NSString).draw(in: CGRect(x: rtl ? 6 : 15, y: y, width: max(0, size.width - 21), height: 15),
          withAttributes: [.paragraphStyle: style, .font: font, .foregroundColor: ink])
      }
      let compact = preview && size.height < 34 && !detail.isEmpty
      line(compact ? title + " · " + detail : title, 4, .systemFont(ofSize: 11.5, weight: .semibold), HaruColors.textPrimary)
      if size.height >= 34 {
        line(detail, 19, .monospacedDigitSystemFont(ofSize: 10, weight: .regular),
          preview ? color : HaruColors.textSecondary)
      }
    }
  }
}
#endif
