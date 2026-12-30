import SwiftUI

enum SuggestionKey { case up, down, accept, cancel }

struct LinkTarget: Identifiable, Hashable {
  let id: String
  let name: String
  let subtitle: String
  let symbol: String
}

struct WritingAction: Identifiable {
  let title: String
  let symbol: String
  let command: String
  let marker: String
  let key: String
  let shifted: Bool
  var id: String { title }

  private init(
    _ title: String, _ symbol: String, _ command: String, _ marker: String,
    _ key: String, shift: Bool = false
  ) {
    self.title = title
    self.symbol = symbol
    self.command = command
    self.marker = marker
    self.key = key
    self.shifted = shift
  }

  static let inline = [
    WritingAction("Bold", "bold", "wrap", "**", "b"),
    WritingAction("Italic", "italic", "wrap", "*", "i"),
    WritingAction("Underline", "underline", "wrap", "++", "u"),
    WritingAction("Highlight", "highlighter", "wrap", "==", "h", shift: true),
    WritingAction("Strikethrough", "strikethrough", "wrap", "~~", "x", shift: true),
    WritingAction(
      "Inline code", "chevron.left.forwardslash.chevron.right", "wrap", "`", "c", shift: true),
    WritingAction("Insert link…", "link", "link", "", "k"),
  ]
  static let headings = (1...6).map { level in
    WritingAction(
      "Heading \(level)", "textformat.size", "paragraph",
      String(repeating: "#", count: level) + " ", String(level))
  }
  static let lists = [
    WritingAction("Checklist", "checklist", "paragraph", "- [ ] ", "9", shift: true),
    WritingAction("Bulleted list", "list.bullet", "paragraph", "• ", "8", shift: true),
    WritingAction("Numbered list", "list.number", "paragraph", "1. ", "7", shift: true),
  ]
  static let paragraphs =
    [
      WritingAction("Body", "paragraph", "paragraph", "", "0"),
      WritingAction("Quote", "text.quote", "paragraph", "> ", ""),
    ] + headings
  static let table = WritingAction("Table", "tablecells", "table", "", "")
  static let code = WritingAction("Code block", "chevron.left.forwardslash.chevron.right", "code", "", "")
  static let divider = WritingAction("Divider", "minus", "divider", "", "")
  static let blocks = [table, code, divider]

  static func block(alias: String, insertion: String?) -> WritingAction? {
    switch alias {
    case "table": return table
    case "fence": return code
    case "hr", "divider": return divider
    case "callout": return callout
    default: return (paragraphs + lists).first { $0.marker == insertion }
    }
  }
  static let all = inline + lists + paragraphs
  static let textStyles = [paragraphs[0]] + headings
  static let callout = WritingAction("Callout", "exclamationmark.bubble", "paragraph", "> [!NOTE] ", "")
  static let task = WritingAction("Create task from selection", "plus.circle", "createTask", "", "")
  static let insert = WritingAction("Insert", "plus", "insert", "", "")
  static let bar = [
    WritingAction("Text style", "textformat", "textStyles", "", ""),
    WritingAction("Lists", "list.bullet", "lists", "", "")
  ] + inline + [paragraphs[1], callout, code, task]

  var choices: [WritingAction]? {
    if command == "textStyles" { return Self.textStyles }
    if command == "lists" { return Self.lists }
    if marker == "==" { return Self.colors }
    return nil
  }
  var attribute: NSAttributedString.Key { .init("HaruStyle" + marker) }

  enum State: String {
    case off = "Off"
    case on = "On"
    case mixed = "Mixed"
  }
  func state(in storage: NSAttributedString, selection: NSRange) -> State {
    guard command == "wrap", selection.location != NSNotFound,
      NSMaxRange(selection) <= storage.length
    else { return .off }
    if selection.length == 0 {
      guard selection.location > 0 else { return .off }
      return storage.attribute(attribute, at: selection.location - 1, effectiveRange: nil) == nil
        ? .off : .on
    }
    var marked = false
    var plain = false
    storage.enumerateAttribute(attribute, in: selection) { value, _, stop in
      if value == nil { plain = true } else { marked = true }
      if plain && marked { stop.pointee = true }
    }
    return marked ? (plain ? .mixed : .on) : .off
  }
}

enum HighlightShade: String, CaseIterable {
  case yellow, orange, green, blue, purple, pink

  var color: PlatformColor {
    switch self {
    case .yellow: .systemYellow
    case .orange: .systemOrange
    case .green: .systemGreen
    case .blue: .systemBlue
    case .purple: .systemPurple
    case .pink: .systemPink
    }
  }

  var prefix: String { self == .yellow ? "" : "{\(rawValue)}" }

  static func read(_ value: String) -> HighlightShade {
    allCases.first { !$0.prefix.isEmpty && value.hasPrefix($0.prefix) } ?? .yellow
  }
}

extension WritingAction {
  static var colors: [WritingAction] {
    HighlightShade.allCases.map {
      WritingAction($0.rawValue.capitalized, "circle.fill", "highlight", $0.rawValue, "")
    } + [WritingAction("Remove highlight", "eraser", "highlight", "remove", "")]
  }

  func highlightEdit(_ body: String, selection: NSRange) -> Writing.Edit? {
    let source = body as NSString
    guard selection.location != NSNotFound, NSMaxRange(selection) <= source.length else { return nil }
    let spans = Writing.spans(body)
    var range = selection
    var value = source.substring(with: range)
    var existing = false
    for span in spans where ["highlight", "code", "inlineCode"].contains(span.kind) {
      let whole = NSRange(location: span.start, length: span.length)
      guard NSIntersectionRange(whole, selection).length > 0 ||
        (selection.length == 0 && NSLocationInRange(selection.location, whole)) else { continue }
      guard span.kind == "highlight", !existing,
        selection.location >= whole.location, NSMaxRange(selection) <= NSMaxRange(whole) else { return nil }
      range = whole
      let inner = source.substring(with: NSRange(location: span.start + 2, length: span.length - 4))
      value = String(inner.dropFirst(HighlightShade.read(inner).prefix.count))
      existing = true
    }
    let shade = marker == "==" && !existing ? HighlightShade.yellow : HighlightShade(rawValue: marker)
    guard existing || shade != nil, !value.isEmpty, !value.contains("\u{fffc}"),
      value.rangeOfCharacter(from: .newlines) == nil else { return nil }
    let opening = shade.map { "==" + $0.prefix } ?? ""
    let replacement = opening + value + (shade == nil ? "" : "==")
    let edited = source.replacingCharacters(in: range, with: replacement)
    if shade != nil && !Writing.spans(edited).contains(where: {
      $0.kind == "highlight" && $0.start == range.location && $0.length == replacement.utf16.count
    }) { return nil }
    return Writing.Edit(anchor: nil, body: edited, location: range.location + opening.utf16.count,
                        length: value.utf16.count)
  }
}

struct HighlightChoices: View {
  let perform: (WritingAction) -> Void
  var body: some View {
    ForEach(WritingAction.colors) { action in
      Button { perform(action) } label: {
        if let shade = HighlightShade(rawValue: action.marker) {
          Label { Text(verbatim: action.title) } icon: {
            Image(systemName: "circle.fill").foregroundStyle(Color(shade.color))
          }
        } else {
          Label("Remove highlight", systemImage: "eraser")
        }
      }
    }
  }
}
