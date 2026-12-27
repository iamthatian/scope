import AppKit

// Keep Markdown editable. Rich clipboard representations omit the delimiters.
extension Formatting {
  static let source = NSPasteboard.PasteboardType("dev.ianpark.haru.markdown")
  static func clipboardItem(_ selection: NSAttributedString) -> NSPasteboardItem {
    let board = NSPasteboardItem()
    let rich = NSMutableAttributedString(attributedString: selection)
    let all = NSRange(location: 0, length: selection.length)
    selection.enumerateAttribute(syntax, in: all, options: .reverse) { value, range, _ in
      if value != nil { rich.deleteCharacters(in: range) }
    }
    board.setString(selection.string, forType: source)
    board.setString(selection.string, forType: .string)
    let span = NSRange(location: 0, length: rich.length)
    if let rtf = rich.rtf(from: span, documentAttributes: [:]) { board.setData(rtf, forType: .rtf) }
    board.setData(html(rich), forType: .html)
    return board
  }

  static func read(_ board: NSPasteboardItem) -> String? {
    if let source = board.string(forType: source) { return source }
    var attributed: NSAttributedString?
    if let data = board.data(forType: .rtf) {
      attributed = NSAttributedString(rtf: data, documentAttributes: nil)
    }
    if attributed == nil, let html = board.data(forType: .html) {
      if let result = markdown(html: html), !result.isEmpty { return result }
    }
    guard let rich = attributed else { return board.string(forType: .string) }
    return markdown(rich)
  }
}
