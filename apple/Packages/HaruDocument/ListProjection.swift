#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// V2 storage includes a visual prefix. It is a protected preamble in the
/// native projection, never part of the paragraph's semantic text.
struct ListProjection {
  let preamble: NSRange
  let marker: NSRange
  let contentStart: Int

  static func at(_ offset: Int, in storage: NSAttributedString) -> Self? {
    guard offset >= 0, offset <= storage.length, storage.length > 0 else { return nil }
    let text = (storage as? NSMutableAttributedString)?.mutableString ?? (storage.string as NSString)
    let start = text.lineRange(for: NSRange(location: offset, length: 0)).location
    var i = start
    while i < text.length && (text.character(at: i) == 32 || text.character(at: i) == 9) { i += 1 }
    guard i < text.length else { return nil }
    let markerStart = i
    switch text.character(at: i) {
    case 0x2022, 0x2610, 0x2611: i += 1
    case 48...57:
      while i < text.length && (48...57).contains(text.character(at: i)) { i += 1 }
      guard i - markerStart <= 9, i < text.length, text.character(at: i) == 46 else { return nil }
      i += 1
    default: return nil
    }
    guard i < text.length, text.character(at: i) == 32,
      !RichDocument.isCode(storage, at: markerStart) else { return nil }
    return Self(preamble: NSRange(location: start, length: i + 1 - start),
      marker: NSRange(location: markerStart, length: i + 1 - markerStart), contentStart: i + 1)
  }

  static func isEmptyItem(at offset: Int, in storage: NSTextStorage) -> Bool {
    guard let item = at(offset, in: storage), offset == item.contentStart else { return false }
    return offset == RichDocument.logicalLength(of: storage)
      || (offset < storage.length && storage.mutableString.character(at: offset) == 10)
  }

  /// Native replacements are allowed to consume an entire structural prefix,
  /// including as part of a multi-paragraph cut, but never a fraction of one.
  static func permitsNativeEdit(_ range: NSRange, in storage: NSAttributedString) -> Bool {
    guard range.location >= 0, range.location <= storage.length, range.length >= 0,
      range.length <= storage.length - range.location else { return false }
    if let item = at(range.location, in: storage), range.location < item.contentStart {
      guard range.location == item.preamble.location, NSMaxRange(range) >= item.contentStart else { return false }
    }
    let end = NSMaxRange(range)
    if let item = at(end, in: storage), end < item.contentStart {
      // The newline belongs to the preceding paragraph. Deleting only that
      // newline would leave a structural prefix embedded in ordinary text.
      let text = storage.string as NSString
      return end == item.preamble.location && range.location ==
        text.lineRange(for: NSRange(location: range.location, length: 0)).location
    }
    return true
  }

  static func protectedSelection(_ range: NSRange, previous: NSRange, in storage: NSAttributedString) -> NSRange {
    guard range.location != NSNotFound, range.location <= storage.length,
      range.length <= storage.length - range.location else { return range }
    if range.length == 0, let item = at(range.location, in: storage), range.location < item.contentStart {
      if previous.length == 0, previous.location == item.contentStart,
        range.location + 1 == item.contentStart, item.preamble.location > 0 {
        let ns = storage.string as NSString
        return NSRange(location: ns.rangeOfComposedCharacterSequence(at: item.preamble.location - 1).location, length: 0)
      }
      return NSRange(location: item.contentStart, length: 0)
    }
    guard range.length > 0 else { return range }
    // Exact whole-line selections remain structural selections. Partial endpoints
    // cannot land between a marker and its separator.
    func snapped(_ pos: Int) -> Int {
      guard let item = at(pos, in: storage), pos > item.preamble.location, pos < item.contentStart else { return pos }
      return item.contentStart
    }
    var lower = snapped(range.location)
    var upper = snapped(NSMaxRange(range))
    if let item = at(lower, in: storage), lower == item.preamble.location,
      upper <= item.contentStart { lower = item.contentStart; upper = item.contentStart }
    if let item = at(upper, in: storage), upper == item.preamble.location, lower < upper,
      (storage.string as NSString).lineRange(for: NSRange(location: lower, length: 0)).location != lower {
      upper = item.contentStart
    }
    return NSRange(location: lower, length: max(0, upper - lower))
  }

  static func styleCommand(for marker: String, force: Bool = false) -> String? {
    switch marker {
    case "- [ ] ", "☐ ": return force ? "setChecklist" : "checklist"
    case "• ", "- ": return force ? "setBullet" : "bullet"
    case "1. ": return force ? "setOrdered" : "ordered"
    default: return nil
    }
  }

  /// Rust resolves list families, indentation, toggling and numbering. Apply
  /// its validated prefix patches in reverse so body marks and objects survive.
  static func applyPrefixes(_ command: String, to part: NSMutableAttributedString, caret: Int) -> Int? {
    guard let updates = prefixUpdates(command, in: part.string) else { return nil }
    var result = caret
    for (range, replacement) in updates.reversed() {
      if range.location <= result {
        result = max(range.location, result - range.length) + replacement.utf16.count
      }
      if part.attributedSubstring(from: range).string != replacement {
        part.replaceCharacters(in: range, with: NSAttributedString(string: replacement))
      }
    }
    return result
  }

  /// Keeps a nonempty native selection attached to its original content across
  /// structural prefix edits. The semantic transaction records the same mapped
  /// endpoints, so native and shared selections stay aligned.
  static func selectionAfterPrefixes(_ selection: NSRange, command: String, in text: String) -> NSRange? {
    guard selection.location >= 0, selection.length >= 0,
      selection.location <= text.utf16.count - selection.length,
      let updates = prefixUpdates(command, in: text) else { return nil }
    var mapped = selection
    var delta = 0
    for (range, replacement) in updates {
      let current = NSRange(location: range.location + delta, length: range.length)
      mapped = EditorPositionMap(removed: current, insertedLength: replacement.utf16.count).map(mapped)
      delta += replacement.utf16.count - range.length
    }
    return mapped
  }

  private static func prefixUpdates(_ command: String, in source: String) -> [(NSRange, String)]? {
    let text = source as NSString
    var lines: [NSRange] = []
    var cursor = 0
    repeat {
      let line = text.lineRange(for: NSRange(location: cursor, length: 0))
      lines.append(line)
      cursor = NSMaxRange(line)
    } while cursor < text.length
    let session = EditorSession(executor: { haruCommand(input: $0) })
    guard let response = try? session.callRust(op: "listPrefixes", payload: [
      "command": command, "lines": lines.map { text.substring(with: $0) }
    ]), let patches = response["patches"] as? [[String: Any]], patches.count == lines.count else { return nil }
    var updates: [(NSRange, String)] = []
    for (line, patch) in zip(lines, patches) {
      guard let count = patch["remove"] as? Int, count >= 0, count <= line.length,
        let prefix = patch["text"] as? String else { return nil }
      updates.append((NSRange(location: line.location, length: count), prefix))
    }
    return updates
  }

  /// The native adapter only projects the changed prefix. Text, marks and
  /// attachments outside the patch stay in their original storage.
  @MainActor static func conversion(_ prefix: String, at start: Int, in storage: NSTextStorage,
    projection: EditorProjection) -> String? {
    let kind: String
    var number: UInt32 = 1
    switch prefix {
    case "- [ ]", "• [ ]", "• [x]", "- [x]": kind = "checklist"
    case "-", "*", "+": kind = "bullet"
    default:
      guard prefix.hasSuffix("."), prefix.utf16.count <= 10,
        prefix.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }),
        let n = UInt32(prefix.dropLast()), n > 0 else { return nil }
      number = n
      kind = "ordered"
    }
    do {
      let (id, session) = try projection.prepareListCommand(in: storage, at: start, converting: true)
      let point = SemanticTextPoint(nodeID: id, utf16Offset: prefix.utf16.count)
      let caret = SemanticTextPoint(nodeID: id + ":p", utf16Offset: 0)
      try session.dispatchStructural(steps: [
        ["step": "replaceText", "node_id": id, "start": 0, "removed_len": prefix.utf16.count, "text": ""],
        ["step": "wrapInList", "node_id": id, "list_id": id + ":list", "item_id": id,
         "content_id": caret.nodeID, "list_kind": kind, "checked": prefix.hasSuffix("[x]"), "start": number]
      ], origin: "nativeTyping", selectionBefore: EditorSession.textSelection(anchor: point, head: point),
        selectionAfter: EditorSession.textSelection(anchor: caret, head: caret))
      guard let list = (session.documentJSON?["nodes"] as? [[String: Any]])?.first(where: {
        $0["id"] as? String == id + ":list"
      }) else { return nil }
      let rendered: String
      switch list["kind"] as? String {
      case "checklist":
        guard let checked = (list["items"] as? [[String: Any]])?.first?["checked"] as? Bool else { return nil }
        rendered = checked ? "☑ " : "☐ "
      case "bulletList": rendered = "• "
      case "orderedList":
        guard let n = list["start"] as? Int else { return nil }
        rendered = "\(n). "
      default: return nil
      }
      session.markerLengths[caret.nodeID] = rendered.utf16.count
      try projection.session.publishNativeInput(session)
      return rendered
    } catch { return nil }
  }

  @MainActor static func returnKey(in storage: NSTextStorage, selection: NSRange,
    projection: EditorProjection) -> EditorReplacement? {
    guard selection.length == 0, let item = at(selection.location, in: storage),
      selection.location >= item.contentStart else { return nil }
    let text = storage.mutableString
    if selection.location == item.contentStart,
      selection.location == storage.length || text.character(at: selection.location) == 10 {
      return backspace(in: storage, selection: selection, projection: projection)
    }
    do {
      let (id, session) = try projection.prepareListCommand(in: storage, at: item.preamble.location, converting: false)
      let offset = selection.location - item.contentStart
      let next = UUID().uuidString
      let before = SemanticTextPoint(nodeID: id + ":p", utf16Offset: offset)
      let after = SemanticTextPoint(nodeID: next + ":p", utf16Offset: 0)
      try session.dispatchStructural(steps: [
        ["step": "splitListItem", "item_id": id, "offset": offset,
         "new_item_id": next, "new_content_id": after.nodeID]
      ], origin: "nativeTyping", selectionBefore: EditorSession.textSelection(anchor: before, head: before),
        selectionAfter: EditorSession.textSelection(anchor: after, head: after))
      let indent = text.substring(with: NSRange(location: item.preamble.location,
        length: item.marker.location - item.preamble.location))
      let marker: String
      switch text.character(at: item.marker.location) {
      case 0x2610, 0x2611: marker = "☐ "
      case 0x2022: marker = "• "
      default:
        guard let number = Int(text.substring(with: item.marker).dropLast(2)) else { return nil }
        marker = "\(number + 1). "
      }
      let preamble = indent + marker
      session.markerLengths[after.nodeID] = preamble.utf16.count
      try projection.session.publishNativeInput(session)
      return EditorReplacement(selection, NSAttributedString(string: "\n" + preamble))
    } catch { return nil }
  }

  @MainActor static func backspace(in storage: NSTextStorage, selection: NSRange,
    projection: EditorProjection) -> EditorReplacement? {
    guard selection.length == 0, let item = at(selection.location, in: storage),
      selection.location == item.contentStart else { return nil }
    do {
      let (id, session) = try projection.prepareListCommand(in: storage, at: item.preamble.location, converting: false)
      guard let parent = session.projection.node(forID: id)?.parentID else { return nil }
      let caret = SemanticTextPoint(nodeID: id + ":p", utf16Offset: 0)
      let selection = EditorSession.textSelection(anchor: caret, head: caret)
      try session.dispatchStructural(steps: [
        ["step": "unwrapListItem", "list_id": parent, "item_id": id]
      ], selectionBefore: selection, selectionAfter: selection)
      session.markerLengths[caret.nodeID] = nil
      try projection.session.publishNativeInput(session)
      return EditorReplacement(item.preamble, NSAttributedString(string: ""))
    } catch { return nil }
  }

  @MainActor static func toggle(at position: Int, in storage: NSTextStorage, selection: NSRange,
    projection: EditorProjection) -> EditorReplacement? {
    guard let item = at(position, in: storage), item.marker.location == position else { return nil }
    let code = storage.mutableString.character(at: position)
    guard code == 0x2610 || code == 0x2611 else { return nil }
    do {
      let (id, session) = try projection.prepareListCommand(in: storage, at: item.preamble.location, converting: false)
      try session.adoptSelection(anchor: selection.location, head: NSMaxRange(selection))
      try session.dispatchStructural(steps: [
        ["step": "setListItemChecked", "item_id": id, "checked": code == 0x2610]
      ])
      try projection.session.publishNativeInput(session)
      return EditorReplacement(NSRange(location: position, length: 1),
        NSAttributedString(string: code == 0x2610 ? "☑" : "☐",
          attributes: storage.attributes(at: position, effectiveRange: nil)), selection: selection)
    } catch { return nil }
  }
}
