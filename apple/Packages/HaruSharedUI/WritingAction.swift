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
    case "bold": return inline.first { $0.marker == "**" }
    case "italic": return inline.first { $0.marker == "*" }
    case "underline": return inline.first { $0.marker == "++" }
    case "highlight": return inline.first { $0.marker == "==" }
    case "strike", "strikethrough": return inline.first { $0.marker == "~~" }
    case "code", "inlinecode": return inline.first { $0.marker == "`" }
    case "link": return inline.first { $0.command == "link" }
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

// MARK: - Canonical Editor Command Registry

/// Single source of truth for slash-command metadata, aliases, symbols, and Markdown shortcuts.
/// All rich-text discovery surfaces derive their shortcuts and matching from this registry.
struct EditorCommandDescriptor: Identifiable {
  let id: String
  let title: String
  let aliases: [String]
  let symbol: String?
  let shortcut: String?
  let insertion: String
  let order: Int

  func matchRank(for normalizedQuery: String) -> Int {
    guard !normalizedQuery.isEmpty else { return 1 }
    let loweredID = id.lowercased()
    let loweredTitle = title.lowercased()
    if loweredID == normalizedQuery || aliases.contains(where: { $0 == normalizedQuery }) {
      return 6
    }
    if loweredTitle == normalizedQuery { return 5 }
    if loweredTitle.hasPrefix(normalizedQuery) { return 4 }
    if loweredID.hasPrefix(normalizedQuery) || aliases.contains(where: { $0.hasPrefix(normalizedQuery) }) {
      return 3
    }
    if loweredTitle.contains(normalizedQuery) || aliases.contains(where: { $0.contains(normalizedQuery) }) {
      return 2
    }
    return 0
  }
}

enum EditorCommandRegistry {
  static let descriptors: [EditorCommandDescriptor] = [
    .init(id: "body", title: "Text", aliases: ["paragraph", "plain", "본문", "텍스트"], symbol: "paragraph", shortcut: nil, insertion: "", order: 0),
    .init(id: "h1", title: "Heading 1", aliases: ["heading", "heading 1", "title", "제목", "제목1"], symbol: "textformat.size", shortcut: "#", insertion: "# ", order: 1),
    .init(id: "h2", title: "Heading 2", aliases: ["heading", "heading 2", "subtitle", "제목", "제목2"], symbol: "textformat.size", shortcut: "##", insertion: "## ", order: 2),
    .init(id: "h3", title: "Heading 3", aliases: ["heading", "heading 3", "제목", "제목3"], symbol: "textformat.size", shortcut: "###", insertion: "### ", order: 3),
    .init(id: "ul", title: "Bulleted list", aliases: ["bullet", "bullets", "list", "unordered", "글머리", "목록"], symbol: "list.bullet", shortcut: "-", insertion: "• ", order: 4),
    .init(id: "ol", title: "Numbered list", aliases: ["number", "numbered", "ordered", "번호"], symbol: "list.number", shortcut: "1.", insertion: "1. ", order: 5),
    .init(id: "todo", title: "Checklist", aliases: ["check", "checkbox", "task list", "체크리스트", "할일"], symbol: "checklist", shortcut: "[]", insertion: "- [ ] ", order: 6),
    .init(id: "media", title: "Insert media", aliases: ["image", "photo", "picture", "screenshot", "svg", "video", "이미지", "사진"], symbol: "photo", shortcut: nil, insertion: "", order: 7),
    .init(id: "draw", title: "Drawing", aliases: ["sketch", "pencil", "그리기"], symbol: "pencil.tip", shortcut: nil, insertion: "", order: 8),
    .init(id: "file", title: "Attach file", aliases: ["attachment", "upload", "pdf", "파일", "첨부"], symbol: "paperclip", shortcut: nil, insertion: "", order: 9),
    .init(id: "audio", title: "Record audio", aliases: ["voice", "mic", "녹음", "음성"], symbol: "waveform", shortcut: nil, insertion: "", order: 10),
    .init(id: "blockquote", title: "Quote", aliases: ["quote", "citation", "인용"], symbol: "text.quote", shortcut: ">", insertion: "> ", order: 11),
    .init(id: "callout", title: "Callout", aliases: ["note", "admonition", "banner", "콜아웃"], symbol: "exclamationmark.bubble", shortcut: "!!", insertion: "> [!NOTE] ", order: 12),
    .init(id: "collapse", title: "Collapsible section", aliases: ["toggle", "fold", "details", "collapsible", "접기", "토글"], symbol: "chevron.up.chevron.down", shortcut: ">>>", insertion: "", order: 13),
    .init(id: "fence", title: "Code block", aliases: ["code", "code block", "snippet", "코드", "코드 블록"], symbol: "chevron.left.forwardslash.chevron.right", shortcut: "```", insertion: "```\n\n```", order: 14),
    .init(id: "table", title: "Table", aliases: ["grid", "표", "테이블"], symbol: "tablecells", shortcut: "|--", insertion: "| Heading | Heading |\n| --- | --- |\n|   |   |", order: 15),
    .init(id: "hr", title: "Divider", aliases: ["divider", "line", "rule", "separator", "구분선"], symbol: "minus", shortcut: "---", insertion: "---\n", order: 16),
    .init(id: "date", title: "Date", aliases: ["today", "calendar", "날짜"], symbol: "calendar", shortcut: nil, insertion: "", order: 17),
    .init(id: "mermaid", title: "Mermaid diagram", aliases: ["diagram", "flowchart", "chart", "다이어그램", "플로우차트"], symbol: "point.3.connected.trianglepath.dotted", shortcut: nil, insertion: "```mermaid", order: 18),
    .init(id: "latex", title: "Equation", aliases: ["math", "formula", "tex", "수식"], symbol: "function", shortcut: "$$", insertion: "$$", order: 19),
    .init(id: "footnote", title: "Footnote", aliases: ["각주"], symbol: "text.append", shortcut: "[^1]", insertion: "[^1]", order: 20),
    .init(id: "task", title: "Task", aliases: ["embed task", "issue", "작업"], symbol: "checkmark.circle", shortcut: nil, insertion: "", order: 21),
    .init(id: "note", title: "Note", aliases: ["embed note", "document", "노트", "문서"], symbol: "doc.text", shortcut: nil, insertion: "", order: 22),
    .init(id: "journal", title: "Journal entry", aliases: ["embed journal", "일기"], symbol: "book.closed", shortcut: nil, insertion: "", order: 23),
    .init(id: "labels", title: "Labels", aliases: ["label", "tag", "라벨", "태그"], symbol: "tag", shortcut: nil, insertion: "", order: 24),
    .init(id: "subtask", title: "Subtask", aliases: ["sub-task", "하위 작업"], symbol: "list.bullet.indent", shortcut: nil, insertion: "", order: 25),
    .init(id: "h4", title: "Heading 4", aliases: ["heading 4", "제목4"], symbol: "textformat.size", shortcut: "####", insertion: "#### ", order: 26),
    .init(id: "h5", title: "Heading 5", aliases: ["heading 5", "제목5"], symbol: "textformat.size", shortcut: "#####", insertion: "##### ", order: 27),
    .init(id: "h6", title: "Heading 6", aliases: ["heading 6", "제목6"], symbol: "textformat.size", shortcut: "######", insertion: "###### ", order: 28),
    .init(id: "bold", title: "Bold", aliases: ["strong", "굵게"], symbol: "bold", shortcut: "**", insertion: "****", order: 29),
    .init(id: "italic", title: "Italic", aliases: ["emphasis", "기울임"], symbol: "italic", shortcut: "*", insertion: "**", order: 30),
    .init(id: "underline", title: "Underline", aliases: ["밑줄"], symbol: "underline", shortcut: "++", insertion: "++++", order: 31),
    .init(id: "strike", title: "Strikethrough", aliases: ["strikethrough", "취소선"], symbol: "strikethrough", shortcut: "~~", insertion: "~~~~", order: 32),
    .init(id: "highlight", title: "Highlight", aliases: ["mark", "형광펜"], symbol: "highlighter", shortcut: "==", insertion: "====", order: 33),
    .init(id: "code", title: "Inline code", aliases: ["monospace", "인라인 코드"], symbol: "chevron.left.forwardslash.chevron.right", shortcut: "`", insertion: "``", order: 34),
    .init(id: "link", title: "Link", aliases: ["url", "hyperlink", "링크"], symbol: "link", shortcut: nil, insertion: "", order: 35),
  ]

  static let byID: [String: EditorCommandDescriptor] = Dictionary(
    uniqueKeysWithValues: descriptors.map { ($0.id, $0) }
  )

  static func shortcut(for commandID: String) -> String? {
    if commandID == "equation" { return byID["latex"]?.shortcut }
    return byID[commandID]?.shortcut
  }

  static func orderIndex(for commandID: String) -> Int {
    byID[commandID]?.order ?? descriptors.count
  }
}

// MARK: - Bundled Emoji Shortcode Completion

struct EmojiCandidate: Identifiable, Equatable {
  let id: String
  let glyph: String
  let shortcode: String
  let keywords: [String]
}

enum EmojiCompletionCatalog {
  static let entries: [EmojiCandidate] = [
    .init(id: "check", glyph: "✅", shortcode: "white_check_mark", keywords: ["check", "done", "yes", "ok", "완료", "체크"]),
    .init(id: "heavy_check", glyph: "✔️", shortcode: "heavy_check_mark", keywords: ["check", "done", "tick"]),
    .init(id: "ballot_check", glyph: "☑️", shortcode: "ballot_box_with_check", keywords: ["check", "box", "todo"]),
    .init(id: "cross", glyph: "❌", shortcode: "x", keywords: ["cross", "no", "cancel", "fail", "취소"]),
    .init(id: "warning", glyph: "⚠️", shortcode: "warning", keywords: ["warn", "alert", "caution", "주의", "경고"]),
    .init(id: "fire", glyph: "🔥", shortcode: "fire", keywords: ["hot", "flame", "urgent", "불"]),
    .init(id: "sparkles", glyph: "✨", shortcode: "sparkles", keywords: ["sparkle", "new", "magic", "반짝"]),
    .init(id: "rocket", glyph: "🚀", shortcode: "rocket", keywords: ["launch", "ship", "release", "배포", "로켓"]),
    .init(id: "tada", glyph: "🎉", shortcode: "tada", keywords: ["party", "celebrate", "congrats", "축하"]),
    .init(id: "bug", glyph: "🐛", shortcode: "bug", keywords: ["issue", "insect", "버그"]),
    .init(id: "bulb", glyph: "💡", shortcode: "bulb", keywords: ["idea", "tip", "light", "아이디어"]),
    .init(id: "memo", glyph: "📝", shortcode: "memo", keywords: ["note", "write", "doc", "메모"]),
    .init(id: "calendar", glyph: "📅", shortcode: "date", keywords: ["calendar", "schedule", "날짜", "일정"]),
    .init(id: "clock", glyph: "⏰", shortcode: "alarm_clock", keywords: ["time", "reminder", "시간", "알림"]),
    .init(id: "pin", glyph: "📌", shortcode: "pushpin", keywords: ["pin", "important", "고정"]),
    .init(id: "link", glyph: "🔗", shortcode: "link", keywords: ["url", "chain", "링크"]),
    .init(id: "lock", glyph: "🔒", shortcode: "lock", keywords: ["private", "secure", "잠금"]),
    .init(id: "star", glyph: "⭐️", shortcode: "star", keywords: ["favorite", "important", "별"]),
    .init(id: "heart", glyph: "❤️", shortcode: "heart", keywords: ["love", "like", "하트"]),
    .init(id: "thumbsup", glyph: "👍", shortcode: "thumbsup", keywords: ["+1", "approve", "good", "좋아요"]),
    .init(id: "thumbsdown", glyph: "👎", shortcode: "thumbsdown", keywords: ["-1", "disapprove"]),
    .init(id: "eyes", glyph: "👀", shortcode: "eyes", keywords: ["look", "review", "watching", "리뷰"]),
    .init(id: "thinking", glyph: "🤔", shortcode: "thinking", keywords: ["think", "hmm", "question", "고민"]),
    .init(id: "smile", glyph: "😊", shortcode: "blush", keywords: ["smile", "happy", "미소"]),
    .init(id: "clap", glyph: "👏", shortcode: "clap", keywords: ["applause", "bravo", "박수"]),
    .init(id: "pray", glyph: "🙏", shortcode: "pray", keywords: ["thanks", "please", "감사"]),
    .init(id: "wrench", glyph: "🔧", shortcode: "wrench", keywords: ["fix", "tool", "config", "수정"]),
    .init(id: "hammer", glyph: "🔨", shortcode: "hammer", keywords: ["build", "tool", "빌드"]),
    .init(id: "package", glyph: "📦", shortcode: "package", keywords: ["box", "ship", "release", "패키지"]),
    .init(id: "zap", glyph: "⚡️", shortcode: "zap", keywords: ["fast", "lightning", "performance", "번개"]),
    .init(id: "seedling", glyph: "🌱", shortcode: "seedling", keywords: ["grow", "start", "새싹"]),
    .init(id: "coffee", glyph: "☕️", shortcode: "coffee", keywords: ["break", "morning", "커피"]),
    .init(id: "book", glyph: "📖", shortcode: "book", keywords: ["read", "docs", "책", "문서"]),
    .init(id: "chart", glyph: "📈", shortcode: "chart_with_upwards_trend", keywords: ["metrics", "growth", "그래프"]),
    .init(id: "target", glyph: "🎯", shortcode: "dart", keywords: ["goal", "focus", "목표"]),
    .init(id: "hourglass", glyph: "⏳", shortcode: "hourglass_flowing_sand", keywords: ["wait", "pending", "대기"]),
  ]

  static func search(_ rawQuery: String, limit: Int = 8) -> [EmojiCandidate] {
    let q = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return Array(entries.prefix(limit)) }
    let ranked: [(Int, EmojiCandidate)] = entries.compactMap { entry in
      if entry.shortcode == q || entry.id == q { return (5, entry) }
      if entry.shortcode.hasPrefix(q) || entry.id.hasPrefix(q) { return (4, entry) }
      if entry.keywords.contains(where: { $0 == q }) { return (4, entry) }
      if entry.keywords.contains(where: { $0.hasPrefix(q) }) { return (3, entry) }
      if entry.shortcode.contains(q) || entry.keywords.contains(where: { $0.contains(q) }) { return (2, entry) }
      return nil
    }
    return ranked.sorted { $0.0 > $1.0 }.prefix(limit).map(\.1)
  }
}
