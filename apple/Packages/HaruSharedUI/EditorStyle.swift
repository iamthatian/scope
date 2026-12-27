#if os(macOS)
  import AppKit
  typealias EditorFont = NSFont
  private typealias EditorColor = NSColor
#else
  import UIKit
  typealias EditorFont = UIFont
  private enum EditorColor {
    static let labelColor = UIColor.label
    static let secondaryLabelColor = UIColor.secondaryLabel
    static let tertiaryLabelColor = UIColor.tertiaryLabel
    static let quaternaryLabelColor = UIColor.quaternaryLabel
    static let clear = UIColor.clear
    static let systemPurple = UIColor.systemPurple
    static let systemTeal = UIColor.systemTeal
    static let linkColor = UIColor.link
  }
#endif

@MainActor enum Formatting {
  private static func emphasis(_ font: EditorFont, bold: Bool) -> EditorFont {
    #if os(macOS)
      NSFontManager.shared.convert(font, toHaveTrait: bold ? .boldFontMask : .italicFontMask)
    #else
      let traits = font.fontDescriptor.symbolicTraits.union(bold ? .traitBold : .traitItalic)
      guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
      return UIFont(descriptor: descriptor, size: font.pointSize)
    #endif
  }
  static let syntax = NSAttributedString.Key("HaruSyntax")
  static let pattern = try! NSRegularExpression(
    pattern: #"(?m)^(#{1,6} |\> )([^\r\n]*)|(`|\*\*|~~|\*)([^\s\r\n](?:[^\r\n]*?[^\s\r\n])?)\3"#)
  static let check = try! NSRegularExpression(pattern: #"(?m)^[ \t]*- \[([ xX])\] "#)

  // Change presentation on the two affected lines only. Keep the source, selection
  // offsets and attachment destinations intact while the caret moves.
  final class CaretMarkers {
    private var previous: NSRange?
    private var updating = false
    @MainActor func update(
      _ storage: NSMutableAttributedString, base: EditorFont,
      caret: Int?, force: Bool = false
    ) {
      guard !updating else { return }
      let next = caret.flatMap { position -> NSRange? in
        guard position >= 0 && position <= storage.length else { return nil }
        return (storage.string as NSString).lineRange(for: NSRange(location: position, length: 0))
      }
      guard force || next != previous else { return }
      updating = true
      defer {
        updating = false
        previous = next
      }
      let always = UserDefaults.standard.bool(forKey: "HaruShowSyntax")
      func restyle(_ line: NSRange?, show: Bool) {
        guard let line, line.location < storage.length else { return }
        let range = NSIntersectionRange(line, NSRange(location: 0, length: storage.length))
        storage.enumerateAttribute(Formatting.syntax, in: range) { mark, span, _ in
          guard mark as? Bool == true else { return }
          storage.addAttributes(
            [
              .foregroundColor: show ? EditorColor.secondaryLabelColor : EditorColor.clear,
              .font: show ? base : EditorFont.systemFont(ofSize: 0.1),
            ], range: span)
        }
      }
      if previous != next { restyle(previous, show: always) }
      restyle(next, show: true)
    }
  }

  static func render(_ storage: NSMutableAttributedString, base: EditorFont, range: NSRange) {
    let text = storage.string as NSString
    // Keep the UTF-16 offsets intact for selections, IME, clipboard and Loro.
    let show = UserDefaults.standard.bool(forKey: "HaruShowSyntax")
    let marker: [NSAttributedString.Key: Any] = [
      .foregroundColor: show ? EditorColor.secondaryLabelColor : EditorColor.clear,
      .font: show ? base : EditorFont.systemFont(ofSize: 0.1), syntax: true,
    ]
    storage.beginEditing()
    defer { storage.endEditing() }
    storage.removeAttribute(.link, range: range)
    storage.removeAttribute(.underlineStyle, range: range)
    storage.removeAttribute(syntax, range: range)
    storage.removeAttribute(.strikethroughStyle, range: range)
    storage.removeAttribute(.backgroundColor, range: range)
    storage.addAttributes([.font: base, .foregroundColor: EditorColor.labelColor], range: range)
    func inline(_ span: NSRange) {
      for match in pattern.matches(in: storage.string, range: span) {
        let token = match.range(at: 3)
        guard token.location != NSNotFound else { continue }
        let value = match.range(at: 4)
        let end = NSRange(location: NSMaxRange(value), length: token.length)
        storage.addAttributes(marker, range: token)
        storage.addAttributes(marker, range: end)
        let font =
          storage.attribute(.font, at: value.location, effectiveRange: nil) as? EditorFont ?? base
        switch text.substring(with: token) {
        case "~~":
          storage.addAttribute(
            .strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: value)
        case "`":
          storage.addAttributes(
            [
              .font: EditorFont.monospacedSystemFont(ofSize: font.pointSize, weight: .regular),
              .backgroundColor: EditorColor.quaternaryLabelColor,
            ], range: value)
        default:
          storage.addAttribute(
            .font,
            value: emphasis(font, bold: token.length == 2), range: value)
        }
      }
    }
    for match in pattern.matches(in: storage.string, range: range) {
      let token = match.range(at: 1)
      if token.location == NSNotFound {
        inline(match.range)
        continue
      }
      storage.addAttributes(marker, range: token)
      let content = match.range(at: 2)
      if text.substring(with: token) == "> " {
        storage.addAttribute(
          .foregroundColor, value: EditorColor.secondaryLabelColor, range: content)
      } else {
        let size = base.pointSize + CGFloat(8 - token.length) * 2
        storage.addAttribute(.font, value: EditorFont.boldSystemFont(ofSize: size), range: content)
      }
      inline(content)
    }
    for match in check.matches(in: storage.string, range: range) {
      let checked = text.substring(with: match.range(at: 1)) != " "
      storage.addAttribute(
        .foregroundColor, value: checked ? EditorColor.systemTeal : EditorColor.secondaryLabelColor,
        range: match.range)
      if checked {
        let end = NSMaxRange(text.lineRange(for: match.range))
        storage.addAttribute(
          .strikethroughStyle, value: 1,
          range: NSRange(location: NSMaxRange(match.range), length: end - NSMaxRange(match.range)))
      }
    }
    let fragment = text.substring(with: range)
    guard
      fragment.contains("|") || fragment.contains("](") || fragment.contains("---")
        || fragment.contains("~~~") || fragment.contains("```")
    else { return }
    let mono = EditorFont.monospacedSystemFont(ofSize: base.pointSize - 1, weight: .regular)
    for span in Writing.spans(fragment) {
      let r = NSRange(location: range.location + span.start, length: span.length)
      guard NSMaxRange(r) <= storage.length, r.length > 0 else { continue }
      switch span.kind {
      case "code":
        storage.setAttributes(
          [
            .font: mono, .backgroundColor: EditorColor.quaternaryLabelColor,
            .foregroundColor: EditorColor.labelColor,
          ], range: r)
      case "keyword":
        storage.addAttribute(.foregroundColor, value: EditorColor.systemPurple, range: r)
      case "table": storage.addAttribute(.font, value: mono, range: r)
      case "divider":
        storage.addAttribute(.foregroundColor, value: EditorColor.secondaryLabelColor, range: r)
      case "link":
        if let target = span.target, target.hasPrefix("haru-file:"),
          target.utf16.count + 3 <= r.length
        {
          let tail = NSRange(
            location: NSMaxRange(r) - target.utf16.count - 3, length: target.utf16.count + 3)
          storage.addAttributes(
            [
              .font: EditorFont.systemFont(ofSize: 1), .foregroundColor: EditorColor.clear,
              syntax: "attachment",
            ],
            range: tail)
          storage.addAttributes(
            [.foregroundColor: EditorColor.systemTeal],
            range: NSRange(location: r.location, length: r.length - tail.length))
        } else if let target = span.target, let url = URL(string: target), url.scheme != "haru-file"
        {
          storage.addAttributes(
            [.link: url, .foregroundColor: EditorColor.linkColor, .underlineStyle: 1], range: r)
        }
      default: break
      }
    }
  }

  static func markdown(html: Data) -> String? {
    guard html.count <= 2 * 1024 * 1024, let source = String(data: html, encoding: .utf8)
    else { return nil }
    return Writing.pasteHTML(source)
  }

  static func html(_ rich: NSAttributedString) -> Data {
    Data(render(rich, html: true).utf8)
  }

  static func markdown(_ rich: NSAttributedString) -> String {
    render(rich, html: false)
  }

  private static func render(_ rich: NSAttributedString, html: Bool) -> String {
    func escape(_ value: String) -> String {
      value.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
    }
    var result = html ? "<div style=\"white-space: pre-wrap\">" : ""
    rich.enumerateAttributes(in: NSRange(location: 0, length: rich.length)) {
      attributes, range, _ in
      var value = (rich.string as NSString).substring(with: range)
      let url = (attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String
      if let url, value.hasPrefix("["), value.hasSuffix("](" + url + ")") {
        value = String(value.dropFirst().dropLast(url.count + 3))
      }
      let traits = (attributes[.font] as? EditorFont)?.fontDescriptor.symbolicTraits ?? []
      #if os(macOS)
        let mono = traits.contains(.monoSpace)
        let bold = traits.contains(.bold)
        let italic = traits.contains(.italic)
      #else
        let mono = traits.contains(.traitMonoSpace)
        let bold = traits.contains(.traitBold)
        let italic = traits.contains(.traitItalic)
      #endif
      let strike = (attributes[.strikethroughStyle] as? Int ?? 0) != 0
      result += value.components(separatedBy: "\n").map { part in
        let core = part.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty, let r = part.range(of: core) else { return part }
        var label = html ? escape(core) : core
        func wrap(_ tag: String, _ marker: String) {
          label = html ? "<\(tag)>\(label)</\(tag)>" : marker + label + marker
        }
        if mono { wrap("code", "`") }
        if bold { wrap("strong", "**") }
        if italic { wrap("em", "*") }
        if strike { wrap("s", "~~") }
        if let url, let edit = Writing.edit("link", text: label,
          selection: NSRange(location: 0, length: label.utf16.count), target: url) {
          label = html ? "<a href=\"\(escape(url))\">\(label)</a>" : edit.body
        }
        return part.replacingCharacters(in: r, with: label)
      }.joined(separator: "\n")
    }
    return result + (html ? "</div>" : "")
  }
}
