import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// A child relinquishes native focus before the document moves its caret or replays history.
enum TableFocusHandoff {
  case above, below, escape, undo, redo
}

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
    #else
      let ink = UIColor.label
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
    guard !cell.runs.isEmpty else { return result }
    for run in cell.runs where run.start >= 0 && run.length > 0 && run.start <= result.length - run.length {
      let r = run.range
      result.addAttribute(RichRun.key(run.kind), value: run.value, range: r)
    }
    var styles: [(NSRange, [NSAttributedString.Key: Any])] = []
    result.enumerateAttributes(in: NSRange(location: 0, length: result.length)) { attrs, range, _ in
      styles.append((range, cellAttributes(attrs, isHeader: isHeader, baseFont: baseFont)))
    }
    for (range, attrs) in styles { result.setAttributes(attrs, range: range) }
    return result
  }

  /// Derive the presentation from all marks on each run, regardless of mark order.
  @MainActor
  static func cellAttributes(
    _ attributes: [NSAttributedString.Key: Any], isHeader: Bool, baseFont: EditorFont
  ) -> [NSAttributedString.Key: Any] {
    var attrs = attributes
    let code = attrs[RichRun.key("code")] != nil
    var font = code ? HaruDocumentTypography.inlineCodeFont(base: baseFont)
      : HaruDocumentTypography.tableFont(header: isHeader, base: baseFont)
    if attrs[RichRun.key("bold")] != nil {
      font = code ? .monospacedSystemFont(ofSize: font.pointSize, weight: .semibold)
        : .systemFont(ofSize: font.pointSize, weight: .semibold)
    }
    if attrs[RichRun.key("italic")] != nil {
      #if os(macOS)
        font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
      #else
        if let desc = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitItalic)) {
          font = UIFont(descriptor: desc, size: font.pointSize)
        }
      #endif
    }
    attrs[.font] = font
    if let value = attrs[RichRun.key("url")] as? String, let url = URL(string: value) {
      attrs[.link] = url
      #if os(macOS)
        attrs[.foregroundColor] = NSColor.linkColor
      #else
        attrs[.foregroundColor] = UIColor.link
      #endif
    }
    let single = NSUnderlineStyle.single.rawValue
    attrs[.underlineStyle] = attrs[RichRun.key("underline")] != nil || attrs[.link] != nil ? single : nil
    attrs[.strikethroughStyle] = attrs[RichRun.key("strike")] != nil ? single : nil
    if attrs[RichRun.key("highlight")] != nil {
      attrs[.backgroundColor] = PlatformColor.systemYellow.withAlphaComponent(0.28)
    } else {
      #if os(macOS)
        attrs[.backgroundColor] = code ? NSColor.labelColor.withAlphaComponent(0.06) : nil
      #else
        attrs[.backgroundColor] = code ? UIColor.label.withAlphaComponent(0.06) : nil
      #endif
    }
    return attrs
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
