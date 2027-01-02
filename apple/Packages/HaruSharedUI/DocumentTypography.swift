#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Unified outer-card and content layout contract shared by code blocks,
/// Mermaid/LaTeX source & preview cards, and callout containers.
/// Used by paragraph styling, card drawing, hit testing, hover overlays, and block sizing.
struct HaruBlockLayoutMetrics: Equatable {
  let externalSpacing: CGFloat
  let topPadding: CGFloat
  let bottomPadding: CGFloat
  let codeTopPadding: CGFloat
  let codeBottomPadding: CGFloat
  let codeLineSpacing: CGFloat
  let quotePadding: CGFloat
  let horizontalPadding: CGFloat
  let cornerRadius: CGFloat
  let codeLineHeight: CGFloat
  let emptySourceMinHeight: CGFloat
  let codeGutterGap: CGFloat
  let calloutLeadingIndent: CGFloat
  let calloutIconSize: CGFloat
  let calloutIconLeading: CGFloat

  static func forScale(_ s: CGFloat) -> HaruBlockLayoutMetrics {
    let clamped = max(0.75, s)
    return HaruBlockLayoutMetrics(
      externalSpacing: ((16 * clamped) * 2).rounded() / 2,
      topPadding: 12,
      bottomPadding: 12,
      codeTopPadding: 15,
      codeBottomPadding: 15,
      codeLineSpacing: ((3 * clamped) * 2).rounded() / 2,
      quotePadding: ((4 * clamped) * 2).rounded() / 2,
      horizontalPadding: 14,
      cornerRadius: 7,
      codeLineHeight: ((17 * clamped) * 2).rounded() / 2,
      emptySourceMinHeight: 44,
      codeGutterGap: 12,
      calloutLeadingIndent: 38,
      calloutIconSize: 15,
      calloutIconLeading: 13
    )
  }

  static let standard = forScale(1)
}

/// Centralized document typography and block-spacing system shared across Tasks, Notes, and Journal.
/// Keeps long-form document rendering independent from application chrome typography.
@MainActor enum HaruDocumentTypography {
  /// Default body font size (pt) at 1.0x editor scale.
  static let bodySize: CGFloat = 14.5
  static let journalBodySize: CGFloat = 16.5

  /// Single line-height driver for continuous body, quote, and callout text.
  /// TextKit 2 includes `lineHeightMultiple` in both populated and empty-line
  /// selection rects, while `lineSpacing` is included only for empty lines and
  /// therefore makes populated and empty carets disagree in height.
  #if os(macOS)
    // AppKit places extra leading above the baseline but centers the insertion
    // indicator in the entire line. Use the font's own ascent and descent.
    static let continuousLineHeightMultiple: CGFloat = 1
  #else
    static let continuousLineHeightMultiple: CGFloat = 1.17
  #endif

  enum BlockKind: Hashable {
    case body
    case heading(Int)
    case listItem(indent: Int, firstInGroup: Bool, lastInGroup: Bool)
    case codeBlock(firstLine: Bool, lastLine: Bool)
    case tableAttachment
    case tableHeader(firstRow: Bool, lastRow: Bool)
    case tableRow(lastRow: Bool)
    case quote(firstLine: Bool, lastLine: Bool)
    case callout(firstLine: Bool, lastLine: Bool)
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
    return .monospacedSystemFont(ofSize: base.pointSize, weight: .regular)
  }

  /// Dynamic line-number gutter width (minimum 24 pt, expands for 3+ digit line counts).
  static func codeGutterWidth(lineCount: Int, scale s: CGFloat) -> CGFloat {
    codeGutterWidth(digits: String(max(1, lineCount)).count, scale: s)
  }

  static func codeGutterWidth(digits: Int, scale s: CGFloat) -> CGFloat {
    return max(24 * s, CGFloat(max(2, digits)) * 8.5 * s + 8 * s)
  }

  /// Leading text indent inside a code block: left card padding + optional gutter + gap.
  static func codeContentLeadingIndent(lineCount: Int, scale s: CGFloat, showLineNumbers: Bool = true) -> CGFloat {
    let metrics = HaruBlockLayoutMetrics.forScale(s)
    guard showLineNumbers else { return metrics.horizontalPadding }
    return metrics.codeGutterGap + codeGutterWidth(lineCount: lineCount, scale: s) + metrics.codeGutterGap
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
    let metrics = HaruBlockLayoutMetrics.forScale(s)
    let digits = showLineNumbers ? max(2, String(max(1, lineCount)).count) : 0
    let desiredBefore: CGFloat = firstLine ? metrics.externalSpacing + metrics.codeTopPadding : 0
    let desiredAfter: CGFloat = lastLine
      ? metrics.externalSpacing + metrics.codeBottomPadding
      : metrics.codeLineSpacing
    let before = isFirstBlock ? 0 : (firstLine ? max(metrics.codeTopPadding, desiredBefore - previousAfter) : 0)
    let after = desiredAfter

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
    style.minimumLineHeight = 0
    style.maximumLineHeight = 0
    style.lineHeightMultiple = continuousLineHeightMultiple
    style.lineSpacing = 0
    style.lineBreakMode = wrapLines ? .byWordWrapping : .byCharWrapping
    let leading = codeContentLeadingIndent(lineCount: lineCount, scale: s, showLineNumbers: showLineNumbers)
    style.firstLineHeadIndent = leading
    style.headIndent = leading
    style.tailIndent = -metrics.horizontalPadding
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
    let blockGap = roundToHalf(16 * s)
    switch kind {
    case .heading(1): return (28 * s, blockGap)
    case .heading(2): return (24 * s, blockGap)
    case .heading(3): return (18 * s, blockGap)
    case .heading: return (14 * s, blockGap)
    case .body: return (0, blockGap)
    case .listItem(_, let first, let last):
      return (first ? blockGap : 0, last ? blockGap : roundToHalf(7 * s))
    case .codeBlock(let first, let last):
      let metrics = HaruBlockLayoutMetrics.forScale(s)
      return (
        first ? metrics.externalSpacing + metrics.codeTopPadding : 0,
        last ? metrics.externalSpacing + metrics.codeBottomPadding : metrics.codeLineSpacing
      )
    case .tableAttachment:
      return (blockGap, blockGap)
    case .tableHeader(let first, let last):
      return (first ? blockGap : 6 * s, last ? blockGap : 8 * s)
    case .tableRow(let last):
      return (8 * s, last ? blockGap : 8 * s)
    case .quote(let first, let last):
      let metrics = HaruBlockLayoutMetrics.forScale(s)
      return (
        first ? metrics.externalSpacing + metrics.quotePadding : 0,
        last ? metrics.externalSpacing + metrics.quotePadding : roundToHalf(4 * s)
      )
    case .callout(let first, let last):
      let metrics = HaruBlockLayoutMetrics.forScale(s)
      return (
        first ? metrics.externalSpacing + metrics.topPadding : 0,
        last ? metrics.externalSpacing + metrics.bottomPadding : 4 * s
      )
    case .rule:
      return (blockGap, blockGap)
    case .empty:
      return (0, blockGap)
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
    if case .callout(true, _) = kind {
      let metrics = HaruBlockLayoutMetrics.forScale(s)
      before = isFirstBlock ? 0 : max(metrics.topPadding, desired.before - previousAfter)
    } else if case .quote(true, _) = kind {
      let metrics = HaruBlockLayoutMetrics.forScale(s)
      before = isFirstBlock ? metrics.quotePadding : max(metrics.quotePadding, desired.before - previousAfter)
    } else if isFirstBlock {
      before = 0
    } else if case .tableRow = kind {
      before = desired.before
    } else {
      before = max(0, desired.before - previousAfter)
    }
    let after = desired.after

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
      style.minimumLineHeight = 0
      style.maximumLineHeight = 0
      style.lineHeightMultiple = continuousLineHeightMultiple
      style.lineSpacing = 0
    case .listItem(let indent, _, _):
      style.minimumLineHeight = 0
      style.maximumLineHeight = 0
      style.lineHeightMultiple = continuousLineHeightMultiple
      style.lineSpacing = 0
      // Shared measured marker column so bullets, checkboxes, and single-digit
      // ordered numbers align wrapped text to the same content edge per depth.
      let measuredDigitWidth = ("9. " as NSString).size(withAttributes: [.font: base]).width
      let markerColumn = max(roundToHalf(18 * s), roundToHalf(measuredDigitWidth + 2 * s))
      let levelIndent = CGFloat(indent) * markerColumn
      style.firstLineHeadIndent = levelIndent
      style.headIndent = levelIndent + markerColumn
      style.tabStops = [NSTextTab(textAlignment: .left, location: levelIndent + markerColumn)]
    case .codeBlock:
      let metrics = HaruBlockLayoutMetrics.forScale(s)
      style.minimumLineHeight = 0
      style.maximumLineHeight = 0
      style.lineHeightMultiple = continuousLineHeightMultiple
      style.lineSpacing = 0
      style.firstLineHeadIndent = metrics.horizontalPadding
      style.headIndent = metrics.horizontalPadding
      style.tailIndent = -metrics.horizontalPadding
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
      style.minimumLineHeight = 0
      style.maximumLineHeight = 0
      style.lineHeightMultiple = continuousLineHeightMultiple
      style.lineSpacing = 0
      style.firstLineHeadIndent = 18
      style.headIndent = 18
      style.tailIndent = -14
    case .callout:
      let metrics = HaruBlockLayoutMetrics.forScale(s)
      style.minimumLineHeight = 0
      style.maximumLineHeight = 0
      style.lineHeightMultiple = continuousLineHeightMultiple
      style.lineSpacing = 0
      style.firstLineHeadIndent = metrics.calloutLeadingIndent
      style.headIndent = metrics.calloutLeadingIndent
      style.tailIndent = -metrics.horizontalPadding
    case .rule:
      style.minimumLineHeight = roundToHalf(16 * s)
    }

    #if os(macOS)
      if case .heading = kind {
        style.minimumLineHeight = 0
        style.lineHeightMultiple = 1
      }
    #endif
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

  /// Reuse the style painted with the actual list neighbours and indentation.
  /// A trailing empty body must never inherit the preceding list terminator.
  static func insertionStyle(in storage: NSTextStorage, at offset: Int,
    context: RichDocument.InsertionContext, base: EditorFont) -> NSParagraphStyle {
    if case .list = context {
      let start = storage.mutableString.lineRange(for: NSRange(location: offset, length: 0)).location
      if start < storage.length,
        let style = storage.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle {
        return style
      }
    }
    return defaultBodyStyle(base: base)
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
    firstLine: Bool = true,
    blockId: String? = nil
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
      nextIsEmpty: false,
      showLineNumbers: ["latex-source", "mermaid-source"].contains(language) ? false : nil
    ).style
    var attributes: [NSAttributedString.Key: Any] = [
      .font: codeBlockFont(base: base),
      .foregroundColor: color,
      .paragraphStyle: style,
      RichRun.key("fence"): language,
    ]
    if let blockId { attributes[RichRun.key("blockId")] = blockId }
    return attributes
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
    let length: Int
    let digestA: UInt64
    let digestB: UInt64
  }

  private struct Entry {
    var tokens: [Token]
    var cost: Int
    var lastUse: UInt64
  }

  private struct SessionKey: Hashable, Sendable {
    let storage: ObjectIdentifier
    let slot: Int
  }

  private struct SessionState {
    let id: String
    var lastUse: UInt64
  }

  private struct Request {
    let key: Key
    let language: String
    let source: String
    let sessionID: String
    let serial: UInt64
    var completions: [@MainActor () -> Void]
  }

  private struct RunningJob {
    let serial: UInt64
    let request: Request
  }

  // Bound memory by token count and source size instead of clearing the whole
  // cache at a fixed entry count (which caused synchronized rebuild spikes).
  private static var cache: [Key: Entry] = [:]
  private static var cacheCost = 0
  private static let maxEntries = 512
  private static let maxCost = 8 * 1024 * 1024
  private static let maxSessions = 128
  private static let maxConcurrentParses = 4

  private static var sessions: [SessionKey: SessionState] = [:]
  private static var pending: [SessionKey: Request] = [:]
  private static var running: [SessionKey: RunningJob] = [:]
  private static var waiting: [SessionKey] = []
  private static var activeParses = 0
  private static var tick: UInt64 = 0
  private static var serial: UInt64 = 0

  private static func normalized(_ language: String) -> String {
    language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  private static func nextTick() -> UInt64 {
    tick &+= 1
    return tick
  }

  /// Content identity without retaining the full source string in the cache.
  /// Two independent 64-bit accumulators keep accidental collisions negligible
  /// for in-memory syntax tokens.
  private static func key(language: String, source: String) -> Key {
    var a: UInt64 = 0xcbf2_9ce4_8422_2325
    var b: UInt64 = 0x9e37_79b9_7f4a_7c15
    var count = 0
    func mix(_ buffer: UnsafeBufferPointer<UInt8>) {
      count = buffer.count
      for byte in buffer {
        let value = UInt64(byte)
        a = (a ^ value) &* 0x0000_0100_0000_01b3
        b = ((b &+ value) &* 0x0000_0100_0000_01b3) ^ (b >> 29)
      }
    }
    // A slice of NSTextStorage may be a noncontiguous NSString. Swift's
    // UTF-8 iterator then fetches individual code units through AppKit.
    if source.utf8.withContiguousStorageIfAvailable({ mix($0) }) == nil {
      let text = source as NSString
      if text.length > 0 {
        withUnsafeTemporaryAllocation(of: unichar.self, capacity: text.length) { units in
          text.getCharacters(units.baseAddress!, range: NSRange(location: 0, length: units.count))
          var utf8 = String(decoding: units, as: UTF16.self)
          utf8.withUTF8 { mix($0) }
        }
      }
    }
    return Key(
      language: language, length: count,
      digestA: a ^ UInt64(count), digestB: b ^ (UInt64(count) << 32))
  }

  private static func lookup(_ key: Key) -> [Token]? {
    guard cache[key] != nil else { return nil }
    cache[key]?.lastUse = nextTick()
    return cache[key]?.tokens
  }

  private static func store(key: Key, tokens: [Token]) {
    let cost = 128 + tokens.count * 24
    if let existing = cache[key] { cacheCost -= existing.cost }
    cache[key] = Entry(tokens: tokens, cost: cost, lastUse: nextTick())
    cacheCost += cost
    while cache.count > maxEntries || cacheCost > maxCost, !cache.isEmpty {
      guard let victim = cache.min(by: { $0.value.lastUse < $1.value.lastUse })?.key else {
        break
      }
      if let removed = cache.removeValue(forKey: victim) {
        cacheCost -= removed.cost
        HaruEditorTrace.count("highlight.cacheEvictions")
      }
    }
  }

  static func cachedTokens(language: String, source: String) -> [Token]? {
    let lang = normalized(language)
    guard !lang.isEmpty, !source.isEmpty else { return [] }
    return lookup(key(language: lang, source: source))
  }

  /// Synchronous cache-or-parse path used by non-editor callers and tests.
  static func tokens(language: String, source: String) -> [Token] {
    let lang = normalized(language)
    guard !lang.isEmpty, !source.isEmpty else { return [] }
    let key = key(language: lang, source: source)
    if let hit = lookup(key) {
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

  /// Returns cached tokens immediately, or schedules an incremental background
  /// parse and invokes `completion` on the main actor once the block is ready.
  /// Requests are coalesced per structural block identity (storage + block
  /// ordinal) and only the latest pending edit for a block is parsed next.
  static func requestTokens(
    language: String,
    source: String,
    storage: ObjectIdentifier,
    slot: Int,
    completion: @escaping @MainActor () -> Void
  ) -> [Token]? {
    let lang = normalized(language)
    guard !lang.isEmpty, !source.isEmpty else { return [] }
    let key = key(language: lang, source: source)
    if let hit = lookup(key) { return hit }
    // Even a one-line block can compile a new Tree-sitter query. Only
    // parse synchronously when the language already has a cached result.
    if key.length <= 4096, cache.keys.contains(where: { $0.language == lang }) {
      return tokens(language: language, source: source)
    }
    let sessionKey = SessionKey(storage: storage, slot: slot)
    if var existing = pending[sessionKey], existing.key == key {
      existing.completions.append(completion)
      pending[sessionKey] = existing
      return nil
    }
    serial &+= 1
    let request = Request(
      key: key, language: lang, source: source, sessionID: sessionID(for: sessionKey),
      serial: serial, completions: [completion])
    HaruEditorTrace.count("highlight.asyncRequests")
    HaruEditorTrace.count("highlight.sourceBytes", UInt64(key.length))
    enqueue(sessionKey, request)
    return nil
  }

  private static func sessionID(for sessionKey: SessionKey) -> String {
    if var state = sessions[sessionKey] {
      state.lastUse = nextTick()
      sessions[sessionKey] = state
      return state.id
    }
    if sessions.count >= maxSessions,
      let victim = sessions.min(by: { $0.value.lastUse < $1.value.lastUse })?.key
    {
      if let removed = sessions.removeValue(forKey: victim) {
        haruHighlightSessionClose(sessionId: removed.id)
        HaruEditorTrace.count("highlight.sessionEvictions")
      }
    }
    let id = UUID().uuidString
    sessions[sessionKey] = SessionState(id: id, lastUse: nextTick())
    return id
  }

  private static func enqueue(_ sessionKey: SessionKey, _ request: Request) {
    pending[sessionKey] = request
    if activeParses < maxConcurrentParses, running[sessionKey] == nil {
      start(sessionKey)
    } else if !waiting.contains(sessionKey) {
      waiting.append(sessionKey)
    }
  }

  private static func start(_ sessionKey: SessionKey) {
    guard let request = pending.removeValue(forKey: sessionKey) else { return }
    if lookup(request.key) != nil {
      let completions = request.completions
      Task { @MainActor in
        for completion in completions { completion() }
      }
      return
    }
    running[sessionKey] = RunningJob(serial: request.serial, request: request)
    activeParses += 1
    let language = request.language
    let source = request.source
    let sessionID = request.sessionID
    let serial = request.serial
    let key = request.key
    Task.detached(priority: .userInitiated) {
      let trace = HaruEditorTrace.begin("haruHighlightCode")
      let spans = haruHighlightSessionParse(
        sessionId: sessionID, language: language, source: source)
      trace.end()
      let tokens = spans.map { Token(start: Int($0.start), length: Int($0.length), kind: $0.kind) }
      await MainActor.run {
        HaruCodeHighlightCache.finish(
          sessionKey: sessionKey, serial: serial, key: key, tokens: tokens)
      }
    }
  }

  private static func finish(
    sessionKey: SessionKey, serial: UInt64, key: Key, tokens: [Token]
  ) {
    guard let job = running[sessionKey], job.serial == serial else { return }
    running.removeValue(forKey: sessionKey)
    activeParses = max(0, activeParses - 1)
    store(key: key, tokens: tokens)
    // A newer edit for this block supersedes the finished request's refresh.
    if let next = pending.removeValue(forKey: sessionKey) {
      pending[sessionKey] = next
      if activeParses < maxConcurrentParses {
        start(sessionKey)
      } else if !waiting.contains(sessionKey) {
        waiting.append(sessionKey)
      }
    } else {
      for completion in job.request.completions { completion() }
    }
    pump()
  }

  private static func pump() {
    while activeParses < maxConcurrentParses, !waiting.isEmpty {
      let next = waiting.removeFirst()
      guard pending[next] != nil, running[next] == nil else { continue }
      start(next)
    }
  }

  static func clear() {
    for state in sessions.values { haruHighlightSessionClose(sessionId: state.id) }
    sessions.removeAll(keepingCapacity: false)
    pending.removeAll(keepingCapacity: false)
    running.removeAll(keepingCapacity: false)
    waiting.removeAll(keepingCapacity: false)
    cache.removeAll(keepingCapacity: false)
    cacheCost = 0
    activeParses = 0
    tick = 0
    serial = 0
  }
}
