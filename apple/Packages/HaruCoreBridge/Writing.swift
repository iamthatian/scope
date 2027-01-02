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

  /// Ordered replacements, each in the coordinates left by the previous one.
  /// Compare exact graphemes so neither end can split a combining sequence.
  static func positionMaps(from old: String, to new: String) -> [EditorPositionMap] {
    guard !sameText(old, new) else { return [] }
    var a = old[...], b = new[...]
    var maps: [EditorPositionMap] = []
    func equal(_ x: Character, _ y: Character) -> Bool { x.utf8.elementsEqual(y.utf8) }
    while true {
      while let x = a.first, let y = b.first, equal(x, y) {
        a.removeFirst()
        b.removeFirst()
      }
      while let x = a.last, let y = b.last, equal(x, y) {
        a.removeLast()
        b.removeLast()
      }
      guard !a.isEmpty || !b.isEmpty else { return maps }
      let offset = b.startIndex.utf16Offset(in: new)
      // Bound diff work even when opening an unrelated document. Look ahead
      // for the next unchanged island and consume only the leading change.
      let window = 128
      if !a.isEmpty, !b.isEmpty, maps.count < 64 {
        let left = Array(a.prefix(window)), right = Array(b.prefix(window))
        let diff = right.difference(from: left, by: equal)
        var removed = 0, inserted = 0
        for case let .remove(index, _, _) in diff.removals.reversed() where index == removed {
          removed += 1
        }
        for case let .insert(index, _, _) in diff.insertions where index == inserted {
          inserted += 1
        }
        if removed < left.count, inserted < right.count, removed + inserted > 0,
          equal(left[removed], right[inserted]) {
          maps.append(EditorPositionMap(
            removed: NSRange(location: offset, length: a.prefix(removed).utf16.count),
            insertedLength: b.prefix(inserted).utf16.count))
          a.removeFirst(removed)
          b.removeFirst(inserted)
          continue
        }
      }
      maps.append(EditorPositionMap(removed: NSRange(location: offset, length: a.utf16.count),
        insertedLength: b.utf16.count))
      return maps
    }
  }

  // UIKit and AppKit both use UTF-16 offsets. Keep a selection on grapheme
  // boundaries when a remote edit replaces a span underneath it.
  static func project(_ selection: NSRange, from string: String, to body: String) -> NSRange {
    guard selection.location != NSNotFound else { return NSRange(location: 0, length: 0) }
    let new = body as NSString
    let projected = positionMaps(from: string, to: body).reduce(selection) {
      $1.map($0, followInsertion: false)
    }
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
