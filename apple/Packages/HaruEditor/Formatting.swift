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

  static func html(_ rich: NSAttributedString) -> Data {
    let root = XMLElement(name: "div")
    root.addAttribute(
      XMLNode.attribute(withName: "style", stringValue: "white-space: pre-wrap") as! XMLNode)
    rich.enumerateAttributes(in: NSRange(location: 0, length: rich.length)) {
      attributes, range, _ in
      let font = attributes[.font] as? NSFont
      let traits = font?.fontDescriptor.symbolicTraits ?? []
      let tag: String
      if attributes[.strikethroughStyle] as? Int ?? 0 != 0 {
        tag = "s"
      } else if traits.contains(.monoSpace) {
        tag = "code"
      } else if traits.contains(.bold) {
        tag = "strong"
      } else if traits.contains(.italic) {
        tag = "em"
      } else {
        tag = "span"
      }
      let value = (rich.string as NSString).substring(with: range)
      if let url = attributes[.link] as? URL {
        let label =
          value.hasPrefix("[") && value.hasSuffix("](" + url.absoluteString + ")")
          ? String(value.dropFirst().dropLast(url.absoluteString.count + 3)) : value
        let anchor = XMLElement(name: "a", stringValue: label)
        anchor.addAttribute(
          XMLNode.attribute(withName: "href", stringValue: url.absoluteString) as! XMLNode)
        root.addChild(anchor)
      } else {
        root.addChild(XMLElement(name: tag, stringValue: value))
      }
    }
    return Data(root.xmlString.utf8)
  }

  // Parse clipboard markup without loading a web view or fetching linked resources.
  static func markdown(html: Data) -> String? {
    guard
      let doc = (try? XMLDocument(data: html, options: [.nodeLoadExternalEntitiesNever]))
        ?? (try? XMLDocument(
          data: html, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])),
      let root = doc.rootElement()
    else { return nil }
    func visit(_ node: XMLNode, depth: Int) -> String {
      guard depth < 128 else { return "" }
      if node.kind == .text { return node.stringValue ?? "" }
      let tag = node.name?.lowercased() ?? ""
      if ["head", "script", "style", "iframe", "object"].contains(tag) { return "" }
      let text = (node.children ?? []).map { visit($0, depth: depth + 1) }.joined()
      switch tag {
      case "a":
        if let target = (node as? XMLElement)?.attribute(forName: "href")?.stringValue,
          let edit = Writing.edit(
            "link", text: text, selection: NSRange(location: 0, length: text.utf16.count),
            target: target)
        {
          return edit.body
        }
        return text
      case "strong", "b": return "**" + text + "**"
      case "em", "i": return "*" + text + "*"
      case "s", "del", "strike": return "~~" + text + "~~"
      case "code": return "`" + text + "`"
      case "br": return "\n"
      case "h1", "h2", "h3", "h4", "h5", "h6":
        return String(repeating: "#", count: Int(tag.suffix(1)) ?? 1) + " " + text + "\n"
      case "li":
        let siblings = node.parent?.children?.filter { $0.name == "li" } ?? []
        let number = (siblings.firstIndex(where: { $0 === node }) ?? 0) + 1
        return (node.parent?.name == "ol" ? "\(number). " : "• ") + text + "\n"
      case "p", "div": return text + "\n"
      default: return text
      }
    }
    return visit(root, depth: 0).trimmingCharacters(in: .newlines)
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
