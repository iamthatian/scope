#if os(macOS)
import AppKit
private typealias TipFont = NSFont
private typealias TipColor = NSColor
#else
import UIKit
private typealias TipFont = UIFont
private typealias TipColor = UIColor
#endif

/// A single native text layout determines both placement and the drawing bounds.
/// Coordinates are top-left based in both the flipped AppKit overlay and UIKit.
@MainActor final class TooltipBubble {
  static let margin: CGFloat = 10
  private let dark: Bool
  private let contrast: Bool
  private let rtl: Bool
  private var text: [(NSAttributedString, CGRect)] = []
  private var keys: [CGRect] = []
  private var symbols: [(String, TipColor, CGRect)] = []
  private var divider: CGRect?
  private(set) var size = CGSize.zero

  init(_ item: HaruTooltipContent, maxWidth: CGFloat, dark: Bool, contrast: Bool, rtl: Bool) {
    self.dark = dark
    self.contrast = contrast
    self.rtl = rtl
    let description = item.description?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let rich = !item.details.isEmpty || !description.isEmpty
    let cap = max(1, min(maxWidth, 280))
    let padx: CGFloat = min(rich ? 11 : 9, floor((cap - 1) / 2))
    let pady: CGFloat = rich ? 8 : 5
    let available = cap - 2 * padx
    #if os(macOS)
    let titleFont = TipFont.systemFont(ofSize: 12, weight: .medium)
    let body = TipFont.systemFont(ofSize: 11.5)
    let caption = TipFont.systemFont(ofSize: 10.5, weight: .medium)
    let primary = dark ? TipColor.labelColor : TipColor(srgbRed: 0.086, green: 0.09, blue: 0.098, alpha: 1)
    let secondary = dark ? TipColor.secondaryLabelColor : TipColor(srgbRed: 0.396, green: 0.416, blue: 0.443, alpha: 1)
    let tertiary = TipColor.tertiaryLabelColor
    #else
    let titleFont = UIFontMetrics(forTextStyle: .subheadline).scaledFont(for: .systemFont(ofSize: 15, weight: .medium))
    let body = UIFont.preferredFont(forTextStyle: .callout)
    let caption = UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .systemFont(ofSize: 12, weight: .medium))
    let primary = TipColor.label
    let secondary = TipColor.secondaryLabel
    let tertiary = TipColor.tertiaryLabel
    #endif

    var width: CGFloat = 0
    var y = pady
    func label(_ value: String, font: TipFont, color: TipColor, limit: Int, inset: CGFloat = 0,
      maxLineWidth: CGFloat? = nil, spacing: CGFloat = 0) -> CGSize {
      guard !value.isEmpty else { return .zero }
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = spacing
      paragraph.alignment = rtl ? .right : .left
      let string = NSAttributedString(string: value, attributes: [
        .font: font, .foregroundColor: color, .paragraphStyle: paragraph
      ])
      let bound = max(1, maxLineWidth ?? (available - inset))
      let line = ceil(font.ascender - font.descender + font.leading)
      let height = line * CGFloat(limit) + spacing * CGFloat(limit - 1)
      let metrics = string.boundingRect(with: CGSize(width: bound, height: 10_000),
        options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
      let fitted = CGSize(width: min(bound, ceil(metrics.width)), height: min(height, ceil(metrics.height)))
      text.append((string, CGRect(origin: CGPoint(x: padx + inset, y: y), size: fitted)))
      width = max(width, inset + fitted.width)
      return fitted
    }

    let tokens = (item.shortcut?.tokens ?? []).map { token -> (NSAttributedString, CGFloat, Bool) in
      let separator = token.lowercased() == "then" || token == "/"
      let font = TipFont.systemFont(ofSize: separator ? 10.5 : 11, weight: separator ? .regular : .medium)
      let value = NSAttributedString(string: token, attributes: [.font: font, .foregroundColor: separator ? tertiary : secondary])
      let padding: CGFloat = separator ? 2 : token.count == 1 ? 9 : 11
      return (value, min(available, max(separator ? 0 : 18, ceil(value.size().width + padding))), !separator)
    }
    let shortcutWidth = tokens.reduce(CGFloat.zero) { $0 + $1.1 + 2 } - 2
    let ownRow = !tokens.isEmpty && !item.title.isEmpty && available - shortcutWidth - 8 < 48
    let title = label(item.title, font: titleFont, color: primary, limit: 3,
      maxLineWidth: ownRow || tokens.isEmpty ? available : available - shortcutWidth - 8)
    if !tokens.isEmpty {
      if ownRow { y += title.height + 5 }
      var x: CGFloat = ownRow || item.title.isEmpty ? 0 : title.width + 8
      let h = max(17, ceil(titleFont.ascender - titleFont.descender))
      for (value, tokenWidth, keycap) in tokens {
        if x > 0 && x + tokenWidth > available { x = 0; y += h + 2 }
        let rect = CGRect(x: padx + x, y: y, width: tokenWidth, height: h)
        if keycap { keys.append(rect) }
        let size = value.size()
        let w = min(tokenWidth, ceil(size.width))
        text.append((value, CGRect(x: rect.midX - w / 2, y: rect.midY - size.height / 2, width: w, height: ceil(size.height))))
        width = max(width, x + tokenWidth)
        x += tokenWidth + 2
      }
      y += ownRow ? h : max(h, title.height)
    } else { y += title.height }
    if !description.isEmpty {
      if y > pady { y += 5 }
      y += label(description, font: body, color: secondary, limit: 6, spacing: 1.5).height
    }
    if !item.details.isEmpty {
      let separatorY = y + 5
      y += 11
      for (index, detail) in item.details.enumerated() {
        if index > 0 { y += 6 }
        let indent: CGFloat = available >= 42 ? 21 : 0
        if indent > 0 {
          symbols.append((detail.systemImage, detail.isWarning ? .systemOrange : tertiary,
            CGRect(x: padx, y: y, width: 14, height: 16)))
        }
        y += label(detail.label, font: caption, color: detail.isWarning ? .systemOrange : secondary,
          limit: 3, inset: indent).height + 1
        y += label(detail.value, font: body, color: primary, limit: 3, inset: indent).height
      }
      divider = CGRect(x: padx, y: separatorY, width: width, height: 1)
    }
    size = CGSize(width: min(cap, ceil(width + 2 * padx)), height: ceil(y + pady))
  }

  private func positioned(_ rect: CGRect) -> CGRect {
    guard rtl else { return rect }
    return CGRect(x: size.width - rect.maxX, y: rect.minY, width: rect.width, height: rect.height)
  }

  func draw(in context: CGContext, at point: CGPoint) {
    context.saveGState()
    defer { context.restoreGState() }
    context.translateBy(x: point.x, y: point.y)
    let bounds = CGRect(origin: .zero, size: size)
    let border = TipColor(white: dark ? 1 : 0, alpha: contrast ? 0.3 : dark ? 0.12 : 0.07)
    let surface = CGPath(roundedRect: bounds, cornerWidth: 8, cornerHeight: 8, transform: nil)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: 2), blur: 4,
      color: TipColor.black.withAlphaComponent(dark ? 0.18 : 0.11).cgColor)
    #if os(macOS)
    let fill = dark ? TipColor(srgbRed: 0.195, green: 0.2, blue: 0.212, alpha: 0.985) : TipColor(white: 1, alpha: 0.99)
    #else
    let fill = UIColor.secondarySystemBackground
    #endif
    context.setFillColor(fill.cgColor)
    context.addPath(surface)
    context.fillPath()
    context.restoreGState()
    context.addPath(surface)
    context.clip()
    context.setStrokeColor(border.cgColor)
    context.setLineWidth(2)
    context.addPath(surface)
    context.strokePath()
    if let divider { context.setFillColor(border.cgColor); context.fill(divider) }
    context.setLineWidth(contrast ? 1 : 0.75)
    context.setFillColor(TipColor(white: dark ? 1 : 0, alpha: dark ? 0.085 : 0.055).cgColor)
    for rect in keys {
      context.addPath(CGPath(roundedRect: positioned(rect).insetBy(dx: 0.5, dy: 0.5),
        cornerWidth: 3.5, cornerHeight: 3.5, transform: nil))
      context.drawPath(using: .fillStroke)
    }
    for (name, color, frame) in symbols {
      #if os(macOS)
      let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        .applying(.init(paletteColors: [color]))
      guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { continue }
      #else
      let config = UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
      guard let image = UIImage(systemName: name, withConfiguration: config)?.withTintColor(color, renderingMode: .alwaysOriginal) else { continue }
      #endif
      let scale = min(1, frame.width / image.size.width, frame.height / image.size.height)
      let rect = positioned(frame.insetBy(dx: (frame.width - image.size.width * scale) / 2,
        dy: (frame.height - image.size.height * scale) / 2))
      #if os(macOS)
      image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      #else
      image.draw(in: rect)
      #endif
    }
    for (label, frame) in text {
      label.draw(with: positioned(frame),
        options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine], context: nil)
    }
  }
}
