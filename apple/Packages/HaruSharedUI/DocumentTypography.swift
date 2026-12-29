#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Centralized document typography and block-spacing system shared across Tasks, Notes, and Journal.
/// Keeps long-form document rendering independent from application chrome typography.
@MainActor enum HaruDocumentTypography {
  /// Default body font size (pt) at 1.0x editor scale.
  static let bodySize: CGFloat = 14.5
  static let journalBodySize: CGFloat = 16.5

  enum BlockKind: Hashable {
    case body
    case heading(Int)
    case listItem(indent: Int, firstInGroup: Bool, lastInGroup: Bool)
    case codeBlock(firstLine: Bool, lastLine: Bool)
    case tableAttachment
    case tableHeader(firstRow: Bool, lastRow: Bool)
    case tableRow(lastRow: Bool)
    case quote(firstLine: Bool, lastLine: Bool)
    case rule
    case empty
  }

  static func scale(for base: EditorFont) -> CGFloat {
    max(0.75, base.pointSize / bodySize)
  }

  static func bodyFont(scale: CGFloat = 1) -> EditorFont {
    .systemFont(ofSize: roundToHalf(bodySize * scale), weight: .regular)
  }

  static func boldBodyFont(for base: EditorFont) -> EditorFont {
    .systemFont(ofSize: base.pointSize, weight: .semibold)
  }

  static func headingFont(level: Int, base: EditorFont) -> EditorFont {
    let s = scale(for: base)
    let raw: CGFloat
    switch level {
    case 1: raw = 21
    case 2: raw = 18
    case 3: raw = 16
    default: raw = 15
    }
    return .systemFont(ofSize: roundToHalf(raw * s), weight: .semibold)
  }

  static func tableFont(header: Bool, base: EditorFont) -> EditorFont {
    let s = scale(for: base)
    return .systemFont(ofSize: roundToHalf(13.5 * s), weight: header ? .medium : .regular)
  }

  static func codeBlockFont(base: EditorFont) -> EditorFont {
    let s = scale(for: base)
    return .monospacedSystemFont(ofSize: roundToHalf(12 * s), weight: .regular)
  }

  static func inlineCodeFont(base: EditorFont) -> EditorFont {
    let s = scale(for: base)
    return .monospacedSystemFont(ofSize: roundToHalf(12.5 * s), weight: .regular)
  }

  /// Dynamic line-number gutter width (minimum 24 pt, expands for 3+ digit line counts).
  static func codeGutterWidth(lineCount: Int, scale s: CGFloat) -> CGFloat {
    let digits = max(2, String(max(1, lineCount)).count)
    return max(24 * s, CGFloat(digits) * 8.5 * s + 8 * s)
  }

  /// Leading text indent inside a code block: left card padding (12) + optional gutter + gap.
  static func codeContentLeadingIndent(lineCount: Int, scale s: CGFloat, showLineNumbers: Bool = true) -> CGFloat {
    guard showLineNumbers else { return 14 }
    return 12 + codeGutterWidth(lineCount: lineCount, scale: s) + 12
  }

  /// Builds a cached paragraph style for a fenced code block line with dynamic gutter indent
  /// and 4-column tab stops.
  static func codeBlockParagraphStyle(
    lineCount: Int,
    firstLine: Bool,
    lastLine: Bool,
    base: EditorFont,
    isFirstBlock: Bool,
    previousAfter: CGFloat,
    nextIsEmpty: Bool,
    showLineNumbers: Bool? = nil,
    wrapLines: Bool? = nil
  ) -> (style: NSParagraphStyle, effectiveAfter: CGFloat) {
    let showLineNumbers = showLineNumbers ?? HaruCodePresentation.showLineNumbers
    let wrapLines = wrapLines ?? HaruCodePresentation.wrapLines
    let s = scale(for: base)
    let digits = showLineNumbers ? max(2, String(max(1, lineCount)).count) : 0
    let desiredBefore: CGFloat = firstLine ? 16 * s : 0
    let desiredAfter: CGFloat = lastLine ? 16 * s : 0
    let before = isFirstBlock ? 0 : max(0, desiredBefore - previousAfter)
    let after = nextIsEmpty ? 0 : desiredAfter

    let key = CodeStyleCacheKey(
      digits: digits,
      wrapLines: wrapLines,
      scaleHalf: Int((s * 20).rounded()),
      beforeHalf: Int((before * 2).rounded()),
      afterHalf: Int((after * 2).rounded())
    )
    if let cached = codeStyleCache[key] {
      return (cached, after)
    }

    let style = NSMutableParagraphStyle()
    style.paragraphSpacingBefore = before
    style.paragraphSpacing = after
    style.minimumLineHeight = roundToHalf(19.5 * s)
    style.lineHeightMultiple = 1.3
    style.lineBreakMode = wrapLines ? .byWordWrapping : .byCharWrapping
    let leading = codeContentLeadingIndent(lineCount: lineCount, scale: s, showLineNumbers: showLineNumbers)
    style.firstLineHeadIndent = leading
    style.headIndent = leading
    style.tailIndent = -14
    let mono = codeBlockFont(base: base)
    let charWidth = (" " as NSString).size(withAttributes: [.font: mono]).width
    let tabStep = max(24, charWidth * 4)
    style.tabStops = (1...12).map { i in
      NSTextTab(textAlignment: .left, location: leading + CGFloat(i) * tabStep, options: [:])
    }
    style.defaultTabInterval = tabStep

    let immutable = style.copy() as! NSParagraphStyle
    if codeStyleCache.count > 256 { codeStyleCache.removeAll(keepingCapacity: true) }
    codeStyleCache[key] = immutable
    return (immutable, after)
  }

  private struct CodeStyleCacheKey: Hashable {
    let digits: Int
    let wrapLines: Bool
    let scaleHalf: Int
    let beforeHalf: Int
    let afterHalf: Int
  }

  private static var codeStyleCache: [CodeStyleCacheKey: NSParagraphStyle] = [:]

  static func captionFont(base: EditorFont) -> EditorFont {
    let s = scale(for: base)
    return .systemFont(ofSize: roundToHalf(12 * s), weight: .regular)
  }

  /// Desired vertical spacing before and after each block kind (at 1.0x scale).
  static func desiredSpacing(for kind: BlockKind, scale s: CGFloat) -> (before: CGFloat, after: CGFloat) {
    switch kind {
    case .heading(1): return (28 * s, 10 * s)
    case .heading(2): return (24 * s, 8 * s)
    case .heading(3): return (18 * s, 6 * s)
    case .heading: return (14 * s, 4 * s)
    case .body: return (0, 12 * s)
    case .listItem(_, let first, let last):
      return (first ? 6 * s : 0, last ? 12 * s : 3 * s)
    case .codeBlock(let first, let last):
      return (first ? 16 * s : 0, last ? 16 * s : 0)
    case .tableAttachment:
      return (16 * s, 16 * s)
    case .tableHeader(let first, let last):
      return (first ? 14 * s : 6 * s, last ? 16 * s : 8 * s)
    case .tableRow(let last):
      return (8 * s, last ? 16 * s : 8 * s)
    case .quote(let first, let last):
      return (first ? 12 * s : 0, last ? 12 * s : 3 * s)
    case .rule:
      return (20 * s, 20 * s)
    case .empty:
      return (0, 0)
    }
  }

  private struct StyleCacheKey: Hashable {
    let kind: BlockKind
    let scaleHalf: Int
    let beforeHalf: Int
    let afterHalf: Int
  }

  private static var styleCache: [StyleCacheKey: NSParagraphStyle] = [:]

  /// Builds (or retrieves from cache) a paragraph style for a block, avoiding additive gap doubling
  /// against the preceding block's `paragraphSpacing`.
  static func paragraphStyle(
    for kind: BlockKind,
    base: EditorFont,
    isFirstBlock: Bool,
    previousAfter: CGFloat,
    nextIsEmpty: Bool
  ) -> (style: NSParagraphStyle, effectiveAfter: CGFloat) {
    let s = scale(for: base)
    let desired = desiredSpacing(for: kind, scale: s)
    let before: CGFloat
    if isFirstBlock {
      before = 0
    } else if case .tableRow = kind {
      before = desired.before
    } else {
      before = max(0, desired.before - previousAfter)
    }
    let after: CGFloat
    if nextIsEmpty {
      after = 0
    } else {
      after = desired.after
    }

    let key = StyleCacheKey(
      kind: kind,
      scaleHalf: Int((s * 20).rounded()),
      beforeHalf: Int((before * 2).rounded()),
      afterHalf: Int((after * 2).rounded())
    )
    if let cached = styleCache[key] {
      return (cached, after)
    }

    let style = NSMutableParagraphStyle()
    style.paragraphSpacingBefore = before
    style.paragraphSpacing = after

    switch kind {
    case .heading(1):
      style.minimumLineHeight = roundToHalf(28 * s)
      style.lineHeightMultiple = 1.15
    case .heading(2):
      style.minimumLineHeight = roundToHalf(25 * s)
      style.lineHeightMultiple = 1.15
    case .heading(3):
      style.minimumLineHeight = roundToHalf(23 * s)
      style.lineHeightMultiple = 1.18
    case .heading:
      style.minimumLineHeight = roundToHalf(22 * s)
      style.lineHeightMultiple = 1.2
    case .body, .empty:
      style.minimumLineHeight = roundToHalf(22 * s)
      style.maximumLineHeight = 0
      style.lineHeightMultiple = 1.38
    case .listItem(let indent, _, _):
      style.minimumLineHeight = roundToHalf(22 * s)
      style.lineHeightMultiple = 1.38
      let levelIndent = CGFloat(indent) * 18 * s
      style.firstLineHeadIndent = levelIndent
      style.headIndent = levelIndent + 18 * s
    case .codeBlock:
      style.minimumLineHeight = roundToHalf(19.5 * s)
      style.lineHeightMultiple = 1.3
      style.firstLineHeadIndent = 14
      style.headIndent = 14
      style.tailIndent = -14
    case .tableAttachment:
      style.firstLineHeadIndent = 0
      style.headIndent = 0
      style.tailIndent = 0
    case .tableHeader, .tableRow:
      style.minimumLineHeight = roundToHalf(20 * s)
      style.lineHeightMultiple = 1.25
      style.firstLineHeadIndent = 12
      style.headIndent = 12
      style.tailIndent = -12
    case .quote:
      style.minimumLineHeight = roundToHalf(22 * s)
      style.lineHeightMultiple = 1.38
      style.firstLineHeadIndent = 16
      style.headIndent = 16
    case .rule:
      style.minimumLineHeight = roundToHalf(16 * s)
    }

    let immutable = style.copy() as! NSParagraphStyle
    if styleCache.count > 512 { styleCache.removeAll(keepingCapacity: true) }
    styleCache[key] = immutable
    return (immutable, after)
  }

  /// Default body paragraph style for unformatted / new typing context.
  static func defaultBodyStyle(base: EditorFont) -> NSParagraphStyle {
    paragraphStyle(
      for: .body, base: base, isFirstBlock: true, previousAfter: 0, nextIsEmpty: false
    ).style
  }

  static func defaultTypingAttributes(base: EditorFont) -> [NSAttributedString.Key: Any] {
    #if os(macOS)
      let color = NSColor.labelColor
    #else
      let color = UIColor.label
    #endif
    return [
      .font: base,
      .foregroundColor: color,
      .paragraphStyle: defaultBodyStyle(base: base),
    ]
  }

  /// Typing attributes for a fenced code block, derived from a single insertion context.
  /// All characters (including the first and the paragraph terminator) share this geometry.
  static func codeTypingAttributes(
    language: String,
    base: EditorFont,
    lineCount: Int = 1,
    firstLine: Bool = true
  ) -> [NSAttributedString.Key: Any] {
    #if os(macOS)
      let color = NSColor.labelColor
    #else
      let color = UIColor.label
    #endif
    let style = codeBlockParagraphStyle(
      lineCount: lineCount,
      firstLine: firstLine,
      lastLine: false,
      base: base,
      isFirstBlock: firstLine,
      previousAfter: 0,
      nextIsEmpty: false
    ).style
    return [
      .font: codeBlockFont(base: base),
      .foregroundColor: color,
      .paragraphStyle: style,
      RichRun.key("fence"): language,
    ]
  }

  private static func roundToHalf(_ value: CGFloat) -> CGFloat {
    (value * 2).rounded() / 2
  }
}

/// Editor presentation preferences for code blocks (stored outside Markdown so
/// standard Markdown fences stay clean and portable).
@MainActor enum HaruCodePresentation {
  private static let lineNumbersKey = "HaruCodeShowLineNumbers"
  private static let wrapLinesKey = "HaruCodeWrapLines"

  static var showLineNumbers: Bool {
    get {
      if UserDefaults.standard.object(forKey: lineNumbersKey) == nil { return true }
      return UserDefaults.standard.bool(forKey: lineNumbersKey)
    }
    set { UserDefaults.standard.set(newValue, forKey: lineNumbersKey) }
  }

  static var wrapLines: Bool {
    get { UserDefaults.standard.bool(forKey: wrapLinesKey) }
    set { UserDefaults.standard.set(newValue, forKey: wrapLinesKey) }
  }
}

/// Adaptive Light & Dark semantic syntax theme mapped from Tree-sitter capture kinds.
/// Only adjusts foreground color; never alters font metrics or block geometry.
@MainActor enum HaruSyntaxTheme {
  static let supportedLanguages: [(id: String, label: String)] = [
    ("auto", "Auto detect"),
    ("", "Plain text"),
    ("diff", "Diff"),
    ("swift", "Swift"),
    ("rust", "Rust"),
    ("python", "Python"),
    ("typescript", "TypeScript"),
    ("javascript", "JavaScript"),
    ("tsx", "TSX"),
    ("json", "JSON"),
    ("bash", "Shell"),
    ("sql", "SQL"),
    ("html", "HTML"),
    ("css", "CSS"),
    ("yaml", "YAML"),
    ("toml", "TOML"),
    ("go", "Go"),
    ("c", "C"),
    ("cpp", "C++"),
  ]

  static func displayLabel(for raw: String) -> String {
    let key = raw.split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() } ?? ""
    if let match = supportedLanguages.first(where: { $0.id == key }) {
      return match.label
    }
    switch key {
    case "rs": return "Rust"
    case "py": return "Python"
    case "js", "jsx": return "JavaScript"
    case "ts": return "TypeScript"
    case "sh", "shell", "zsh": return "Shell"
    case "yml": return "YAML"
    case "c++", "cc": return "C++"
    case "golang": return "Go"
    case "": return "Plain text"
    default: return key
    }
  }

  private static func adaptive(light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> PlatformColor {
    #if os(macOS)
      NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let c = isDark ? dark : light
        return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
      }
    #else
      UIColor { traits in
        let c = traits.userInterfaceStyle == .dark ? dark : light
        return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
      }
    #endif
  }

  private static let keywordColor = adaptive(light: (0.604, 0.259, 0.608), dark: (0.816, 0.545, 0.824))      // #9A429B
  private static let functionColor = adaptive(light: (0.157, 0.435, 0.635), dark: (0.424, 0.706, 0.933))     // #286FA2
  private static let typeColor = adaptive(light: (0.086, 0.502, 0.467), dark: (0.337, 0.761, 0.718))         // #168077
  private static let stringColor = adaptive(light: (0.224, 0.486, 0.275), dark: (0.494, 0.784, 0.545))       // #397C46
  private static let numberColor = adaptive(light: (0.682, 0.388, 0.184), dark: (0.890, 0.612, 0.420))       // #AE632F
  private static let constantColor = adaptive(light: (0.569, 0.376, 0.643), dark: (0.769, 0.592, 0.839))     // #9160A4
  private static let commentColor = adaptive(light: (0.510, 0.522, 0.545), dark: (0.557, 0.573, 0.600))      // #82858B
  private static let propertyColor = adaptive(light: (0.157, 0.435, 0.635), dark: (0.518, 0.741, 0.914))
  private static let operatorColor = adaptive(light: (0.333, 0.349, 0.380), dark: (0.651, 0.675, 0.722))     // #555961
  private static let diffAddColor = adaptive(light: (0.165, 0.502, 0.255), dark: (0.451, 0.808, 0.525))
  private static let diffDeleteColor = adaptive(light: (0.749, 0.212, 0.227), dark: (0.933, 0.471, 0.486))

  static func color(for kind: String) -> PlatformColor? {
    switch kind {
    case "keyword": return keywordColor
    case "codeFunction": return functionColor
    case "codeType": return typeColor
    case "codeString": return stringColor
    case "codeNumber": return numberColor
    case "codeConstant": return constantColor
    case "codeComment": return commentColor
    case "codeProperty": return propertyColor
    case "codeOperator": return operatorColor
    case "codeDiffAdd": return diffAddColor
    case "codeDiffDelete": return diffDeleteColor
    default: return nil
    }
  }
}

/// Bounded in-memory cache for Tree-sitter block highlights so scrolling, resizing,
/// theme changes, and unrelated paragraph edits never re-run Tree-sitter.
/// Synchronous reads serve already-parsed blocks; misses on the editor path are
/// parsed asynchronously through incremental Tree-sitter sessions.
@MainActor enum HaruCodeHighlightCache {
  struct Token: Equatable, Sendable {
    let start: Int
    let length: Int
    let kind: String
  }

  private struct Key: Hashable, Sendable {
    let language: String
    let source: String
  }

  private struct SessionKey: Hashable {
    let storage: ObjectIdentifier
    let slot: Int
  }

  private static var cache: [Key: [Token]] = [:]
  private static let maxEntries = 256
  private static var sessions: [SessionKey: String] = [:]
  private static var inFlight: [Key: [@MainActor () -> Void]] = [:]
  private static var generation: UInt64 = 0

  private static func normalized(_ language: String) -> String {
    language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  static func cachedTokens(language: String, source: String) -> [Token]? {
    let lang = normalized(language)
    guard !lang.isEmpty, !source.isEmpty else { return [] }
    return cache[Key(language: lang, source: source)]
  }

  /// Synchronous cache-or-parse path used by non-editor callers and tests.
  static func tokens(language: String, source: String) -> [Token] {
    let lang = normalized(language)
    guard !lang.isEmpty, !source.isEmpty else { return [] }
    let key = Key(language: lang, source: source)
    if let hit = cache[key] {
      HaruEditorTrace.count("highlight.cacheHits")
      return hit
    }
    HaruEditorTrace.count("highlight.cacheMisses")
    HaruEditorTrace.count("highlight.sourceBytes", UInt64(source.utf8.count))
    let trace = HaruEditorTrace.begin("haruHighlightCode")
    let spans = haruHighlightCode(language: lang, source: source)
    trace.end()
    let result = spans.map { Token(start: Int($0.start), length: Int($0.length), kind: $0.kind) }
    store(key: key, tokens: result)
    return result
  }

  private static func store(key: Key, tokens: [Token]) {
    if cache.count >= maxEntries, cache[key] == nil {
      cache.removeAll(keepingCapacity: true)
    }
    cache[key] = tokens
  }

  /// Returns cached tokens immediately, or schedules an incremental background
  /// parse and invokes `completion` on the main actor once the block is ready.
  static func requestTokens(
    language: String,
    source: String,
    storage: ObjectIdentifier,
    slot: Int,
    completion: @escaping @MainActor () -> Void
  ) -> [Token]? {
    let lang = normalized(language)
    guard !lang.isEmpty, !source.isEmpty else { return [] }
    let key = Key(language: lang, source: source)
    if let hit = cache[key] { return hit }
    // Small blocks parse cheaper than a task hop and keep immediate feedback
    // while typing; large blocks move to an incremental background session.
    if source.utf8.count <= 4096 {
      return tokens(language: language, source: source)
    }
    if inFlight[key] != nil {
      inFlight[key]?.append(completion)
      return nil
    }
    inFlight[key] = [completion]
    let sessionKey = SessionKey(storage: storage, slot: slot)
    let sessionID: String
    if let existing = sessions[sessionKey] {
      sessionID = existing
    } else {
      if sessions.count >= 128 {
        for id in sessions.values { haruHighlightSessionClose(sessionId: id) }
        sessions.removeAll(keepingCapacity: true)
      }
      let id = UUID().uuidString
      sessions[sessionKey] = id
      sessionID = id
    }
    generation &+= 1
    let requestGeneration = generation
    HaruEditorTrace.count("highlight.asyncRequests")
    HaruEditorTrace.count("highlight.sourceBytes", UInt64(source.utf8.count))
    Task.detached(priority: .userInitiated) {
      let trace = HaruEditorTrace.begin("haruHighlightCode")
      let spans = haruHighlightSessionParse(
        sessionId: sessionID, language: lang, source: source)
      trace.end()
      let tokens = spans.map { Token(start: Int($0.start), length: Int($0.length), kind: $0.kind) }
      await MainActor.run {
        HaruCodeHighlightCache.finish(
          key: key, tokens: tokens, generation: requestGeneration)
      }
    }
    return nil
  }

  private static func finish(key: Key, tokens: [Token], generation requestGeneration: UInt64) {
    // A newer request for the same block may have superseded this one; the cache
    // remains content-addressed, so only completions for the current generation run.
    store(key: key, tokens: tokens)
    guard requestGeneration == generation || inFlight[key] != nil else { return }
    let completions = inFlight.removeValue(forKey: key) ?? []
    for completion in completions { completion() }
  }

  static func clear() {
    for id in sessions.values { haruHighlightSessionClose(sessionId: id) }
    sessions.removeAll(keepingCapacity: false)
    inFlight.removeAll(keepingCapacity: false)
    cache.removeAll(keepingCapacity: false)
  }
}
