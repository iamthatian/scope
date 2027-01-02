import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// Shared semantic editing helpers for first-class disclosure sections. Native
/// storage carries section identity on the block terminator as a projection of
/// V3 `Section` nodes; folding is never encoded as document content.
enum SectionEditing {
  static let indentPerLevel: CGFloat = 24
  static let titleTextOffset: CGFloat = 18
  static var attributeKey: NSAttributedString.Key { RichRun.key("section") }

  static func ref(in storage: NSAttributedString, at location: Int) -> SemanticBlocks.SectionRef? {
    guard location >= 0, location < storage.length,
      let raw = storage.attribute(attributeKey, at: location, effectiveRange: nil) as? String
    else { return nil }
    return SemanticBlocks.SectionRef(runValue: raw)
  }

  /// Reads the structural attribute from a line's terminator when present;
  /// characters inside a line may inherit a parent section's title attribute.
  private static func logicalLength(of storage: NSAttributedString) -> Int {
    let length = storage.length
    guard length >= 2, (storage.string as NSString).character(at: length - 1) == 0x200B,
      storage.attribute(NSAttributedString.Key("HaruTrailingBreak"), at: length - 1,
        effectiveRange: nil) != nil
    else { return length }
    return length - 1
  }

  static func lineRef(in storage: NSAttributedString, line: NSRange) -> SemanticBlocks.SectionRef? {
    let limit = logicalLength(of: storage)
    guard line.location >= 0, line.location < limit else { return nil }
    let end = min(NSMaxRange(line), limit)
    guard end > line.location else { return nil }
    let text = storage.string as NSString
    let last = end - 1
    if text.character(at: last) == 10 {
      return ref(in: storage, at: last)
    }
    return ref(in: storage, at: line.location)
  }

  static func lineRange(in text: NSString, at location: Int) -> NSRange {
    guard text.length > 0 else { return NSRange(location: 0, length: 0) }
    let clamped = min(max(0, location), text.length - 1)
    return text.lineRange(for: NSRange(location: clamped, length: 0))
  }

  /// Text indent for a projected section line. A section title at ancestor
  /// depth `d` and the body blocks inside it (depth `d + 1`) align to the same
  /// text origin, leaving one disclosure slot before each title.
  static func textIndent(for ref: SemanticBlocks.SectionRef) -> CGFloat {
    if ref.id.isEmpty {
      guard ref.depth > 0 else { return 0 }
      return titleTextOffset + CGFloat(ref.depth - 1) * indentPerLevel
    }
    return titleTextOffset + CGFloat(ref.depth) * indentPerLevel
  }

  static func title(id: String, depth: Int) -> SemanticBlocks.SectionRef {
    SemanticBlocks.SectionRef(id: id, depth: depth)
  }

  static func body(depth: Int) -> SemanticBlocks.SectionRef {
    SemanticBlocks.SectionRef(id: "", depth: depth)
  }

  /// Attributed replacement that promotes a paragraph into a semantic section.
  /// The final newline terminates the empty title paragraph; the trailing
  /// empty paragraph becomes its body.
  static func template(
    prefix: Bool,
    attributes: [NSAttributedString.Key: Any],
    identity: String = UUID().uuidString
  ) -> (content: NSAttributedString, selection: NSRange, titleRef: SemanticBlocks.SectionRef) {
    var base = attributes
    base.removeValue(forKey: attributeKey)
    let string = (prefix ? "\n" : "") + "\n"
    let result = NSMutableAttributedString(string: string, attributes: base)
    let terminator = result.length - 1
    let ref = title(id: identity, depth: 0)
    result.addAttribute(attributeKey, value: ref.runValue,
      range: NSRange(location: terminator, length: 1))
    // Caret starts at the beginning of the title paragraph, before its newline.
    return (result, NSRange(location: prefix ? 1 : 0, length: 0), ref)
  }

  struct Patch {
    var range: NSRange
    var content: NSAttributedString
    var selection: NSRange
    var typing: [NSAttributedString.Key: Any]?
  }

  enum TitleReturn {
    case focus(NSRange, ref: SemanticBlocks.SectionRef)
    case patch(Patch)
  }

  /// Enter on a section title focuses the first existing body line or creates
  /// one inside the section. The newline carries the body depth so the trailing
  /// paragraph remains structurally inside this section.
  static func returnOnTitle(
    in storage: NSTextStorage,
    line: NSRange,
    ref: SemanticBlocks.SectionRef
  ) -> TitleReturn {
    let text = storage.mutableString
    let limit = logicalLength(of: storage)
    let lineEnd = min(NSMaxRange(line), limit)
    let hasNewline = line.length > 0 && lineEnd > line.location
      && text.character(at: lineEnd - 1) == 10
    let contentEnd = hasNewline ? lineEnd - 1 : lineEnd
    let base = line.location < limit
      ? storage.attributes(at: line.location, effectiveRange: nil) : [:]
    var bodyAttributes = base
    bodyAttributes.removeValue(forKey: attributeKey)
    let bodyRef = body(depth: ref.depth + 1)
    if hasNewline {
      let nextStart = lineEnd
      if nextStart < limit {
        let nextLine = lineRange(in: text, at: nextStart)
        if let nextRef = lineRef(in: storage, line: nextLine),
          nextRef.depth > ref.depth
        {
          return .focus(NSRange(location: nextStart, length: 0), ref: nextRef)
        }
      }
      let insert = NSMutableAttributedString(string: "\n", attributes: bodyAttributes)
      insert.addAttribute(attributeKey, value: bodyRef.runValue,
        range: NSRange(location: 0, length: 1))
      return .patch(Patch(
        range: NSRange(location: nextStart, length: 0),
        content: insert,
        selection: NSRange(location: nextStart, length: 0),
        typing: sectionAttributes(bodyAttributes, ref: bodyRef)))
    }
    let insert = NSMutableAttributedString(string: "\n", attributes: base)
    insert.addAttribute(attributeKey, value: ref.runValue,
      range: NSRange(location: 0, length: 1))
    return .patch(Patch(
      range: NSRange(location: contentEnd, length: 0),
      content: insert,
      selection: NSRange(location: contentEnd + 1, length: 0),
      typing: sectionAttributes(bodyAttributes, ref: bodyRef)))
  }

  static func sectionAttributes(
    _ base: [NSAttributedString.Key: Any],
    ref: SemanticBlocks.SectionRef
  ) -> [NSAttributedString.Key: Any] {
    var next = base
    next[attributeKey] = ref.runValue
    return next
  }

  /// Number of trailing lines that still belong to the section rooted at
  /// `titleLine` (title excluded). Stops at the next sibling or ancestor line.
  static func bodyLineRanges(
    in storage: NSAttributedString,
    titleLine: NSRange,
    depth: Int
  ) -> [NSRange] {
    let text = storage.string as NSString
    let limit = logicalLength(of: storage)
    var ranges: [NSRange] = []
    var cursor = NSMaxRange(titleLine)
    while cursor < limit {
      let line = lineRange(in: text, at: cursor)
      guard let ref = lineRef(in: storage, line: line), ref.depth > depth else { break }
      ranges.append(line)
      let next = min(NSMaxRange(line), limit)
      if next <= cursor { break }
      cursor = next
    }
    return ranges
  }

  /// Rewrites section attributes over an arbitrary line range using the same
  /// characters, so edits flow through the normal publication/history path.
  static func reattributed(
    in storage: NSTextStorage,
    range: NSRange,
    transform: (NSRange, NSRange, SemanticBlocks.SectionRef?) -> SemanticBlocks.SectionRef?
  ) -> NSAttributedString {
    let text = storage.mutableString
    let part = storage.attributedSubstring(from: range).mutableCopy() as! NSMutableAttributedString
    var cursor = 0
    while cursor <= range.length {
      let absolute = range.location + cursor
      let lineStart = cursor
      let lineLength: Int
      if cursor == range.length { lineLength = 0 } else if absolute < text.length {
        let line = text.lineRange(for: NSRange(location: absolute, length: 0))
        lineLength = max(0, min(NSMaxRange(line), NSMaxRange(range)) - absolute)
      } else { lineLength = 0 }
      let localLine = NSRange(location: lineStart, length: lineLength)
      let current = lineLength > 0 && absolute < storage.length
        ? lineRef(in: storage, line: NSRange(location: absolute, length: lineLength)) : nil
      let next = transform(localLine, NSRange(location: absolute, length: lineLength), current)
      if lineLength > 0 {
        if let next {
          part.addAttribute(attributeKey, value: next.runValue, range: localLine)
        } else {
          part.removeAttribute(attributeKey, range: localLine)
        }
      }
      if lineLength == 0 { break }
      cursor += lineLength
    }
    return part
  }

  /// Returns whether an empty body paragraph is the final line of its section
  /// (the semantic "exit one level" trigger).
  static func isTrailingEmptyBodyLine(
    in storage: NSTextStorage,
    line: NSRange,
    ref: SemanticBlocks.SectionRef
  ) -> Bool {
    guard ref.id.isEmpty, ref.depth > 0 else { return false }
    let text = storage.mutableString
    let limit = logicalLength(of: storage)
    let lineEnd = min(NSMaxRange(line), limit)
    let hasNewline = lineEnd > line.location && text.character(at: lineEnd - 1) == 10
    let contentLen = max(0, lineEnd - line.location - (hasNewline ? 1 : 0))
    guard contentLen == 0 else { return false }
    let next = lineEnd
    if next >= limit { return true }
    let nextLine = lineRange(in: text, at: next)
    guard let nextRef = lineRef(in: storage, line: nextLine) else { return true }
    return nextRef.depth < ref.depth
  }

  static func clearSectionAttribute(
    in attributes: [NSAttributedString.Key: Any]
  ) -> [NSAttributedString.Key: Any] {
    var next = attributes
    next.removeValue(forKey: attributeKey)
    return next
  }
}
