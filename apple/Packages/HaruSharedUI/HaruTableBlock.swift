import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension HaruTableAlignment {
  var textAlignment: NSTextAlignment {
    switch self {
    case .center: return .center
    case .right: return .right
    case .left, .none: return .left
    }
  }
}

extension HaruTableBlock {
  // MARK: - Inline Cell Rendering (Reuses Haru RichDocument Inline Marks)

  @MainActor
  static func renderCellAttributed(
    _ markdown: String,
    isHeader: Bool,
    alignment: HaruTableAlignment,
    baseFont: EditorFont
  ) -> NSAttributedString {
    renderCellAttributed(HaruTableCell(markdown), isHeader: isHeader, alignment: alignment, baseFont: baseFont)
  }

  @MainActor
  static func renderCellAttributed(
    _ cell: HaruTableCell,
    isHeader: Bool,
    alignment: HaruTableAlignment,
    baseFont: EditorFont
  ) -> NSMutableAttributedString {
    let font = HaruDocumentTypography.tableFont(header: isHeader, base: baseFont)
    let pStyle = NSMutableParagraphStyle()
    pStyle.alignment = alignment.textAlignment
    pStyle.lineBreakMode = .byWordWrapping
    pStyle.minimumLineHeight = round(20 * HaruDocumentTypography.scale(for: baseFont))
    pStyle.lineHeightMultiple = 1.2

    #if os(macOS)
      let ink = NSColor.labelColor
      let linkColor = NSColor.linkColor
      let codeBg = NSColor.labelColor.withAlphaComponent(0.06)
      let highlightBg = NSColor.systemYellow.withAlphaComponent(0.28)
    #else
      let ink = UIColor.label
      let linkColor = UIColor.link
      let codeBg = UIColor.label.withAlphaComponent(0.06)
      let highlightBg = UIColor.systemYellow.withAlphaComponent(0.28)
    #endif

    let baseAttrs: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: ink,
      .paragraphStyle: pStyle,
    ]
    guard !cell.text.isEmpty else {
      return NSMutableAttributedString(string: "", attributes: baseAttrs)
    }

    let result = NSMutableAttributedString(string: cell.text, attributes: baseAttrs)
    for run in cell.runs where run.start >= 0 && run.length > 0 && run.start <= result.length - run.length {
      let r = run.range
      result.addAttribute(RichRun.key(run.kind), value: run.value, range: r)
      switch run.kind {
      case "bold":
        #if os(macOS)
          let boldFont = NSFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        #else
          let boldFont = UIFont.systemFont(ofSize: font.pointSize, weight: .semibold)
        #endif
        result.addAttribute(.font, value: boldFont, range: r)
      case "italic":
        #if os(macOS)
          let cur = (result.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont) ?? font
          result.addAttribute(.font, value: NSFontManager.shared.convert(cur, toHaveTrait: .italicFontMask), range: r)
        #else
          let cur = (result.attribute(.font, at: r.location, effectiveRange: nil) as? UIFont) ?? font
          if let desc = cur.fontDescriptor.withSymbolicTraits(cur.fontDescriptor.symbolicTraits.union(.traitItalic)) {
            result.addAttribute(.font, value: UIFont(descriptor: desc, size: cur.pointSize), range: r)
          }
        #endif
      case "code":
        result.addAttributes([
          .font: HaruDocumentTypography.inlineCodeFont(base: baseFont),
          .backgroundColor: codeBg,
        ], range: r)
      case "strike":
        result.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
      case "underline":
        result.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
      case "highlight":
        result.addAttribute(.backgroundColor, value: highlightBg, range: r)
      case "url":
        if let url = URL(string: run.value) {
          result.addAttributes([
            .link: url,
            .foregroundColor: linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
          ], range: r)
        }
      default:
        break
      }
    }
    return result
  }

  /// Extracts a semantic `HaruTableCell` (`text` + `runs`) directly from an attributed string
  /// edited in the table cell editor without round-tripping through raw Markdown.
  static func cellFromAttributed(_ attributed: NSAttributedString) -> HaruTableCell {
    let text = attributed.string
    guard !text.isEmpty else { return HaruTableCell(text: "", runs: []) }
    let runs = RichDocument.runs(in: attributed).filter {
      ["bold", "italic", "code", "strike", "underline", "highlight", "url"].contains($0.kind)
    }
    return HaruTableCell(text: text, runs: runs)
  }
}
