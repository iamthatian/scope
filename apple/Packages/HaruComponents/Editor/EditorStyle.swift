#if os(macOS)
  import AppKit
  typealias EditorFont = NSFont
  typealias PlatformColor = NSColor
  private typealias EditorColor = NSColor
#else
  import UIKit
  typealias EditorFont = UIFont
  typealias PlatformColor = UIColor
  private enum EditorColor {
    static let labelColor = UIColor.label
    static let secondaryLabelColor = UIColor.secondaryLabel
    static let tertiaryLabelColor = UIColor.tertiaryLabel
    static let quaternaryLabelColor = UIColor.quaternaryLabel
    static let clear = UIColor.clear
    static let systemYellow = UIColor.systemYellow
    static let systemPurple = UIColor.systemPurple
    static let systemTeal = UIColor.systemTeal
    static let linkColor = UIColor.link
  }
#endif

/// Keep the model frame at the TextKit anchor. Only pointer travel between
/// blocks may temporarily move the presentation layer away from that frame.
enum GutterMotion {
  static let key = "gutterHoverPosition"

  static func place(_ layer: CALayer?, animate: Bool, update: () -> Void) {
    let start = layer?.presentation()?.position ?? layer?.position
    layer?.removeAnimation(forKey: key)
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    update()
    CATransaction.commit()
    guard animate, let layer, let start, start != layer.position else { return }
    let travel = CABasicAnimation(keyPath: "position")
    travel.fromValue = start
    travel.toValue = layer.position
    travel.duration = 0.14
    travel.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    layer.add(travel, forKey: key)
  }
}


/// Lightweight value descriptor used to compare attachment metadata without allocating
/// a new `HaruEmbedAttachment` instance on every sync/projection pass.
struct HaruEmbedDescriptor: Equatable, Sendable {
  let embedID: String
  let mediaKey: String
  let title: String
  let subtitle: String?
  let transcript: String?
  let displayFraction: Double
  let aspectRatio: CGFloat?
  let isUnavailable: Bool

  init(
    embedID: String,
    mediaKey: String,
    title: String,
    subtitle: String? = nil,
    transcript: String?,
    displayFraction: Double,
    aspectRatio: CGFloat? = nil,
    isUnavailable: Bool = false
  ) {
    self.embedID = embedID
    self.mediaKey = mediaKey
    self.title = title
    self.subtitle = subtitle
    self.transcript = transcript
    self.displayFraction = displayFraction
    self.aspectRatio = aspectRatio
    self.isUnavailable = isUnavailable
  }

  func matches(_ existing: HaruEmbedAttachment) -> Bool {
    guard existing.embedID == embedID,
      existing.mediaKey == mediaKey,
      existing.title == title,
      existing.transcript == transcript,
      existing.aspectRatio == aspectRatio,
      existing.isUnavailable == isUnavailable,
      existing.resizing || existing.displayFraction == displayFraction
    else { return false }
    if let subtitle, existing.subtitle != subtitle { return false }
    return true
  }
}

/// Native TextKit 2 inline embed referencing a structured attachment record by ID.
final class HaruEmbedAttachment: NSTextAttachment {
  let embedID: String
  var mediaKey: String
  @MainActor var videoSession: InlineVideoSession?
  var cacheScope: String = ""
  var title: String
  var subtitle: String
  var kindRaw: String
  var displayFraction: Double = 1
  var resizing = false
  var onResize: ((Double) -> Void)?
  var onResizeBegin: (() -> Void)?
  var updateDraftFraction: ((Double) -> Void)?
  var expanded = false
  var bookmark: WebBookmark?
  var restoreLink: ((URL, String) -> Void)?
  var onReflow: (() -> Void)?
  #if os(macOS)
    weak var mediaHost: NSView?
    weak var attachmentPresentation: AttachmentPresentation?
    weak var attachmentContent: NSView?
    var onMove: ((CGImage?, CGPoint, Bool) -> Void)?
  #endif
  var aspectRatio: CGFloat?
  var transcript: String?
  var fontSize: CGFloat = 16
  var isUnavailable = false
  var loadData: (() -> Data?)?
  var loadDataAsync: (() async -> Data?)?
  var onSelect: (() -> Void)?
  var onCopy: (() -> Void)?
  var onCrop: (() -> Void)?
  var previewOrigin: (() -> CGRect?)?
  var onPreview: (() -> Void)?
  var onSaveCopy: (() -> Void)?
  var onRemoveEmbed: (() -> Void)?
  var onDeleteAttachment: (() -> Void)?

  var descriptor: HaruEmbedDescriptor {
    HaruEmbedDescriptor(
      embedID: embedID,
      mediaKey: mediaKey,
      title: title,
      subtitle: subtitle,
      transcript: transcript,
      displayFraction: displayFraction,
      aspectRatio: aspectRatio,
      isUnavailable: isUnavailable
    )
  }

  init(
    embedID: String,
    mediaKey: String = "",
    title: String = "Attachment",
    subtitle: String = "",
    kindRaw: String = "file",
    aspectRatio: CGFloat? = nil,
    transcript: String? = nil
  ) {
    self.embedID = embedID
    self.mediaKey = mediaKey.isEmpty ? embedID : mediaKey
    self.title = title
    self.subtitle = subtitle
    self.kindRaw = kindRaw
    self.aspectRatio = aspectRatio
    self.transcript = transcript
    super.init(data: nil, ofType: nil)
    self.allowsTextAttachmentView = true
  }

  override func viewProvider(
    for parentView: PlatformView?,
    location: any NSTextLocation,
    textContainer: NSTextContainer?
  ) -> NSTextAttachmentViewProvider? {
    // The SDK declares this override nonisolated. Background layout
    // cannot inspect the editor hierarchy or mount a native view.
    guard Thread.isMainThread else { return nil }
    var provider: NSTextAttachmentViewProvider?
    MainActor.assumeIsolated {
      provider = NativeAttachmentViewProvider.make(for: kindRaw == "entity" ? .entity : .media,
        attachment: self, parent: parentView, container: textContainer, location: location, fallback: title) {
        HaruAttachmentViewProvider(textAttachment: self, parentView: parentView,
          textLayoutManager: textContainer?.textLayoutManager, location: location)
      }
    }
    return provider
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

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
  private static func semanticFont(_ attrs: [NSAttributedString.Key: Any], base: EditorFont) -> EditorFont {
    func mark(_ name: String) -> String? { attrs[RichRun.key(name)] as? String }
    var font = base
    let isFence = mark("fence") != nil && mark("payload") == nil
    let isInlineCode = !isFence && mark("code") != nil
    let isTableHeader = mark("tableHeader") != nil
    let isTableRow = mark("tableRow") != nil

    if let level = mark("heading").flatMap(Int.init) {
      font = HaruDocumentTypography.headingFont(level: level, base: base)
    }
    if isTableHeader || isTableRow {
      font = HaruDocumentTypography.tableFont(header: isTableHeader, base: base)
    }
    if isFence { font = HaruDocumentTypography.codeBlockFont(base: base) }
    else if isInlineCode { font = HaruDocumentTypography.inlineCodeFont(base: base) }
    if mark("math") != nil { font = emphasis(font, bold: false) }
    if mark("footnote") != nil || ["sup", "sub"].contains(mark("html") ?? "") {
      font = HaruDocumentTypography.captionFont(base: base)
    }
    if mark("bold") != nil || mark("term") != nil {
      if mark("heading") == nil && !isFence && !isInlineCode && !isTableHeader && !isTableRow && mark("italic") == nil {
        font = HaruDocumentTypography.boldBodyFont(for: base)
      } else {
        font = emphasis(font, bold: true)
      }
    }
    if mark("italic") != nil { font = emphasis(font, bold: false) }
    return font
  }

  /// A weight or slant change leaves paragraph structure, syntax colors,
  /// table payloads and attachments intact. Keep their existing presentation.
  static func repaintEmphasis(_ storage: NSMutableAttributedString, in range: NSRange,
    key: NSAttributedString.Key, base: EditorFont, adding value: Any?) {
    let marker = NSAttributedString.Key(key == RichRun.key("bold") ? "HaruStyle**" : "HaruStyle*")
    let bold = key == RichRun.key("bold")
    let body = HaruDocumentTypography.boldBodyFont(for: base)
    let normal: [NSAttributedString.Key: Any] = [key: "1", marker: true, .font: body]
    // Syntax colors can split a single font into thousands of runs. Group
    // ordinary text by font, preserving the original dictionaries in place.
    if bold, value != nil, range.length >= 4096 {
      // A single diagram must not force every paragraph through semanticFont.
      // Walk protected ranges once, then intersect them with descending font spans.
      var protected: [NSRange] = []
      for attribute in [checkMarker, .attachment] {
        storage.enumerateAttribute(attribute, in: range) { value, span, _ in
          if value != nil { protected.append(span) }
        }
      }
      protected.sort { $0.location < $1.location }
      storage.enumerateAttribute(.font, in: range, options: .reverse) { font, span, _ in
        while let last = protected.last, last.location >= NSMaxRange(span) { protected.removeLast() }
        if let font = font as? EditorFont, font == base || font == body,
          protected.last.map({ NSMaxRange($0) <= span.location }) ?? true {
          storage.addAttributes(normal, range: span)
        } else {
          applyRuns(span)
        }
      }
    } else {
      applyRuns(range)
    }

    func applyRuns(_ range: NSRange) {
      storage.enumerateAttributes(in: range, options: [.reverse, .longestEffectiveRangeNotRequired]) { attrs, span, _ in
        var updated = attrs
        updated[key] = value
        updated[marker] = value == nil ? nil : true
        if attrs[checkMarker] == nil && attrs[.attachment] == nil {
          updated[.font] = semanticFont(updated, base: base)
        }
        storage.setAttributes(updated, range: span)
      }
    }
  }

  static func dividerRects(in storage: NSTextStorage, visible: NSRange, layout: NSTextLayoutManager,
    origin: CGPoint, width: CGFloat, draw: (CGRect, NSRange) -> Void) {
    guard let manager = layout.textContentManager, width > 0 else { return }
    storage.enumerateAttribute(RichRun.key("rule"), in: visible) { value, span, _ in
      guard value != nil, let loc = manager.location(manager.documentRange.location, offsetBy: span.location),
        let end = manager.location(loc, offsetBy: 1), let line = NSTextRange(location: loc, end: end) else { return }
      layout.enumerateTextSegments(in: line, type: .standard, options: .rangeNotRequired) { _, frame, _, _ in
        draw(CGRect(x: origin.x, y: floor(origin.y + frame.midY), width: width, height: 1), span)
        return false
      }
    }
  }

  static let checkMarker = NSAttributedString.Key("HaruCheckMarker")
  static let syntax = NSAttributedString.Key("HaruSyntax")
  static let linkSpan = NSAttributedString.Key("HaruLinkSpan")
  static let linkIcon = NSAttributedString.Key("HaruLinkIcon")
  static let linkTint = NSAttributedString.Key("HaruLinkTint")
  static let inlineCodePill = NSAttributedString.Key("HaruInlineCodePill")
  static let codeBlockLine = NSAttributedString.Key("HaruCodeBlockLine")
  static let codeBlockDigits = NSAttributedString.Key("HaruCodeBlockDigits")
  static let codeTokenRecord = NSAttributedString.Key("HaruCodeTokenRecord")
  static let codeBlockSlot = NSAttributedString.Key("HaruCodeBlockSlot")
  static let quoteBlockLine = NSAttributedString.Key("HaruQuoteBlockLine")
  static let calloutKind = NSAttributedString.Key("HaruCalloutKind")
  static let tableColumnStops = NSAttributedString.Key("HaruTableColumnStops")

  static func linkIconKern(for base: EditorFont) -> CGFloat {
    ceil(base.pointSize * 1.28)
  }

  private static func linkAppearance(for target: String) -> (symbol: String, color: PlatformColor) {
    let lower = target.lowercased()
    if lower.hasPrefix("haru-notes") {
      return ("note.text", Kind.notes.editorColor)
    } else if lower.hasPrefix("haru-tasks") {
      return ("checkmark.circle", Kind.tasks.editorColor)
    } else if lower.hasPrefix("haru-journal") {
      return ("book.closed", Kind.journal.editorColor)
    } else if lower.hasPrefix("haru-file:") {
      return ("paperclip", EditorColor.systemTeal)
    }
    return ("link", EditorColor.linkColor)
  }

  // Change presentation on the two affected lines only. Keep the source, selection
  // offsets and attachment destinations intact while the caret moves.
  final class CaretMarkers {
    // Only Notes reveals syntax on the active line. Other editors keep the
    // rendered attributes while typing, pasting and moving the selection.
    init?(for kind: Kind) {
      guard kind == .notes else { return nil }
    }

    private var previous: NSRange?
    private var previousLinkRange: NSRange?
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
      let nextLinkRange: NSRange? = caret.flatMap { pos in
        guard pos >= 0, pos <= storage.length else { return nil }
        let checkPositions = [pos, pos > 0 ? pos - 1 : pos]
        for p in checkPositions where p < storage.length {
          if let val = storage.attribute(Formatting.linkSpan, at: p, effectiveRange: nil) as? NSValue {
            let r = val.rangeValue
            if pos >= r.location && pos <= NSMaxRange(r) { return r }
          }
        }
        return nil
      }
      guard force || next != previous || nextLinkRange != previousLinkRange else { return }
      updating = true
      defer {
        updating = false
        previous = next
        previousLinkRange = nextLinkRange
      }
      let always = UserDefaults.standard.bool(forKey: "HaruShowSyntax")
      let kern = Formatting.linkIconKern(for: base)
      func restyle(_ line: NSRange?, showLine: Bool) {
        guard let line, line.location < storage.length else { return }
        let range = NSIntersectionRange(line, NSRange(location: 0, length: storage.length))
        storage.enumerateAttribute(Formatting.syntax, in: range) { mark, span, _ in
          guard mark as? Bool == true else { return }
          if let linkVal = storage.attribute(Formatting.linkSpan, at: span.location, effectiveRange: nil) as? NSValue {
            let linkRange = linkVal.rangeValue
            let showLink = always || (nextLinkRange != nil && NSEqualRanges(nextLinkRange!, linkRange))
            storage.addAttributes(
              [
                .foregroundColor: showLink ? EditorColor.secondaryLabelColor : EditorColor.clear,
                .font: showLink ? base : EditorFont.systemFont(ofSize: 0.1),
              ], range: span)
            if storage.attribute(Formatting.linkIcon, at: span.location, effectiveRange: nil) != nil {
              if showLink {
                storage.removeAttribute(.kern, range: span)
              } else {
                storage.addAttribute(.kern, value: kern, range: span)
              }
            }
          } else {
            storage.addAttributes(
              [
                .foregroundColor: showLine ? EditorColor.secondaryLabelColor : EditorColor.clear,
                .font: showLine ? base : EditorFont.systemFont(ofSize: 0.1),
              ], range: span)
          }
        }
      }
      if previous != next { restyle(previous, showLine: always) }
      restyle(next, showLine: true)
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
    for action in WritingAction.inline { storage.removeAttribute(action.attribute, range: range) }
    storage.removeAttribute(.link, range: range)
    storage.removeAttribute(.underlineStyle, range: range)
    storage.removeAttribute(checkMarker, range: range)
    storage.removeAttribute(syntax, range: range)
    storage.removeAttribute(linkSpan, range: range)
    storage.removeAttribute(linkIcon, range: range)
    storage.removeAttribute(linkTint, range: range)
    storage.removeAttribute(.kern, range: range)
    storage.removeAttribute(.strikethroughStyle, range: range)
    storage.removeAttribute(.backgroundColor, range: range)
    storage.addAttributes([.font: base, .foregroundColor: EditorColor.labelColor], range: range)
    let fragment = text.substring(with: range)
    let mono = EditorFont.monospacedSystemFont(ofSize: base.pointSize, weight: .regular)
    for span in Writing.spans(fragment) {
      let r = NSRange(location: range.location + span.start, length: span.length)
      guard NSMaxRange(r) <= storage.length, r.length > 0 else { continue }
      switch span.kind {
      case "heading", "quote":
        let line = text.substring(with: r).prefix { $0 != "\n" && $0 != "\r" }
        guard let space = line.firstIndex(of: " ") else { continue }
        let width = line[..<space].utf16.count + 1
        guard width <= 7 else { continue }
        storage.addAttributes(marker, range: NSRange(location: r.location, length: width))
        let content = NSRange(location: r.location + width, length: line.utf16.count - width)
        if span.kind == "quote" {
          storage.addAttribute(.foregroundColor, value: EditorColor.secondaryLabelColor, range: content)
        } else {
          let level = max(1, min(6, width - 1))
          storage.addAttribute(.font, value: HaruDocumentTypography.headingFont(level: level, base: base), range: content)
        }
      case "strong", "emphasis", "strike", "inlineCode", "highlight", "underline":
        let width: Int
        switch span.kind {
        case "strong", "highlight", "underline": width = 2
        case "strike": width = text.substring(with: r).hasPrefix("~~") ? 2 : 1
        case "inlineCode": width = text.substring(with: r).prefix { $0 == "`" }.count
        default: width = 1
        }
        guard width > 0, r.length > 2 * width else { continue }
        let value = NSRange(location: r.location + width, length: r.length - 2 * width)
        storage.addAttributes(marker, range: NSRange(location: r.location, length: width))
        storage.addAttributes(marker, range: NSRange(location: NSMaxRange(value), length: width))
        let font = storage.attribute(.font, at: value.location, effectiveRange: nil) as? EditorFont ?? base
        let token = text.substring(with: NSRange(location: r.location, length: width))
        if let action = WritingAction.inline.first(where: { $0.marker == token }) {
          storage.addAttribute(action.attribute, value: true, range: value)
        }
        switch span.kind {
        case "highlight":
          let shade = HighlightShade.read(text.substring(with: value))
          let prefix = shade.prefix.utf16.count
          if prefix > 0 {
            storage.addAttributes(marker, range: NSRange(location: value.location, length: prefix))
          }
          storage.addAttribute(.backgroundColor, value: shade.color.withAlphaComponent(0.34),
            range: NSRange(location: value.location + prefix, length: value.length - prefix))
        case "underline":
          storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: value)
        case "strike":
          storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: value)
        case "inlineCode":
          storage.addAttributes([
            .font: HaruDocumentTypography.inlineCodeFont(base: base),
            inlineCodePill: true,
          ], range: value)
        default:
          storage.addAttribute(.font, value: emphasis(font, bold: span.kind == "strong"), range: value)
        }
      case "checked", "unchecked":
        let checked = span.kind == "checked"
        let line = text.lineRange(for: r)
        let prefix = NSRange(location: line.location, length: r.location - line.location)
        let bullet = text.range(of: #"[-+*][ \t]+$"#, options: .regularExpression, range: prefix)
        let start = bullet.location == NSNotFound ? r.location : bullet.location
        let token = NSRange(location: start, length: NSMaxRange(r) - start)
        storage.addAttribute(checkMarker, value: true, range: r)
        if !show {
          // Reserve one icon slot. Keep the actual Markdown for copy, undo and sync.
          storage.addAttributes([.font: EditorFont.systemFont(ofSize: 0.1),
            .foregroundColor: EditorColor.clear], range: token)
          storage.addAttributes([linkIcon: checked ? "checkmark.square.fill" : "square",
            linkTint: checked ? EditorColor.systemTeal : EditorColor.secondaryLabelColor,
            .kern: ceil(base.pointSize) + 1], range: NSRange(location: r.location, length: 1))
        }
        if checked {
          var end = 0
          text.getLineStart(nil, end: nil, contentsEnd: &end, for: r)
          var begin = NSMaxRange(r)
          while begin < end && [9, 32].contains(text.character(at: begin)) { begin += 1 }
          if begin < end {
            storage.addAttribute(.strikethroughStyle, value: 1,
              range: NSRange(location: begin, length: end - begin))
          }
        }
      case "code":
        storage.setAttributes(
          [
            .font: HaruDocumentTypography.codeBlockFont(base: base),
            .foregroundColor: EditorColor.labelColor,
          ], range: r)
      case "codeString", "codeComment", "codeNumber", "codeConstant", "codeProperty", "codeFunction", "codeType", "codeOperator", "keyword":
        if let color = HaruSyntaxTheme.color(for: span.kind) {
          storage.addAttribute(.foregroundColor, value: color, range: r)
        }
      case "footnote":
        storage.addAttribute(.foregroundColor, value: EditorColor.secondaryLabelColor, range: r)
      case "math":
        storage.addAttribute(.font, value: mono, range: r)
      case "definition", "tableHeader":
        storage.addAttribute(.font, value: emphasis(span.kind == "definition" ? base : mono, bold: true), range: r)
      case "table": storage.addAttribute(.font, value: mono, range: r)
      case "divider":
        storage.addAttribute(.foregroundColor, value: EditorColor.secondaryLabelColor, range: r)
      case "link":
        guard let target = span.target else { break }
        let appearance = linkAppearance(for: target)
        let raw = text.substring(with: r)
        let url = target.hasPrefix("haru-file:") ? nil : URL(string: target)
        let closeRangeInRaw =
          raw.range(of: "](" + target, options: .backwards)
          ?? raw.range(of: "](", options: .backwards)
        if raw.hasPrefix("["), let close = closeRangeInRaw {
          let closeOffset = raw[..<close.lowerBound].utf16.count
          if closeOffset > 1 && closeOffset < r.length {
            let openRange = NSRange(location: r.location, length: 1)
            let labelRange = NSRange(location: r.location + 1, length: closeOffset - 1)
            let closeRange = NSRange(location: r.location + closeOffset, length: r.length - closeOffset)
            let spanValue = NSValue(range: r)

            var openAttrs = marker
            openAttrs[linkSpan] = spanValue
            openAttrs[linkIcon] = appearance.symbol
            openAttrs[linkTint] = appearance.color
            if !show { openAttrs[.kern] = linkIconKern(for: base) }
            storage.addAttributes(openAttrs, range: openRange)

            var labelAttrs: [NSAttributedString.Key: Any] = [
              .foregroundColor: appearance.color,
              .underlineStyle: NSUnderlineStyle.single.rawValue,
              linkSpan: spanValue,
            ]
            if let url { labelAttrs[.link] = url }
            storage.addAttributes(labelAttrs, range: labelRange)

            var closeAttrs = marker
            closeAttrs[linkSpan] = spanValue
            storage.addAttributes(closeAttrs, range: closeRange)
            break
          }
        }
        if target.hasPrefix("haru-file:") {
          storage.addAttributes(
            [.foregroundColor: EditorColor.systemTeal, .underlineStyle: NSUnderlineStyle.single.rawValue],
            range: r)
        } else if let url {
          storage.addAttributes(
            [.link: url, .foregroundColor: appearance.color, .underlineStyle: NSUnderlineStyle.single.rawValue],
            range: r)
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
    Data(EditorTransfer(rich).html.utf8)
  }

  static func visualHTML(_ rich: NSAttributedString) -> String {
    render(rich, html: true)
  }

  private static func maxBacktickRun(in s: String) -> Int {
    var best = 0
    var current = 0
    for ch in s {
      if ch == "`" {
        current += 1
        if current > best { best = current }
      } else {
        current = 0
      }
    }
    return best
  }

  static func markdown(_ rich: NSAttributedString) -> String {
    if !RichDocument.runs(in: rich).isEmpty { return EditorTransfer(rich).markdown }
    return render(rich, html: false)
  }

  private static func render(_ rich: NSAttributedString, html: Bool) -> String {
    func escape(_ value: String) -> String {
      value.replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
        .replacingOccurrences(of: "\"", with: "&quot;")
    }
    var result = html ? "<div style=\"white-space: pre-wrap\">" : ""
    // A Haru link spans separate icon, label and destination runs. Read the
    // effective range in this selection (stored offsets may be document-relative).
    var consumed = 0
    let selection = NSRange(location: 0, length: rich.length)
    rich.enumerateAttributes(in: selection) {
      attributes, range, _ in
      guard range.location >= consumed else { return }
      var value = (rich.string as NSString).substring(with: range)
      let url = (attributes[.link] as? URL)?.absoluteString ?? attributes[.link] as? String
      if attributes[linkSpan] != nil, attributes[linkIcon] != nil {
        var whole = NSRange()
        _ = rich.attribute(linkSpan, at: range.location, longestEffectiveRange: &whole, in: selection)
        let source = (rich.string as NSString).substring(with: whole)
        if source.hasPrefix("["), source.hasSuffix(")"), let boundary = source.range(of: "](", options: .backwards) {
          consumed = NSMaxRange(whole)
          let linkURL =
            url
            ?? (range.location + 1 < NSMaxRange(whole)
              ? (rich.attribute(.link, at: range.location + 1, effectiveRange: nil) as? URL)?.absoluteString
                ?? rich.attribute(.link, at: range.location + 1, effectiveRange: nil) as? String
              : nil)
          if html, let linkURL, source.hasSuffix("](" + linkURL + ")") {
            let label = String(source[..<boundary.lowerBound].dropFirst())
            result += "<a href=\"\(escape(linkURL))\">\(escape(label))</a>"
          } else {
            result += html ? escape(source) : source
          }
          return
        }
      }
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
        if mono {
          if html {
            wrap("code", "`")
          } else {
            let ticks = String(repeating: "`", count: maxBacktickRun(in: label) + 1)
            let pad = label.hasPrefix("`") || label.hasSuffix("`")
            label = pad ? "\(ticks) \(label) \(ticks)" : "\(ticks)\(label)\(ticks)"
          }
        }
        if bold { wrap("strong", "**") }
        if italic { wrap("em", "*") }
        if attributes[.backgroundColor] != nil && !mono { wrap("mark", "==") }
        if url == nil && (attributes[.underlineStyle] as? Int ?? 0) != 0 { wrap("u", "++") }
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

// Rich editors keep their semantic attributes in TextKit, independent of fonts,
// theme, cursor movement and selection. Only committed input enters the parser.
final class HaruCodeTokenRecord: NSObject {
  let tokens: [HaruCodeHighlightCache.Token]

  // Text storage hashes this attribute for each visual run it touches.
  // Compute once for the immutable token list, including during async paint.
  private let tokenHash: Int

  init(tokens: [HaruCodeHighlightCache.Token]) {
    self.tokens = tokens
    var hasher = Hasher()
    for token in tokens {
      hasher.combine(token.start)
      hasher.combine(token.length)
      hasher.combine(token.kind)
    }
    tokenHash = hasher.finalize()
  }

  override func isEqual(_ object: Any?) -> Bool {
    guard let other = object as? HaruCodeTokenRecord else { return false }
    return self === other || (tokenHash == other.tokenHash && tokens == other.tokens)
  }

  override var hash: Int { tokenHash }
}

extension Formatting {
  struct CodeBlockMetrics {
    let firstLineStart: Int
    let lastLineStart: Int
    let lineEnd: Int
    let lineCount: Int
    let digits: Int
  }

  /// Resolves full block geometry from a semantic fence run without requiring
  /// the surrounding paint range to include every line of the block. Scans a
  /// flat UTF-16 buffer so large code blocks stay cheap on every keystroke.
  static func codeBlockMetrics(
    _ storage: NSMutableAttributedString, text: NSString, fenceRange: NSRange
  ) -> CodeBlockMetrics? {
    guard fenceRange.location != NSNotFound, fenceRange.location >= 0,
      fenceRange.location < text.length, fenceRange.length > 0
    else { return nil }
    let start = text.lineRange(for: NSRange(location: fenceRange.location, length: 0)).location
    let end = min(text.length, NSMaxRange(fenceRange))
    guard end > start,
      storage.attribute(RichRun.key("fence"), at: start, effectiveRange: nil) != nil,
      storage.attribute(RichRun.key("payload"), at: start, effectiveRange: nil) == nil
    else { return nil }
    let prefixLength = end - start
    var buffer = [unichar](repeating: 0, count: prefixLength)
    text.getCharacters(&buffer, range: NSRange(location: start, length: prefixLength))
    var newlineCount = 0
    var lastNewline = -1
    for index in 0..<prefixLength where buffer[index] == 10 {
      newlineCount += 1
      lastNewline = index
    }
    let endsWithNewline = buffer[prefixLength - 1] == 10
    let count = newlineCount + (endsWithNewline ? 0 : 1)
    guard count > 0 else { return nil }
    let lastLineStart: Int
    if endsWithNewline {
      var previous = -1
      var index = prefixLength - 2
      while index >= 0 {
        if buffer[index] == 10 {
          previous = index
          break
        }
        index -= 1
      }
      lastLineStart = start + previous + 1
    } else {
      lastLineStart = start + lastNewline + 1
    }
    let lastEnd = NSMaxRange(
      text.lineRange(for: NSRange(location: min(text.length - 1, lastLineStart), length: 0)))
    return CodeBlockMetrics(
      firstLineStart: start, lastLineStart: lastLineStart, lineEnd: lastEnd,
      lineCount: count, digits: max(2, String(max(1, count)).count))
  }

  /// Stable per-document code block identity used to scope incremental
  /// Tree-sitter sessions. Depends on block order, not the absolute text offset.
  static func codeBlockSlot(in storage: NSAttributedString, at location: Int) -> Int {
    let all = NSRange(location: 0, length: storage.length)
    let fenceKey = RichRun.key("fence")
    let payloadKey = RichRun.key("payload")
    var slot = 0
    var result = 0
    storage.enumerateAttribute(fenceKey, in: all, options: []) { value, range, stop in
      guard value != nil,
        storage.attribute(payloadKey, at: range.location, effectiveRange: nil) == nil
      else { return }
      if range.location > location {
        stop.pointee = true
        return
      }
      if location < NSMaxRange(range) {
        result = slot
        stop.pointee = true
        return
      }
      slot += 1
    }
    return result
  }

  /// Applies only the foreground color spans that differ between two token
  /// lists, or that were cleared by the current paint range.
  static func applyTokenChanges(
    old: [HaruCodeHighlightCache.Token],
    new: [HaruCodeHighlightCache.Token],
    blockStart: Int,
    blockEnd: Int,
    repaintRange: NSRange,
    storage: NSMutableAttributedString
  ) {
    let limit = max(0, blockEnd - blockStart)
    var oldIndex = 0
    var newIndex = 0
    var oldEnd = -1
    var newEnd = -1
    var oldKind: String? = nil
    var newKind: String? = nil
    var position = 0
    let repaintEnd = NSMaxRange(repaintRange)

    func nextBoundary() -> Int {
      let oldBound =
        oldEnd >= 0
        ? oldEnd : (oldIndex < old.count ? min(limit, max(0, old[oldIndex].start)) : Int.max)
      let newBound =
        newEnd >= 0
        ? newEnd : (newIndex < new.count ? min(limit, max(0, new[newIndex].start)) : Int.max)
      return min(oldBound, newBound)
    }

    while true {
      let boundary = nextBoundary()
      if boundary == Int.max { break }
      if boundary > position {
        let location = blockStart + position
        let length = boundary - position
        let absoluteEnd = location + length
        let painted = absoluteEnd > repaintRange.location && location < repaintEnd
        if oldKind != newKind || (newKind != nil && painted) {
          let color = newKind.flatMap { HaruSyntaxTheme.color(for: $0) } ?? EditorColor.labelColor
          storage.addAttribute(
            .foregroundColor, value: color, range: NSRange(location: location, length: length))
        }
        position = boundary
      }
      var progressed = false
      if oldEnd >= 0, oldEnd == boundary {
        oldIndex += 1
        oldEnd = -1
        oldKind = nil
        progressed = true
      }
      if newEnd >= 0, newEnd == boundary {
        newIndex += 1
        newEnd = -1
        newKind = nil
        progressed = true
      }
      if oldEnd < 0, oldIndex < old.count, old[oldIndex].start <= boundary {
        oldEnd = min(limit, old[oldIndex].start + old[oldIndex].length)
        oldKind = old[oldIndex].kind
        progressed = true
      }
      if newEnd < 0, newIndex < new.count, new[newIndex].start <= boundary {
        newEnd = min(limit, new[newIndex].start + new[newIndex].length)
        newKind = new[newIndex].kind
        progressed = true
      }
      if !progressed { break }
    }
  }

  static func paint(
    _ storage: NSMutableAttributedString,
    base: EditorFont,
    changed: NSRange? = nil,
    containerWidth: CGFloat = 680,
    extensions: ExtensionRegistry = .haruDefaults(),
    tokenProvider: ((_ language: String, _ source: String, _ range: NSRange, _ slot: Int) -> [HaruCodeHighlightCache.Token]?)? = nil
  ) {
    let trace = HaruEditorTrace.begin("Formatting.paint")
    var affectedCharacters: UInt64 = 0
    defer {
      HaruEditorTrace.count("Formatting.paint.characters", affectedCharacters)
      trace.end()
    }
    // Styling depends on the semantic attributes, adjacent block transitions, and
    // the checkbox at each line start. Expand incremental ranges to include
    // neighboring lines and any contiguous table block.
    let text = storage.string as NSString
    var all: NSRange
    if let changed, changed.location <= text.length, changed.length <= text.length - changed.location {
      var start = max(0, changed.location - 1)
      var end = min(text.length, NSMaxRange(changed) + 1)
      all = text.lineRange(for: NSRange(location: start, length: end - start))
      // Include one preceding and one following line so block spacing / group
      // boundaries stay exact during incremental edits.
      if all.location > 0 {
        let prev = text.lineRange(for: NSRange(location: all.location - 1, length: 0))
        start = prev.location
      } else {
        start = all.location
      }
      if NSMaxRange(all) < text.length {
        let next = text.lineRange(for: NSRange(location: NSMaxRange(all), length: 0))
        end = NSMaxRange(next)
      } else {
        end = NSMaxRange(all)
      }
      // Tables always repaint as a whole because column widths depend on every
      // cell. Code blocks only repaint as a whole when their gutter metrics
      // actually changed; ordinary edits repaint the touched lines.
      func isTableLine(_ loc: Int) -> Bool {
        guard loc >= 0, loc < text.length else { return false }
        return storage.attribute(RichRun.key("tableHeader"), at: loc, effectiveRange: nil) != nil
          || storage.attribute(RichRun.key("tableRow"), at: loc, effectiveRange: nil) != nil
      }
      while start > 0 && isTableLine(start) {
        let prev = text.lineRange(for: NSRange(location: start - 1, length: 0))
        if isTableLine(prev.location) {
          start = prev.location
        } else {
          break
        }
      }
      while end < text.length && end > 0 && isTableLine(end - 1) {
        let next = text.lineRange(for: NSRange(location: end, length: 0))
        if isTableLine(next.location) {
          end = NSMaxRange(next)
        } else {
          break
        }
      }
      all = NSRange(location: start, length: end - start)
    } else {
      all = NSRange(location: 0, length: text.length)
    }
    if changed != nil, text.length > 0, all.location < text.length {
      var expanded = all
      let fenceKey = RichRun.key("fence")
      let payloadKey = RichRun.key("payload")
      let full = NSRange(location: 0, length: text.length)
      var cursor = text.lineRange(for: NSRange(location: all.location, length: 0)).location
      let limit = NSMaxRange(all)
      while cursor < limit, cursor < text.length {
        let line = text.lineRange(for: NSRange(location: cursor, length: 0))
        if storage.attribute(fenceKey, at: cursor, effectiveRange: nil) != nil,
          storage.attribute(payloadKey, at: cursor, effectiveRange: nil) == nil
        {
          var fenceRun = NSRange()
          _ = storage.attribute(fenceKey, at: cursor, longestEffectiveRange: &fenceRun, in: full)
          if let metrics = codeBlockMetrics(storage, text: text, fenceRange: fenceRun) {
            var stored = storage.attribute(codeBlockDigits, at: cursor, effectiveRange: nil) as? Int
            if stored == nil, line.length > 0 {
              stored = storage.attribute(codeBlockDigits, at: NSMaxRange(line) - 1, effectiveRange: nil) as? Int
            }
            if stored == nil {
              stored = storage.attribute(codeBlockDigits, at: metrics.lastLineStart, effectiveRange: nil) as? Int
            }
            if stored != metrics.digits {
              var blockStart = metrics.firstLineStart
              var blockEnd = metrics.lineEnd
              if blockStart > 0 {
                blockStart = text.lineRange(for: NSRange(location: blockStart - 1, length: 0)).location
              }
              if blockEnd < text.length {
                blockEnd = NSMaxRange(text.lineRange(for: NSRange(location: blockEnd, length: 0)))
              }
              expanded = NSUnionRange(
                expanded, NSRange(location: blockStart, length: blockEnd - blockStart))
            }
          }
          // A highlighted fence can contain thousands of attribute fragments.
          // Query its effective range once, then skip every line it owns.
          if NSMaxRange(fenceRun) > NSMaxRange(line) {
            cursor = NSMaxRange(text.lineRange(for: NSRange(location: NSMaxRange(fenceRun) - 1, length: 0)))
            continue
          }
        }
        if NSMaxRange(line) <= cursor { break }
        cursor = NSMaxRange(line)
      }
      all = expanded
    }
    affectedCharacters = UInt64(all.length)

    storage.beginEditing()
    defer { storage.endEditing() }
    for key in [
      NSAttributedString.Key.backgroundColor, .link, .strikethroughStyle,
      .underlineStyle, .baselineOffset, .paragraphStyle,
      checkMarker, linkIcon, linkTint, .kern,
      inlineCodePill, codeBlockLine, codeBlockDigits, quoteBlockLine, calloutKind, tableColumnStops,
    ] + WritingAction.inline.map(\.attribute) {
      storage.removeAttribute(key, range: all)
    }
    storage.addAttributes([.font: base, .foregroundColor: EditorColor.labelColor], range: all)

    let markers = ["bold": "**", "italic": "*", "strike": "~~", "code": "`", "highlight": "==", "underline": "++"]
    storage.enumerateAttributes(in: all, options: .reverse) { attrs, range, _ in
      func mark(_ name: String) -> String? { attrs[RichRun.key(name)] as? String }
      let font = semanticFont(attrs, base: base)
      let isFence = mark("fence") != nil && mark("payload") == nil
      let isInlineCode = !isFence && mark("code") != nil
      if isFence {
        storage.addAttribute(codeBlockLine, value: true, range: range)
        #if !os(macOS)
          storage.addAttribute(.backgroundColor, value: EditorColor.quaternaryLabelColor, range: range)
        #endif
      } else if isInlineCode {
        storage.addAttribute(inlineCodePill, value: true, range: range)
        #if !os(macOS)
          storage.addAttribute(.backgroundColor, value: EditorColor.quaternaryLabelColor, range: range)
        #endif
      }
      if mark("math") == "1" {
        storage.addAttribute(inlineCodePill, value: true, range: range)
      }
      if mark("footnote") != nil || ["sup", "sub"].contains(mark("html") ?? "") {
        let offset = base.pointSize * (mark("html") == "sub" ? -0.2 : 0.32)
        storage.addAttribute(.baselineOffset, value: offset, range: range)
        if mark("footnote") != nil {
          storage.addAttribute(.foregroundColor, value: EditorColor.systemTeal, range: range)
        }
      }
      if mark("wiki") != nil || mark("image") != nil {
        storage.addAttributes([.underlineStyle: 1, .foregroundColor: EditorColor.linkColor], range: range)
      }
      storage.addAttribute(.font, value: font, range: range)
      if let quoteVal = mark("quote"), mark("tableHeader") == nil, mark("tableRow") == nil, mark("payload") == nil {
        let parsedKind = quoteVal.split(separator: "#", maxSplits: 1).first.map(String.init) ?? quoteVal
        if ["NOTE", "TIP", "IMPORTANT", "WARNING", "CAUTION"].contains(parsedKind) {
          let blockId = mark("blockId")
          let identity = blockId.map { "\(quoteVal)#\($0)" } ?? quoteVal
          storage.addAttribute(calloutKind, value: identity, range: range)
        } else {
          storage.addAttribute(.foregroundColor, value: EditorColor.secondaryLabelColor, range: range)
          storage.addAttribute(quoteBlockLine, value: true, range: range)
        }
      } else if mark("rule") != nil {
        storage.addAttribute(.foregroundColor, value: EditorColor.clear, range: range)
      } else if mark("definition") != nil {
        storage.addAttribute(.foregroundColor, value: EditorColor.secondaryLabelColor, range: range)
      }
      if mark("strike") != nil { storage.addAttribute(.strikethroughStyle, value: 1, range: range) }
      if mark("underline") != nil { storage.addAttribute(.underlineStyle, value: 1, range: range) }
      if let color = mark("highlight").flatMap(HighlightShade.init(rawValue:)) {
        storage.addAttribute(.backgroundColor, value: color.color.withAlphaComponent(0.34), range: range)
      }
      if let target = mark("url"), let url = URL(string: target) {
        if url.scheme == "haru-date" {
          storage.addAttributes([.backgroundColor: EditorColor.systemTeal.withAlphaComponent(0.16),
            .foregroundColor: EditorColor.systemTeal], range: range)
        } else {
          storage.addAttributes([.link: url, .foregroundColor: EditorColor.linkColor], range: range)
        }
      }
      for (name, marker) in markers where mark(name) != nil {
        storage.addAttribute(.init("HaruStyle" + marker), value: true, range: range)
      }
    }

    // Collect lines in `all` for block-level vertical rhythm, checkboxes, and table column layout.
    enum RawBlock: Equatable {
      case body
      case heading(Int)
      case listItem(indent: Int)
      case codeBlock(language: String, id: String?)
      case tableAttachment
      case tableHeader(String)
      case tableRow(String)
      case quote(id: String?)
      case callout(kind: String, id: String?)
      case rule
      case empty
    }

    let calloutTypes: Set<String> = ["NOTE", "TIP", "IMPORTANT", "WARNING", "CAUTION"]

    func classifyQuoteOrCallout(at loc: Int) -> RawBlock? {
      guard let quoteVal = storage.attribute(RichRun.key("quote"), at: loc, effectiveRange: nil) as? String else {
        return nil
      }
      let blockId = storage.attribute(RichRun.key("blockId"), at: loc, effectiveRange: nil) as? String
      let parts = quoteVal.split(separator: "#", maxSplits: 1)
      let baseKind = parts.first.map(String.init) ?? quoteVal
      let suffixId = parts.count > 1 ? String(parts[1]) : nil
      let identity = blockId ?? suffixId
      if calloutTypes.contains(baseKind) {
        return .callout(kind: baseKind, id: identity)
      }
      return .quote(id: identity)
    }

    func classifyLine(_ line: NSRange) -> RawBlock {
      var contentLen = line.length > 0 && text.character(at: NSMaxRange(line) - 1) == 10
        ? line.length - 1 : line.length
      if contentLen == 1, line.location < text.length,
        text.character(at: line.location) == HaruBlockSentinel.character,
        storage.attribute(HaruBlockSentinel.attributeKey, at: line.location, effectiveRange: nil) != nil
      {
        contentLen = 0
      }
      if line.location < text.length, let levelStr = storage.attribute(RichRun.key("heading"), at: line.location, effectiveRange: nil) as? String,
        let level = Int(levelStr)
      {
        return .heading(level)
      }
      if contentLen == 0 {
        if line.location < text.length,
          let lang = storage.attribute(RichRun.key("fence"), at: line.location, effectiveRange: nil) as? String,
          storage.attribute(RichRun.key("payload"), at: line.location, effectiveRange: nil) == nil
        {
          let blockId = storage.attribute(RichRun.key("blockId"), at: line.location, effectiveRange: nil) as? String
          return .codeBlock(language: lang, id: blockId)
        }
        if line.location < text.length, let q = classifyQuoteOrCallout(at: line.location) {
          return q
        }
        return .empty
      }
      let loc = line.location
      if let lang = storage.attribute(RichRun.key("fence"), at: loc, effectiveRange: nil) as? String,
        storage.attribute(RichRun.key("payload"), at: loc, effectiveRange: nil) == nil
      {
        let blockId = storage.attribute(RichRun.key("blockId"), at: loc, effectiveRange: nil) as? String
        return .codeBlock(language: lang, id: blockId)
      }
      if let align = storage.attribute(RichRun.key("tableHeader"), at: loc, effectiveRange: nil) as? String {
        if storage.attribute(RichRun.key("payload"), at: loc, effectiveRange: nil) != nil {
          return .tableAttachment
        }
        return .tableHeader(align)
      }
      if let align = storage.attribute(RichRun.key("tableRow"), at: loc, effectiveRange: nil) as? String {
        return .tableRow(align)
      }
      if let q = classifyQuoteOrCallout(at: loc) {
        return q
      }
      if storage.attribute(RichRun.key("rule"), at: loc, effectiveRange: nil) != nil {
        return .rule
      }
      // Check leading whitespace / list marker
      var i = loc
      let end = loc + contentLen
      var spaces = 0
      while i < end {
        let ch = text.character(at: i)
        if ch == 32 { spaces += 1; i += 1 }
        else if ch == 9 { spaces += 2; i += 1 }
        else { break }
      }
      if i == end { return .empty }
      let first = text.character(at: i)
      if first == 0x2022 || first == 0x2610 || first == 0x2611 {
        if i + 1 < end && text.character(at: i + 1) == 32 {
          return .listItem(indent: spaces / 2)
        }
      }
      if first >= 48 && first <= 57 {
        var j = i
        while j < end && text.character(at: j) >= 48 && text.character(at: j) <= 57 { j += 1 }
        if j < end && text.character(at: j) == 46 && j + 1 < end && text.character(at: j + 1) == 32 {
          return .listItem(indent: spaces / 2)
        }
      }
      return .body
    }

    var lines: [(range: NSRange, raw: RawBlock)] = []
    var cursor = all.location
    while cursor < NSMaxRange(all) {
      let line = text.lineRange(for: NSRange(location: cursor, length: 0))
      lines.append((line, classifyLine(line)))
      cursor = NSMaxRange(line)
    }

    // Determine previous block kind & effectiveAfter when painting incrementally.
    var prevRaw: RawBlock? = nil
    var previousAfter: CGFloat = 0
    if all.location > 0 {
      let prevLine = text.lineRange(for: NSRange(location: all.location - 1, length: 0))
      prevRaw = classifyLine(prevLine)
      if let prevStyle = storage.attribute(.paragraphStyle, at: prevLine.location, effectiveRange: nil) as? NSParagraphStyle {
        previousAfter = prevStyle.paragraphSpacing
      }
    }
    let nextRawAfterAll: RawBlock? = NSMaxRange(all) < text.length
      ? classifyLine(text.lineRange(for: NSRange(location: NSMaxRange(all), length: 0)))
      : nil

    func isList(_ r: RawBlock?) -> Bool {
      if case .listItem = r { return true }
      return false
    }
    func isCode(_ r: RawBlock?) -> Bool {
      if case .codeBlock = r { return true }
      return false
    }
    func isSameCodeGroup(_ a: RawBlock?, _ b: RawBlock?) -> Bool {
      guard case .codeBlock(let la, let ia) = a, case .codeBlock(let lb, let ib) = b else { return false }
      return la == lb && ia == ib
    }
    func isSameQuoteGroup(_ a: RawBlock?, _ b: RawBlock?) -> Bool {
      guard case .quote(let ia) = a, case .quote(let ib) = b else { return false }
      return ia == ib
    }
    func isSameCalloutGroup(_ a: RawBlock?, _ b: RawBlock?) -> Bool {
      guard case .callout(let ka, let ia) = a, case .callout(let kb, let ib) = b else { return false }
      return ka == kb && ia == ib
    }
    func isTable(_ r: RawBlock?) -> Bool {
      switch r {
      case .tableHeader, .tableRow: return true
      default: return false
      }
    }
    func isEmpty(_ r: RawBlock?) -> Bool {
      if case .empty = r { return true }
      return false
    }

    // Track table groups and fenced code block groups for block-level geometry and Tree-sitter highlighting.
    var tableGroups: [(indices: [Int], alignment: String)] = []
    var codeGroups: [[Int]] = []
    var idx = 0
    while idx < lines.count {
      let entry = lines[idx]
      let prev = idx > 0 ? lines[idx - 1].raw : prevRaw
      let next = idx + 1 < lines.count ? lines[idx + 1].raw : nextRawAfterAll
      let isFirstBlock = entry.range.location == 0
      let nextEmpty = isEmpty(next)

      let kind: HaruDocumentTypography.BlockKind
      switch entry.raw {
      case .body: kind = .body
      case .heading(let lvl): kind = .heading(lvl)
      case .listItem(let indent):
        kind = .listItem(indent: indent, firstInGroup: !isList(prev), lastInGroup: !isList(next))
      case .codeBlock:
        kind = .codeBlock(
          firstLine: !isSameCodeGroup(prev, entry.raw),
          lastLine: !isSameCodeGroup(next, entry.raw)
        )
        if let lastGroup = codeGroups.last,
          let prevIdx = lastGroup.last,
          prevIdx == idx - 1,
          isSameCodeGroup(lines[prevIdx].raw, entry.raw)
        {
          codeGroups[codeGroups.count - 1].append(idx)
        } else {
          codeGroups.append([idx])
        }
      case .tableAttachment:
        kind = .tableAttachment
      case .tableHeader(let align):
        kind = .tableHeader(firstRow: !isTable(prev), lastRow: !isTable(next))
        if let lastGroup = tableGroups.last, lastGroup.indices.last == idx - 1 {
          tableGroups[tableGroups.count - 1].indices.append(idx)
        } else {
          tableGroups.append(([idx], align))
        }
      case .tableRow(let align):
        kind = .tableRow(lastRow: !isTable(next))
        if let lastGroup = tableGroups.last, lastGroup.indices.last == idx - 1 {
          tableGroups[tableGroups.count - 1].indices.append(idx)
        } else {
          tableGroups.append(([idx], align))
        }
      case .quote:
        kind = .quote(
          firstLine: !isSameQuoteGroup(prev, entry.raw),
          lastLine: !isSameQuoteGroup(next, entry.raw)
        )
      case .callout:
        kind = .callout(
          firstLine: !isSameCalloutGroup(prev, entry.raw),
          lastLine: !isSameCalloutGroup(next, entry.raw)
        )
      case .rule: kind = .rule
      case .empty: kind = .empty
      }

      let (pStyle, effectiveAfter) = HaruDocumentTypography.paragraphStyle(
        for: kind,
        base: base,
        isFirstBlock: isFirstBlock,
        previousAfter: previousAfter,
        nextIsEmpty: nextEmpty
      )
      var appliedStyle: NSParagraphStyle = pStyle
      if let ref = SectionEditing.lineRef(in: storage, line: entry.range) {
        let indent = SectionEditing.textIndent(for: ref)
        if indent > 0 {
          let adjusted = NSMutableParagraphStyle()
          adjusted.setParagraphStyle(pStyle)
          adjusted.firstLineHeadIndent += indent
          adjusted.headIndent += indent
          appliedStyle = adjusted
        }
      }
      storage.addAttribute(.paragraphStyle, value: appliedStyle, range: entry.range)
      previousAfter = effectiveAfter

      // Checkbox rendering (unchanged semantics, skips fenced code)
      if !isCode(entry.raw) {
        var i = entry.range.location
        while i < NSMaxRange(entry.range), [9, 32].contains(text.character(at: i)) { i += 1 }
        if i < text.length, [0x2610, 0x2611].contains(text.character(at: i)) {
          let done = text.character(at: i) == 0x2611
          storage.addAttributes([
            checkMarker: true,
            linkIcon: done ? "checkmark.square.fill" : "square",
            linkTint: done ? EditorColor.systemTeal : EditorColor.secondaryLabelColor,
            .kern: ceil(base.pointSize) + 1,
            .font: EditorFont.systemFont(ofSize: 0.1),
            .foregroundColor: EditorColor.clear,
          ], range: NSRange(location: i, length: 1))
          if done && NSMaxRange(entry.range) > i + 2 {
            storage.addAttribute(
              .strikethroughStyle, value: 1,
              range: NSRange(location: i + 2, length: NSMaxRange(entry.range) - i - 2))
          }
        }
      }
      idx += 1
    }

    // Apply content-aware column tab stops & grid metadata for each contiguous table.
    let tableHeaderFont = HaruDocumentTypography.tableFont(header: true, base: base)
    let tableBodyFont = HaruDocumentTypography.tableFont(header: false, base: base)
    let availableWidth = max(260, containerWidth - 24)
    for group in tableGroups {
      var colWidths: [CGFloat] = []
      for lineIdx in group.indices {
        let line = lines[lineIdx].range
        let contentLen = line.length > 0 && text.character(at: NSMaxRange(line) - 1) == 10
          ? line.length - 1 : line.length
        let rowStr = text.substring(with: NSRange(location: line.location, length: contentLen))
        let cells = rowStr.components(separatedBy: "\t")
        let isHeader: Bool
        if case .tableHeader = lines[lineIdx].raw { isHeader = true } else { isHeader = false }
        let measureFont = isHeader ? tableHeaderFont : tableBodyFont
        for (c, cell) in cells.enumerated() {
          let measured = ceil((cell as NSString).size(withAttributes: [.font: measureFont]).width) + 22
          if c >= colWidths.count {
            colWidths.append(max(64, measured))
          } else {
            colWidths[c] = max(colWidths[c], max(64, measured))
          }
        }
      }
      guard !colWidths.isEmpty else { continue }
      let total = colWidths.reduce(0, +)
      if total > availableWidth {
        let ratio = availableWidth / total
        colWidths = colWidths.map { max(48, floor($0 * ratio)) }
      }
      let alignChars = Array(group.alignment)
      var x: CGFloat = 12
      var stops: [CGFloat] = [x]
      var tabStops: [NSTextTab] = []
      for (c, width) in colWidths.enumerated() {
        if c > 0 {
          let alignCode = c < alignChars.count ? alignChars[c] : "l"
          let alignment: NSTextAlignment
          switch alignCode {
          case "r": alignment = .right
          case "c": alignment = .center
          default: alignment = .left
          }
          let tabLoc = alignment == .right ? (x + width - 10) : (alignment == .center ? (x + width / 2) : x)
          tabStops.append(NSTextTab(textAlignment: alignment, location: tabLoc, options: [:]))
        }
        x += width
        stops.append(x)
      }
      for lineIdx in group.indices {
        let range = lines[lineIdx].range
        if let existing = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle,
          let mutable = existing.mutableCopy() as? NSMutableParagraphStyle
        {
          mutable.tabStops = tabStops
          mutable.defaultTabInterval = 120
          storage.addAttribute(.paragraphStyle, value: mutable.copy() as! NSParagraphStyle, range: range)
        }
        storage.addAttribute(tableColumnStops, value: stops, range: range)
      }
    }

    // Apply dynamic line-number gutter paragraph styles and cached Tree-sitter syntax colors
    // per contiguous fenced code block. Incremental paints cover only the
    // touched lines but read block geometry from the full semantic fence run.
    var computedCodeSlots: [Int: Int]?
    for group in codeGroups {
      guard let firstIdx = group.first, let lastIdx = group.last,
        firstIdx < lines.count, lastIdx < lines.count else { continue }
      let probe = lines[firstIdx].range.location
      let language = (storage.attribute(RichRun.key("fence"), at: probe, effectiveRange: nil) as? String) ?? ""
      let blockId = storage.attribute(RichRun.key("blockId"), at: probe, effectiveRange: nil) as? String
      func matchesCodeLine(at location: Int) -> Bool {
        guard location >= 0, location < text.length else { return false }
        return (storage.attribute(RichRun.key("fence"), at: location, effectiveRange: nil) as? String) == language
          && storage.attribute(RichRun.key("payload"), at: location, effectiveRange: nil) == nil
          && (storage.attribute(RichRun.key("blockId"), at: location, effectiveRange: nil) as? String) == blockId
      }
      // Expand to the full semantic block: adjacent blocks with the same language
      // but distinct block identities share one `fence` attribute range.
      var blockStart = lines[firstIdx].range.location
      var blockEnd = NSMaxRange(lines[lastIdx].range)
      while blockStart > 0 {
        let prev = text.lineRange(for: NSRange(location: blockStart - 1, length: 0))
        guard prev.location < blockStart, matchesCodeLine(at: prev.location) else { break }
        blockStart = prev.location
      }
      while blockEnd < text.length {
        let next = text.lineRange(for: NSRange(location: blockEnd, length: 0))
        guard next.length > 0, matchesCodeLine(at: next.location) else { break }
        blockEnd = NSMaxRange(next)
      }
      let fenceRun = NSRange(location: blockStart, length: blockEnd - blockStart)
      guard blockEnd > blockStart, let metrics = codeBlockMetrics(storage, text: text, fenceRange: fenceRun)
      else { continue }
      let metricsStart = metrics.firstLineStart
      let metricsEnd = metrics.lineEnd
      let blockRange = NSRange(location: metricsStart, length: metricsEnd - metricsStart)
      guard blockRange.length > 0 else { continue }
      let paintedStart = lines[group[0]].range.location
      let paintedEnd = NSMaxRange(lines[group[group.count - 1]].range)
      let paintedRange = NSRange(location: paintedStart, length: paintedEnd - paintedStart)

      let editingSource = language == "mermaid-source" || language == "latex-source"
      for lineIdx in group {
        let lineRange = lines[lineIdx].range
        let firstLine = lineRange.location == metrics.firstLineStart
        let lastLine = lineRange.location == metrics.lastLineStart
        var previousAfter: CGFloat = 0
        if firstLine, metrics.firstLineStart > 0 {
          let prevLine = text.lineRange(
            for: NSRange(location: metrics.firstLineStart - 1, length: 0))
          previousAfter =
            (storage.attribute(.paragraphStyle, at: prevLine.location, effectiveRange: nil)
              as? NSParagraphStyle)?.paragraphSpacing ?? 0
        }
        let (codeStyle, _) = HaruDocumentTypography.codeBlockParagraphStyle(
          lineCount: metrics.lineCount,
          firstLine: firstLine,
          lastLine: lastLine,
          base: base,
          isFirstBlock: lineRange.location == 0,
          previousAfter: previousAfter,
          nextIsEmpty: false,
          showLineNumbers: editingSource ? false : nil
        )
        storage.addAttribute(.paragraphStyle, value: codeStyle, range: lineRange)
        storage.addAttribute(codeBlockDigits, value: metrics.digits, range: lineRange)
      }

      // Apply Tree-sitter semantic foreground colors (never modifying font, geometry, or RichRuns).
      // Cached tokens are diffed against the previously painted tokens for this block;
      // only changed spans and lines cleared by this paint receive attributes.
      guard !editingSource, extensions.codeRenderer == .treeSitter else {
        storage.removeAttribute(codeTokenRecord, range: blockRange)
        storage.removeAttribute(codeBlockSlot, range: blockRange)
        continue
      }
      let source = text.substring(with: blockRange)
      let tokens: [HaruCodeHighlightCache.Token]?
      if let tokenProvider {
        var slot = storage.attribute(codeBlockSlot, at: metricsStart, effectiveRange: nil) as? Int
        if slot == nil {
          if computedCodeSlots == nil {
            var slots: [Int: Int] = [:]
            let fenceKey = RichRun.key("fence")
            let payloadKey = RichRun.key("payload")
            let blockIdKey = RichRun.key("blockId")
            var index = 0
            var previousSignature: (String, String?)?
            var cursor = 0
            while cursor < text.length {
              let line = text.lineRange(for: NSRange(location: cursor, length: 0))
              let location = line.location
              let language = storage.attribute(fenceKey, at: location, effectiveRange: nil) as? String
              let hasPayload = storage.attribute(payloadKey, at: location, effectiveRange: nil) != nil
              let blockId = storage.attribute(blockIdKey, at: location, effectiveRange: nil) as? String
              if let language, !hasPayload {
                let sameBlock = previousSignature.map { $0.0 == language && $0.1 == blockId } ?? false
                if !sameBlock {
                  slots[location] = index
                  index += 1
                  previousSignature = (language, blockId)
                }
              } else {
                previousSignature = nil
              }
              guard NSMaxRange(line) > cursor else { break }
              cursor = NSMaxRange(line)
            }
            computedCodeSlots = slots
          }
          let assigned = computedCodeSlots?[metricsStart]
            ?? codeBlockSlot(in: storage, at: metricsStart)
          storage.addAttribute(codeBlockSlot, value: assigned, range: blockRange)
          slot = assigned
        } else if paintedRange != blockRange, let slot {
          storage.addAttribute(codeBlockSlot, value: slot, range: paintedRange)
        }
        tokens = tokenProvider(language, source, blockRange, slot ?? 0)
      } else {
        tokens = HaruCodeHighlightCache.tokens(language: language, source: source)
      }
      if let tokens {
        let record: HaruCodeTokenRecord?
        if let existing = storage.attribute(
          codeTokenRecord, at: metricsStart, effectiveRange: nil) as? HaruCodeTokenRecord
        {
          record = existing
        } else if metricsEnd > metricsStart,
          let tail = storage.attribute(
            codeTokenRecord, at: metricsEnd - 1, effectiveRange: nil) as? HaruCodeTokenRecord
        {
          record = tail
        } else {
          record = nil
        }
        if let record {
          applyTokenChanges(
            old: record.tokens, new: tokens, blockStart: metricsStart, blockEnd: metricsEnd,
            repaintRange: all, storage: storage)
        } else {
          // No prior token list: repaint base colors and every token once.
          storage.addAttribute(
            .foregroundColor, value: EditorColor.labelColor, range: blockRange)
          for token in tokens {
            let tokenRange = NSRange(location: metricsStart + token.start, length: token.length)
            guard NSMaxRange(tokenRange) <= metricsEnd,
              let color = HaruSyntaxTheme.color(for: token.kind)
            else { continue }
            storage.addAttribute(.foregroundColor, value: color, range: tokenRange)
          }
        }
        if record?.tokens != tokens {
          storage.addAttribute(
            codeTokenRecord, value: HaruCodeTokenRecord(tokens: tokens), range: blockRange)
        } else if paintedRange != blockRange, let record {
          storage.addAttribute(codeTokenRecord, value: record, range: paintedRange)
        }
      }
    }
  }

  static func insertion(_ command: String, label: String?, storage: NSAttributedString,
                        selection: NSRange) -> (NSRange, NSAttributedString)? {
    let text = storage.string as NSString
    guard NSMaxRange(selection) <= storage.length else { return nil }
    switch command {
    case "formula":
      let content = selection.length == 0 ? "a ÷ b" : text.substring(with: selection)
      guard !content.contains("\u{fffc}") else { return nil }
      return (selection, RichDocument(body: content, runs: [
        RichRun(kind: "math", start: 0, length: content.utf16.count, value: "2")
      ], embeds: []).attributed())
    case "template":
      guard let label else { return nil }
      return (selection, RichDocument(body: label, runs: nil, embeds: []).attributed())
    case "footnote":
      let key = RichRun.key("footnote")
      let used = Set(RichDocument.runs(in: storage).filter { $0.kind == "footnote" }.map { text.substring(with: $0.range) })
      var n = 1
      while used.contains(String(n)) { n += 1 }
      let tail = NSRange(location: NSMaxRange(selection), length: storage.length - NSMaxRange(selection))
      let part = NSMutableAttributedString(string: String(n), attributes: [key: "reference"])
      part.append(storage.attributedSubstring(from: tail))
      part.append(NSAttributedString(string: "\n\n"))
      part.append(NSAttributedString(string: String(n), attributes: [key: "definition"]))
      part.append(NSAttributedString(string: " "))
      return (tail, part)
    case "row", "column":
      let line = text.lineRange(for: NSRange(location: selection.location, length: 0))
      guard line.length > 0, text.character(at: line.location) == 0xfffc,
        let table = HaruTablePayload.table(in: storage.attribute(RichRun.key("payload"), at: line.location, effectiveRange: nil))
      else { return nil }
      let updated = command == "row" ? table.insertingRow(at: table.totalRowCount)
        : table.insertingColumn(at: table.columnCount)
      return (NSRange(location: line.location, length: 1), updated.attributedPayload())
    default: return nil
    }
  }

  static func styled(_ storage: NSAttributedString, selection: NSRange, action: WritingAction, projection: EditorProjection? = nil)
    -> (NSRange, NSMutableAttributedString)? {
    if action.command == "divider" {
      let text = storage.string as NSString
      let newline = selection.location > 0 && text.character(at: selection.location - 1) != 10
      let part = NSMutableAttributedString(string: newline ? "\n" : "")
      part.append(NSAttributedString(string: "────────────", attributes: [RichRun.key("rule"): "1"]))
      part.append(NSAttributedString(string: "\n"))
      return (selection, part)
    }
    if action.command == "table" {
      let text = storage.string as NSString
      guard selection.location >= 0, NSMaxRange(selection) <= text.length else { return nil }
      let part = NSMutableAttributedString()
      if selection.location > 0, text.character(at: selection.location - 1) != 10 {
        part.append(NSAttributedString(string: "\n"))
      }
      part.append(HaruTableBlock.empty(columns: 3).attributedPayload())
      if NSMaxRange(selection) == text.length || text.character(at: NSMaxRange(selection)) != 10 {
        part.append(NSAttributedString(string: "\n"))
      }
      return (selection, part)
    }
    let block = action.command == "paragraph" || action.command == "code"
    let text = storage.string as NSString
    let range = block ? text.lineRange(for: selection) : selection
    guard range.location != NSNotFound, NSMaxRange(range) <= storage.length else { return nil }
    let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
    let all = NSRange(location: 0, length: part.length)
    if block {
      let blockKeys = action.command == "code"
        ? ["heading","quote","fence","bold","italic","strike","underline","highlight","code","link","url","math","footnote","wiki","image"]
        : ["heading","quote","fence"]
      for name in blockKeys { part.removeAttribute(RichRun.key(name), range: all) }
      if action.command == "code" {
        let full = NSRange(location: 0, length: part.length)
        for attr in [NSAttributedString.Key.link, .backgroundColor, .underlineStyle, .strikethroughStyle, .baselineOffset] {
          part.removeAttribute(attr, range: full)
        }
        if part.length == 0 { part.append(NSAttributedString(string: "\n")) }
        part.addAttribute(RichRun.key("fence"), value: "", range: NSRange(location: 0, length: part.length))
      } else if action.marker.hasPrefix("#") {
        part.addAttribute(RichRun.key("heading"), value: String(action.marker.count - 1), range: all)
      } else if action.marker.hasPrefix("> ") {
        part.addAttribute(RichRun.key("quote"), value: action.marker == "> " ? "1" : "NOTE", range: all)
      } else if let command = ListProjection.styleCommand(for: action.marker) {
        guard let projection, ListProjection.applyPrefixes(command, to: part, caret: 0) != nil,
          projection.commitListCommand(command, in: storage, at: range.location, selection: selection,
            projected: part) else { return nil }
      }
    } else {
      let name = action.command == "highlight" ? "highlight" :
        ["**":"bold","*":"italic","~~":"strike","++":"underline","==":"highlight","`":"code"][action.marker]
      guard let name, part.length > 0 else { return nil }
      let key = RichRun.key(name)
      let remove = action.command == "highlight" ? action.marker == "remove" :
        action.state(in: storage, selection: range) == .on
      if remove { part.removeAttribute(key, range: all) }
      else {
        let value = name == "highlight" ? (action.marker == "==" ? "yellow" : action.marker) : "1"
        part.addAttribute(key, value: value, range: all)
      }
    }
    return (range,part)
  }
}

extension Formatting {
  static func input(_ value: String, in storage: NSTextStorage, target: NSRange, projection: EditorProjection?,
                    typingAttributes: [NSAttributedString.Key: Any],
                    rememberInlineRule: (EditorReplacement) -> Void,
                    replaceRich: (NSRange, NSAttributedString) -> Void,
                    setMark: (NSAttributedString.Key, String) -> Void) -> Bool {
    // Ordinary keystrokes cannot complete a shortcut. Avoid materializing
    // the paragraph prefix or asking the Markdown importer about them.
    guard !value.isEmpty, projection?.session.composition.shouldTriggerInputRules != false else { return false }
    if value.utf16.count == 1,
      ![" ", "\n", ":", "*", "_", "~", "=", "+", "`", ")", "]", ">", "$", "^", ";"].contains(value)
    { return false }
    let s = storage.string as NSString
    guard NSMaxRange(target) <= s.length else { return false }
    if RichDocument.isCode(storage, at: target.location) {
      if value == "\n", target.length == 0 {
        let lineRange = s.lineRange(for: target)
        let line = NSRange(location: lineRange.location, length: target.location - lineRange.location)
        let current = s.substring(with: line)
        // Only an explicit closing fence leaves a code block. Empty code lines
        // remain code; Cmd + Return is the dedicated exit gesture.
        if ["```", "~~~"].contains(current) {
          // Replace the whole closing-fence line including its terminator so
          // the code block retains its content newline and exits with a single
          // body paragraph break instead of adding an extra blank line.
          replaceRich(lineRange, NSAttributedString(string: "\n"))
          return true
        }
      }
      return false
    }
    if value.count > 1 {
      if RichDocument.insertionContext(in: storage, at: target.location) == .quote { return false }
      replaceRich(target, RichDocument.pasted(value).attributed())
      return true
    }
    guard target.length == 0 else { return false }
    let line = s.lineRange(for: target)
    var prefix = NSRange(location: line.location, length: target.location - line.location)
    guard prefix.length <= 8192 else { return false }
    // Only reconsider the suffix after the last media object. Its source
    // and any attachment IDs are already part of the native document.
    let lastObject = s.range(of: "\u{fffc}", options: .backwards, range: prefix)
    if lastObject.location != NSNotFound {
      prefix = NSRange(location: NSMaxRange(lastObject), length: target.location - NSMaxRange(lastObject))
    }
    let before = s.substring(with: prefix)
    var input = before + value
    let registry = projection?.session.extensions ?? .haruDefaults()
    let match = registry.matchInputRule(lineText: input, caretUTF16: input.utf16.count,
      composition: projection?.session.composition ?? CompositionCoordinator())
    if let match {
      guard match.matchedRange == NSRange(location: 0, length: input.utf16.count) else { return false }
      switch match.commandName {
      case "setHeading", "setQuote", "setCallout", "insertCodeBlock":
        let key: String
        if match.commandName == "setHeading" {
          guard let level = Int(match.payload), (1...6).contains(level) else { return false }
          key = "heading"
        } else if match.commandName == "setQuote" || match.commandName == "setCallout" {
          key = "quote"
        } else {
          key = "fence"
        }
        let logicalLenBefore = HaruBlockSentinel.logicalLength(of: storage)
        let hadNewlineAfterPrefix = NSMaxRange(prefix) < logicalLenBefore
          && s.character(at: NSMaxRange(prefix)) == 10
        replaceRich(prefix, NSAttributedString(string: ""))
        setMark(RichRun.key(key), match.payload)
        // Record immediate Backspace reversal (H01) so pressing Backspace right after
        // `# `, `> `, `!! `, or ``` restores the literal trigger without eating the prior newline.
        let insertedNewline = !hadNewlineAfterPrefix
          && prefix.location < HaruBlockSentinel.logicalLength(of: storage)
          && (storage.string as NSString).character(at: prefix.location) == 10
        let literal = NSAttributedString(string: input)
        rememberInlineRule(EditorReplacement(
          NSRange(location: prefix.location, length: insertedNewline ? 1 : 0),
          literal,
          selection: NSRange(location: prefix.location + literal.length, length: 0)
        ))
        return true
      case "wrapInList":
        guard let projection, match.payload == before,
          let marker = ListProjection.conversion(before, at: prefix.location, in: storage, projection: projection)
        else { return false }
        replaceRich(prefix, NSAttributedString(string: marker))
        return true
      case "insertFootnote":
        let label = match.payload
        guard !label.isEmpty, before.hasSuffix("[^" + label) else { return false }
        let length = label.utf16.count + 2
        replaceRich(NSRange(location: target.location - length, length: length),
          NSAttributedString(string: label, attributes: [RichRun.key("footnote"): "reference"]))
        return true
      case "importInline", "importSeparator", "importBlock", "defineFootnote": break
      default: return false
      }
    }
    if match?.commandName == "defineFootnote", prefix.length > 0, !before.contains("\u{fffc}"),
      storage.attribute(RichRun.key("footnote"), at: prefix.location, effectiveRange: nil) as? String == "reference",
      RichDocument.runs(in: storage.attributedSubstring(from: prefix)).contains(where: {
        $0.kind == "footnote" && $0.length == prefix.length
      }) {
      replaceRich(prefix, NSAttributedString(string: before, attributes: [RichRun.key("footnote"): "definition"]))
      return true
    }
    if value == "\n", target.location > 0,
      storage.attribute(RichRun.key("heading"), at: target.location-1, effectiveRange: nil) != nil {
      replaceRich(target, NSAttributedString(string: "\n"))
      return true
    }
    if value == "\n" {
      let separator = match?.commandName == "importSeparator"
      guard registry.markdownInput != nil, separator || match?.commandName == "importBlock" else { return false }
      let definition = match?.payload == "definition"
      let table = match?.payload == "table"
      if line.location > 0 && (separator || definition || table) {
        let prior = s.lineRange(for: NSRange(location: line.location - 1, length: 0))
        if table && !separator {
          guard storage.attribute(RichRun.key("payload"), at: prior.location, effectiveRange: nil) == nil else { return false }
          let alignment = (storage.attribute(RichRun.key("tableHeader"), at: prior.location, effectiveRange: nil)
            ?? storage.attribute(RichRun.key("tableRow"), at: prior.location, effectiveRange: nil)) as? String
          guard let alignment, !alignment.isEmpty, !before.contains("\u{fffc}") else { return false }
          let row = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: prefix))
          let pipes = before.utf16.enumerated().compactMap { $0.element == 124 ? $0.offset : nil }
          guard !before.contains("\\|") else { return false }
          var separators = pipes
          if separators.first == 0 { separators.removeFirst() }
          if separators.last == row.length - 1 { separators.removeLast() }
          guard separators.count + 1 == alignment.count else { return false }
          for i in pipes.reversed() {
            row.replaceCharacters(in: NSRange(location: i, length: 1), with:
              NSAttributedString(string: i == 0 || i == prefix.length - 1 ? "" : "\t"))
          }
          let spaces = try? NSRegularExpression(pattern: #"(?m)(?:^|(?<=\t)) +| +(?=\t|$)"#)
          for match in spaces?.matches(in: row.string, range: NSRange(location: 0, length: row.length)).reversed() ?? [] {
            row.deleteCharacters(in: match.range)
          }
          row.addAttribute(RichRun.key("tableRow"), value: alignment, range: NSRange(location: 0, length: row.length))
          row.append(NSAttributedString(string: "\n"))
          // Finish the pending Markdown header and first body row together.
          let complete = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: prior))
          complete.append(row)
          let document = RichDocument(body: complete.string, runs: RichDocument.runs(in: complete), embeds: [])
          replaceRich(NSUnionRange(prior, prefix), document.attributed())
          return true
        }
        if prior.length <= 8192 && storage.attribute(RichRun.key("fence"), at: prior.location, effectiveRange: nil) == nil {
          prefix = NSUnionRange(prior, prefix)
        }
      }
      input = s.substring(with: prefix)
    } else {
      guard match?.commandName == "importInline" else { return false }
    }
    guard let codec = registry.markdownInput, !input.contains("\u{fffc}") else { return false }
    let old = storage.attributedSubstring(from: prefix)
    let previous = RichDocument.runs(in: old)
    let points = previous.flatMap { [UInt64($0.start), UInt64(NSMaxRange($0.range))] }
    guard let imported = codec(input, points), imported.body != input,
      imported.offsets.count == points.count else { return false }
    let doc = RichDocument(body: imported.body, runs: imported.richRuns, embeds: [], renderObjects: false)
    if value == "\n" {
      guard doc.runs.contains(where: { ["heading","rule","tableHeader","definition","footnote"].contains($0.kind) }) else { return false }
    } else if value != ";" && !(value == ">" && (input.contains("</") || input.hasSuffix("<br>"))) && !doc.runs.contains(where: { NSMaxRange($0.range) == doc.body.utf16.count }) {
      return false
    }
    // Keep all existing marks on earlier text and nested content.
    let part = doc.attributed()
    for (i, run) in previous.enumerated() {
      let a = imported.offsets[2*i], b = imported.offsets[2*i+1]
      guard a >= 0, a <= b, b <= part.length else { return false }
      if b > a { run.apply(to: part, in: NSRange(location: a, length: b-a)) }
    }
    if value == "\n", !part.string.hasSuffix("\n") { part.append(NSAttributedString(string: "\n")) }
    let projected = RichDocument(body: part.string, runs: RichDocument.runs(in: part), embeds: [])
    let replacement = projected.attributed()
    replaceRich(prefix, replacement)
    if value != "\n", replacement.length > 0 {
      let literal = NSMutableAttributedString(attributedString: old)
      literal.append(NSAttributedString(string: value, attributes: typingAttributes))
      rememberInlineRule(EditorReplacement(NSRange(location: prefix.location, length: replacement.length), literal))
    }
    return true
  }

}

extension Formatting {
  /// Returns true when a rich-mode character edit is ordinary prose typing inside
  /// an existing body paragraph with no semantic formatting or block classification
  /// changes, so we can skip repainting attributes and disrupting TextKit 2 layout.
  static func isOrdinaryBodyProseEdit(_ span: NSRange, in storage: NSAttributedString) -> Bool {
    guard span.length > 0, NSMaxRange(span) <= storage.length
    else { return false }
    let ns = (storage as? NSMutableAttributedString).map { $0.mutableString as NSString } ?? (storage.string as NSString)
    // Empty and body paragraphs have identical typography. When Return
    // appends a clean body line, native typing already supplied its style.
    if span.length == 1, NSMaxRange(span) == ns.length, ns.character(at: span.location) == 10,
      span.location > 0, ns.character(at: span.location - 1) == 10,
      let style = storage.attribute(.paragraphStyle, at: span.location, effectiveRange: nil) as? NSParagraphStyle,
      let font = storage.attribute(.font, at: span.location, effectiveRange: nil) as? EditorFont,
      style == HaruDocumentTypography.defaultBodyStyle(base: font),
      storage.attribute(RichRun.key("fence"), at: span.location, effectiveRange: nil) == nil,
      storage.attribute(RichRun.key("quote"), at: span.location, effectiveRange: nil) == nil,
      storage.attribute(RichRun.key("heading"), at: span.location, effectiveRange: nil) == nil
    { return true }
    let inserted = ns.substring(with: span)
    for scalar in inserted.unicodeScalars {
      if scalar == "\n" || scalar == "\r" || scalar == "\t"
        || scalar.value == 0xFFFC || scalar.value == 0x2610 || scalar.value == 0x2611
      {
        return false
      }
    }
    let line = ns.lineRange(for: span)
    let lineEnd = line.length > 0 && ns.character(at: NSMaxRange(line) - 1) == 10
      ? NSMaxRange(line) - 1 : NSMaxRange(line)
    let contentLength = lineEnd - line.location
    // If the line was previously empty, neighbor paragraph spacing may depend on nextIsEmpty.
    guard contentLength > span.length else { return false }
    let specialKeys: [NSAttributedString.Key] = [
      .attachment, .link,
      RichRun.key("fence"), RichRun.key("heading"), RichRun.key("quote"),
      RichRun.key("tableHeader"), RichRun.key("tableRow"), RichRun.key("rule"),
      RichRun.key("code"), RichRun.key("url"), RichRun.key("footnote"),
      RichRun.key("math"), RichRun.key("wiki"), RichRun.key("image"),
      Formatting.checkMarker, Formatting.inlineCodePill,
      Formatting.codeBlockLine, Formatting.quoteBlockLine,
      Formatting.calloutKind, Formatting.tableColumnStops,
    ]
    var hasSpecial = false
    storage.enumerateAttributes(in: line, options: []) { attrs, _, stop in
      for key in specialKeys where attrs[key] != nil {
        hasSpecial = true
        stop.pointee = true
        return
      }
    }
    return !hasSpecial
  }

  /// Plan the entire slash command before touching the live document. A
  /// footnote replaces the trigger and the tail in one attributed patch.
  static func slashInsertion(_ command: String, in storage: NSAttributedString, trigger: NSRange)
    -> EditorReplacement?
  {
    guard command == "formula" || command == "footnote",
      trigger.location >= 0, trigger.length >= 0, trigger.location <= storage.length - trigger.length,
      let (range, part) = insertion(command, label: nil, storage: storage,
        selection: NSRange(location: NSMaxRange(trigger), length: 0)),
      range.location == NSMaxRange(trigger)
    else { return nil }
    return EditorReplacement(NSRange(location: trigger.location, length: trigger.length + range.length),
      part, select: command == "formula")
  }

  static func slashStyle(_ action: WritingAction, in storage: NSAttributedString,
    trigger triggerRange: NSRange, base: EditorFont, projection: EditorProjection? = nil
  ) -> (EditorReplacement, [NSAttributedString.Key: Any]?)? {
    guard triggerRange.location >= 0, triggerRange.length >= 0,
      triggerRange.location <= storage.length - triggerRange.length else { return nil }
    if action.command == "divider" || action.command == "table" {
      guard let (range, part) = styled(storage, selection: triggerRange, action: action) else { return nil }
      return (EditorReplacement(range, part), nil)
    }
    let ns = storage.string as NSString
    let lineRange = ns.lineRange(for: triggerRange)
    guard lineRange.location != NSNotFound, NSMaxRange(lineRange) <= storage.length else { return nil }
    let relTrigger = NSRange(location: triggerRange.location - lineRange.location, length: triggerRange.length)
    let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: lineRange))
    guard NSMaxRange(relTrigger) <= part.length else { return nil }
    part.replaceCharacters(in: relTrigger, with: "")

    let hasTrailingNewline = part.length > 0 && (part.string as NSString).character(at: part.length - 1) == 10
    let contentLen = hasTrailingNewline ? part.length - 1 : part.length
    let contentRange = NSRange(location: 0, length: contentLen)

    let blockKeys = action.command == "code"
      ? ["heading", "quote", "fence", "bold", "italic", "strike", "underline", "highlight", "code", "link", "url", "math", "footnote", "wiki", "image"]
      : ["heading", "quote", "fence"]
    for name in blockKeys {
      part.removeAttribute(RichRun.key(name), range: NSRange(location: 0, length: part.length))
    }

    var postTypingAttributes: [NSAttributedString.Key: Any]? = nil
    var targetCaretOffset = lineRange.location + relTrigger.location

    if action.command == "code" {
      for attr in [NSAttributedString.Key.link, .backgroundColor, .underlineStyle, .strikethroughStyle, .baselineOffset] {
        part.removeAttribute(attr, range: NSRange(location: 0, length: part.length))
      }
      if part.length == 0 { part.append(NSAttributedString(string: "\n")) }
      part.addAttribute(RichRun.key("fence"), value: "", range: NSRange(location: 0, length: part.length))
      postTypingAttributes = HaruDocumentTypography.codeTypingAttributes(language: "", base: base, lineCount: 1, firstLine: true)
    } else if action.marker.hasPrefix("#") {
      let level = max(1, min(6, action.marker.count - 1))
      // A blank heading owns its paragraph terminator, just like a blank quote or fence.
      if part.length == 0 { part.append(NSAttributedString(string: "\n")) }
      let headingRange = contentLen == 0 ? NSRange(location: 0, length: 1) : contentRange
      part.addAttribute(RichRun.key("heading"), value: String(level), range: headingRange)
      var attrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
      attrs[RichRun.key("heading")] = String(level)
      attrs[.font] = HaruDocumentTypography.headingFont(level: level, base: base)
      postTypingAttributes = attrs
    } else if action.marker.hasPrefix("> ") {
      if part.length == 0 { part.append(NSAttributedString(string: "\n")) }
      let quoteRange = NSRange(location: 0, length: part.length)
      if part.length > 0 {
        part.addAttribute(RichRun.key("quote"), value: action.marker == "> " ? "1" : "NOTE", range: quoteRange)
      }
      var attrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
      attrs[RichRun.key("quote")] = action.marker == "> " ? "1" : "NOTE"
      postTypingAttributes = attrs
    } else if let command = ListProjection.styleCommand(for: action.marker, force: true) {
      guard let projection,
        let mapped = ListProjection.applyPrefixes(command, to: part, caret: relTrigger.location),
        projection.commitListCommand(command, in: storage, at: lineRange.location, selection: triggerRange,
          removing: triggerRange, projected: part)
      else { return nil }
      targetCaretOffset = lineRange.location + mapped
    }

    let caret = min(max(0, targetCaretOffset), storage.length - lineRange.length + part.length)
    return (EditorReplacement(lineRange, part, selection: NSRange(location: caret, length: 0)),
      postTypingAttributes)
  }
}
