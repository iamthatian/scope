import Foundation

enum Writing {
  struct Fold: Decodable { let header, start, end: Int }
  static func fold(_ body: String, caret: Int) -> Fold? {
    run(.fold(body: body, caret: UInt32(clamping: caret)), as: Fold.self)
  }
  struct Statistics: Decodable {
    let words, characters: Int
  }
  static func statistics(_ text: String) -> Statistics? {
    run(.statistics(body: text), as: Statistics.self)
  }
  struct Span {
    let kind: String
    let start, length: Int
    let target: String?
    let fileKey: String?
    let label: String?
    func fileName(in text: String) -> String? {
      guard fileKey != nil, NSMaxRange(range) <= text.utf16.count else { return nil }
      return label
    }
    var range: NSRange { NSRange(location: start, length: length) }
  }
  struct Edit: Decodable {
    let anchor: String?
    let body: String
    let location, length: Int
    var selection: NSRange { NSRange(location: location, length: length) }
  }
  static func run<T: Decodable>(_ operation: HaruOperation, as type: T.Type) -> T? {
    try? JSONDecoder().decode(type, from: haruExecute(operation: operation, context: nil, key: nil))
  }
  static func pasteHTML(_ html: String) -> String? {
    run(.pasteHtml(body: html), as: String.self)
  }
  static func spans(_ text: String) -> [Span] {
    haruSpans(body: text).map {
      Span(kind: $0.kind, start: Int($0.start), length: Int($0.length), target: $0.target,
           fileKey: $0.fileKey, label: $0.fileName)
    }
  }
  static func edit(
    _ command: String, text: String, selection: NSRange, target: String? = nil, label: String? = nil
  ) -> Edit? {
    guard let start = UInt32(exactly: selection.location), let length = UInt32(exactly: selection.length) else { return nil }
    return run(.editText(body: text, command: command, location: start, length: length, label: label, target: target), as: Edit.self)
  }
}

extension Writing {
  struct Section: Decodable {
    let offset, level: Int
    let title, body: String
    let parents: [Int]
    struct Part: Decodable { let text, note, math: String? }
    let parts: [Part]
  }
  static func sections(_ body: String) -> [Section] {
    run(.sections(body: body), as: [Section].self) ?? []
  }
  static func occurrence(
    _ query: String, in body: String, from cursor: Int = 0, backward: Bool = false
  ) -> NSRange? {
    guard !query.isEmpty,
      let hit = run(.occurrence(body: body, query: query, cursor: UInt32(clamping: cursor),
        backward: backward), as: [Int].self), hit.count == 2
    else { return nil }
    return NSRange(location: hit[0], length: hit[1])
  }
}

extension Writing {
  /// Canonical equivalence can hide changes in UTF-16 offsets. Reject length
  /// changes first so ordinary typing does not compare the document prefix.
  static func sameText(_ lhs: String, _ rhs: String) -> Bool {
    lhs.utf8.count == rhs.utf8.count && lhs.utf8.elementsEqual(rhs.utf8)
  }

  /// Native commands replace only changed graphemes. Replacing a shared
  /// suffix with plain text also removes its links, styling and attachments.
  static func commandChange(from old: String, to new: String) -> (range: NSRange, replacement: String)? {
    guard !sameText(old, new) else { return nil }
    var a = old[...], b = new[...]
    while let x = a.first, let y = b.first, x.utf8.elementsEqual(y.utf8) {
      a.removeFirst()
      b.removeFirst()
    }
    while let x = a.last, let y = b.last, x.utf8.elementsEqual(y.utf8) {
      a.removeLast()
      b.removeLast()
    }
    return (NSRange(a.startIndex..<a.endIndex, in: old), String(b))
  }

  // UIKit and AppKit both use UTF-16 offsets. Keep a selection on grapheme
  // boundaries when a remote edit replaces a span underneath it.
  static func project(_ selection: NSRange, from string: String, to body: String) -> NSRange {
    guard selection.location != NSNotFound else { return NSRange(location: 0, length: 0) }
    let old = string as NSString
    let new = body as NSString
    var prefix = 0
    var suffix = 0
    let limit = min(old.length, new.length)
    while prefix < limit, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
    while suffix < limit - prefix,
      old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix)
    { suffix += 1 }
    let map = EditorPositionMap(
      removed: NSRange(location: prefix, length: old.length - prefix - suffix),
      insertedLength: new.length - prefix - suffix)
    let projected = map.map(selection, followInsertion: false)
    func boundary(_ offset: Int) -> Int {
      if offset >= new.length { return new.length }
      return new.rangeOfComposedCharacterSequence(at: offset).location
    }
    let start = boundary(projected.location)
    let end = boundary(NSMaxRange(projected))
    return NSRange(location: start, length: max(0, end - start))
  }
}

/// A replacement in platform UTF-16 coordinates. A caret at an insertion can
/// stay before remote text or follow locally inserted text.
struct EditorPositionMap {
  let removed: NSRange
  let insertedLength: Int
  var inserted: NSRange { NSRange(location: removed.location, length: insertedLength) }

  func map(_ selection: NSRange, followInsertion: Bool = true) -> NSRange {
    guard selection.location != NSNotFound else { return NSRange(location: 0, length: 0) }
    func offset(_ position: Int, trailing: Bool) -> Int {
      if position < removed.location { return position }
      if position == removed.location {
        return removed.length == 0 && trailing ? NSMaxRange(inserted) : position
      }
      if position < NSMaxRange(removed) { return NSMaxRange(inserted) }
      return position - removed.length + insertedLength
    }
    let start = offset(selection.location, trailing: followInsertion)
    let end = offset(NSMaxRange(selection), trailing: selection.length == 0 && followInsertion)
    return NSRange(location: start, length: max(0, end - start))
  }

  /// Maps a single position (zero-length selection) across this replacement.
  func map(_ position: Int, followInsertion: Bool = false) -> Int {
    map(NSRange(location: position, length: 0), followInsertion: followInsertion).location
  }

  /// Maps a non-empty range across this replacement, keeping its endpoints on
  /// the same side of an insertion so the length is preserved unless the
  /// range is deleted.
  func map(_ range: NSRange) -> NSRange {
    map(range, followInsertion: true)
  }
}
