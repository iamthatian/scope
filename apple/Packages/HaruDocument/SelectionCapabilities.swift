import Foundation

/// Native ranges are local to one projection. Never use the mask for clipboard,
/// deletion or structural commands. Newlines are separate visual indicators.
struct SelectionCapabilities: Equatable {
  enum Span { case text, code, object, lineBreak }
  let eligible: [NSRange]
  let containsProtectedContent: Bool

  @MainActor init(_ selection: NSRange, in storage: NSAttributedString) {
    var runs: [NSRange] = []
    var protected = false
    Self.enumerate(selection, in: storage) { kind, range in
      switch kind {
      case .text: runs.append(range)
      case .code, .object: protected = true
      case .lineBreak: break
      }
    }
    eligible = runs
    containsProtectedContent = protected
  }

  @MainActor static func enumerate(_ selection: NSRange, in storage: NSAttributedString,
    _ visit: (Span, NSRange) -> Void) {
    let range = HaruBlockSentinel.clampRange(selection, in: storage)
    let text = (storage as? NSMutableAttributedString)?.mutableString ?? storage.string as NSString
    var cursor = range.location
    while cursor < NSMaxRange(range) {
      var end = 0, contents = 0
      text.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: cursor, length: 0))
      guard end > cursor else { break }
      let lower = max(cursor, ListProjection.at(cursor, in: storage)?.contentStart ?? cursor)
      let upper = min(contents, NSMaxRange(range))
      if lower < upper {
        let span = NSRange(location: lower, length: upper - lower)
        storage.enumerateAttributes(in: span) { attrs, part, _ in
          if attrs[.attachment] != nil || attrs[RichRun.key("rule")] != nil
            || attrs[RichRun.key("payload")] != nil {
            visit(.object, part)
          } else {
            let kind: Span = attrs[RichRun.key("fence")] == nil ? .text : .code
            var start = part.location
            while start < NSMaxRange(part) {
              let found = text.range(of: "\u{fffc}", options: .literal,
                range: NSRange(location: start, length: NSMaxRange(part) - start))
              let stop = found.location == NSNotFound ? NSMaxRange(part) : found.location
              if stop > start { visit(kind, NSRange(location: start, length: stop - start)) }
              if found.location == NSNotFound { break }
              visit(.object, found)
              start = NSMaxRange(found)
            }
          }
        }
      }
      let separator = NSIntersectionRange(range, NSRange(location: contents, length: end - contents))
      if separator.length > 0 { visit(.lineBreak, separator) }
      cursor = end
    }
  }
}
