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
    let start = text.paragraphRange(for: NSRange(location: offset, length: 0)).location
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
        text.paragraphRange(for: NSRange(location: range.location, length: 0)).location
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
      (storage.string as NSString).paragraphRange(for: NSRange(location: lower, length: 0)).location != lower {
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
      let line = text.paragraphRange(for: NSRange(location: cursor, length: 0))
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
    guard let (kind, number) = ExtensionRegistry.listShortcut(prefix) else { return nil }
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

  /// Apply the structural edit and any changed sibling markers in a single
  /// attributed splice. The caret stays at the edit, before the renumbered tail.
  @MainActor private static func siblingPatch(_ edit: NSRange, insert: String, itemID: String,
    delta: Int, storage: NSTextStorage, draft: EditorSession) -> EditorReplacement? {
    guard let updates = siblingUpdates(edit, itemID: itemID, delta: delta, storage: storage, draft: draft)
    else { return nil }
    return splice(edit, insert: insert, updates: updates, storage: storage)
  }

  @MainActor private static func siblingUpdates(_ edit: NSRange, itemID: String, delta: Int,
    removingItems: Bool = false, storage: NSTextStorage, draft: EditorSession) -> [(NSRange, String)]? {
    guard let parent = draft.projection.node(forID: itemID)?.parentID,
      let current = draft.projection.node(forID: itemID + ":p"),
      let item = at(current.location, in: storage), item.contentStart == current.contentRange.location
    else { return nil }
    let text = storage.mutableString
    guard let ordinal = Int(text.substring(with: item.marker).dropLast(2)) else {
      return []
    }
    let siblings = draft.projection.children(of: parent)
    guard let index = siblings.firstIndex(where: { $0.nodeID == itemID }) else { return nil }
    var updates: [(NSRange, String)] = []
    var shift = delta
    for (distance, sibling) in siblings.dropFirst(index + 1).enumerated() {
      guard let leaf = draft.projection.node(forID: sibling.nodeID + ":p"),
        let row = at(leaf.location, in: storage), row.contentStart == leaf.contentRange.location,
        let old = Int(text.substring(with: row.marker).dropLast(2)), old == ordinal + distance + 1
      else { return nil }
      if row.marker.location < NSMaxRange(edit) {
        if removingItems { shift -= 1 }
        continue
      }
      let number = String(old + shift)
      guard number.count <= 9 else { return nil }
      let width = row.marker.length - 2 > String(old).count ? row.marker.length - 2 : item.marker.length - 2
      let padding = String(repeating: "0", count: max(0, width - number.count))
      let marker = padding + number + ". "
      updates.append((row.marker, marker))
      draft.markerLengths[leaf.nodeID] = row.preamble.length + marker.utf16.count - row.marker.length
    }
    return updates
  }

  @MainActor private static func splice(_ edit: NSRange, insert: String,
    updates: [(NSRange, String)], storage: NSTextStorage) -> EditorReplacement {
    let replacement = NSAttributedString(string: insert)
    guard let last = updates.last else { return EditorReplacement(edit, replacement) }
    let span = NSRange(location: edit.location, length: NSMaxRange(last.0) - edit.location)
    let result = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: span))
    for (marker, value) in updates.reversed() {
      result.replaceCharacters(in: NSRange(location: marker.location - edit.location, length: marker.length),
        with: NSAttributedString(string: value))
    }
    result.replaceCharacters(in: NSRange(location: 0, length: edit.length), with: replacement)
    return EditorReplacement(span, result, selection: NSRange(location: edit.location + replacement.length, length: 0))
  }

  /// Count consumed prefixes per original list. Nested lists and explicit
  /// restarts have distinct parents even when their rows are adjacent.
  @MainActor static func deletion(in storage: NSTextStorage, selection: NSRange,
    projection: EditorProjection) -> EditorReplacement? {
    guard selection.length > 0, permitsNativeEdit(selection, in: storage),
      NSMaxRange(selection) <= RichDocument.logicalLength(of: storage) else { return nil }
    let text = storage.mutableString
    let end = NSMaxRange(selection)
    var start = text.paragraphRange(for: NSRange(location: selection.location, length: 0)).location
    if start < selection.location { start = NSMaxRange(text.paragraphRange(for: NSRange(location: start, length: 0))) }
    guard start < end else { return nil }
    var cursor = start
    while cursor < end, at(cursor, in: storage) == nil {
      cursor = NSMaxRange(text.paragraphRange(for: NSRange(location: cursor, length: 0)))
    }
    guard cursor < end, projection.supportsEditing else { return nil }
    let source = projection.publication(in: storage)
    guard let typed = source.typed else { return nil }
    let draft = projection.session.draftForNativeInput()
    let rows = source.nativeBlocks.blocks
    var offset = 0
    var consumed: [String] = []
    var anchor: String?
    var removed: [String] = []
    for row in rows {
      defer { offset += row.text.utf16.count }
      if row.kind == .list, let item = at(offset, in: storage) {
        draft.markerLengths[row.id + ":p"] = item.preamble.length
        if offset >= start, offset < end { consumed.append(row.id) }
      }
      // Retain the left paragraph for a join, or the following paragraph
      // for a whole-row deletion. The survivor anchors the inverse on undo.
      if offset <= selection.location { anchor = row.id }
      if offset > selection.location, offset <= end { removed.append(row.id) }
    }
    guard !consumed.isEmpty, (try? draft.install(typed.dictionary())) != nil else { return nil }
    var parents = Set<String>()
    var updates: [(NSRange, String)] = []
    for id in consumed {
      guard let parent = draft.projection.node(forID: id)?.parentID else { return nil }
      guard parents.insert(parent).inserted else { continue }
      guard let changes = siblingUpdates(selection, itemID: id, delta: -1, removingItems: true,
        storage: storage, draft: draft) else { return nil }
      updates += changes
    }
    updates.sort { $0.0.location < $1.0.location }
    let splice = splice(selection, insert: "", updates: updates, storage: storage)
    let successor = at(end, in: storage)
    var caret = selection.location
    if let successor, successor.preamble.location == end {
      caret += successor.preamble.length
      if let first = updates.first, first.0 == successor.marker {
        caret += first.1.utf16.count - first.0.length
      }
    }
    var patch = EditorReplacement(splice.range, splice.content, selection: NSRange(location: caret, length: 0))
    if let anchor, let last = removed.last {
      patch.identityChange = .replace(removed: [anchor] + removed, inserted: [start == selection.location ? last : anchor])
    }
    return patch.valid(in: storage) ? patch : nil
  }

  @MainActor static func returnKey(in storage: NSTextStorage, selection: NSRange,
    projection: EditorProjection) -> EditorReplacement? {
    guard selection.length >= 0, selection.location <= storage.length - selection.length,
      let item = at(selection.location, in: storage), selection.location >= item.contentStart,
      at(NSMaxRange(selection), in: storage)?.contentStart == item.contentStart else { return nil }
    let text = storage.mutableString
    if selection.length == 0 && isEmptyItem(at: selection.location, in: storage) {
      return backspace(in: storage, selection: selection, projection: projection)
    }
    do {
      let (id, session) = try projection.prepareListCommand(in: storage, at: item.preamble.location, converting: false)
      let offset = selection.location - item.contentStart
      let next = UUID().uuidString
      let before = SemanticTextPoint(nodeID: id + ":p", utf16Offset: offset)
      let head = SemanticTextPoint(nodeID: before.nodeID, utf16Offset: offset + selection.length)
      let after = SemanticTextPoint(nodeID: next + ":p", utf16Offset: 0)
      let indent = text.substring(with: NSRange(location: item.preamble.location,
        length: item.marker.location - item.preamble.location))
      let marker: String
      switch text.character(at: item.marker.location) {
      case 0x2610, 0x2611: marker = "☐ "
      case 0x2022: marker = "• "
      default:
        guard let number = Int(text.substring(with: item.marker).dropLast(2)), number < 999_999_999 else { return nil }
        marker = String(format: "%0*d. ", Int32(item.marker.length - 2), Int32(number + 1))
      }
      let preamble = indent + marker
      guard var patch = siblingPatch(selection, insert: "\n" + preamble, itemID: id, delta: 1,
        storage: storage, draft: session), patch.valid(in: storage) else { return nil }
      patch.identityChange = .split(original: id, inserted: next)
      session.markerLengths[after.nodeID] = preamble.utf16.count
      var steps: [[String: Any]] = []
      if selection.length > 0 {
        steps.append(["step": "replaceText", "node_id": before.nodeID, "start": offset,
          "removed_len": selection.length, "text": ""])
      }
      steps.append(["step": "splitListItem", "item_id": id, "offset": offset,
         "new_item_id": next, "new_content_id": after.nodeID])
      try session.dispatchStructural(steps: steps, origin: "nativeTyping",
        selectionBefore: EditorSession.textSelection(anchor: before, head: head),
        selectionAfter: EditorSession.textSelection(anchor: after, head: after))
      try projection.session.publishNativeInput(session)
      return patch
    } catch { return nil }
  }

  @MainActor static func joinForward(in storage: NSTextStorage, selection: NSRange,
    projection: EditorProjection) -> EditorReplacement? {
    let pos = selection.location
    guard selection.length == 0, pos >= 0, pos < storage.length, storage.mutableString.character(at: pos) == 10,
      let left = at(pos, in: storage), let right = at(pos + 1, in: storage) else { return nil }
    do {
      let (id, draft) = try projection.prepareListCommand(in: storage, at: left.preamble.location, converting: false)
      guard let parent = draft.projection.node(forID: id)?.parentID,
        let leaf = draft.projection.deepestNode(atNativeOffset: right.contentStart), let next = leaf.parentID,
        leaf.contentRange.location == right.contentStart, next != id,
        draft.projection.node(forID: next)?.parentID == parent,
        draft.projection.children(of: next).count == 1,
        var patch = siblingPatch(NSRange(location: pos, length: right.contentStart - pos),
          insert: "", itemID: id, delta: -1, storage: storage, draft: draft),
        patch.valid(in: storage) else { return nil }
      let caret = SemanticTextPoint(nodeID: id + ":p", utf16Offset: pos - left.contentStart)
      let bookmark = EditorSession.textSelection(anchor: caret, head: caret)
      try draft.dispatchStructural(steps: [
        ["step": "joinNodes", "surviving_id": caret.nodeID, "removed_id": leaf.nodeID],
        ["step": "deleteNode", "node_id": next]
      ], selectionBefore: bookmark, selectionAfter: bookmark)
      patch.identityChange = .join(original: id, removed: next)
      draft.markerLengths[leaf.nodeID] = nil
      try projection.session.publishNativeInput(draft)
      return patch
    } catch { return nil }
  }

  @MainActor static func backspace(in storage: NSTextStorage, selection: NSRange,
    projection: EditorProjection) -> EditorReplacement? {
    guard selection.length == 0, let item = at(selection.location, in: storage),
      selection.location == item.contentStart else { return nil }
    do {
      let (id, session) = try projection.prepareListCommand(in: storage, at: item.preamble.location, converting: false)
      guard let parent = session.projection.node(forID: id)?.parentID else { return nil }
      // Leading whitespace alone does not create a parent list item.
      if session.projection.node(forID: parent)?.parentID != nil {
        let line = storage.mutableString.paragraphRange(for: selection)
        let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: line))
        guard let caret = applyPrefixes("outdent", to: part, caret: item.preamble.length),
          projection.commitListCommand("outdent", in: storage, at: line.location, selection: selection, projected: part)
        else { return nil }
        return EditorReplacement(line, part, selection: NSRange(location: line.location + caret, length: 0))
      }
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
