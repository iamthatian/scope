import Foundation

/// Native input already mutated storage. Commands own only their local inverse.
/// A projection changes the generation without creating a local publication.
struct EditorTransaction {
  enum Owner { case native, command, undo, redo }
  let generation: UInt64
  let owner: Owner
  let before: NSRange
  let after: NSRange
  let changed: NSRange?
}

struct EditorTransactions {
  private(set) var generation: UInt64 = 0
  private var pending: (selection: NSRange, owner: EditorTransaction.Owner)?
  private(set) var last: EditorTransaction?

  // Both native managers send multiple changes while replaying a group.
  // Publish the group once, with the selection from before the first step.
  struct Replay {
    let selection: NSRange
    let owner: EditorTransaction.Owner
    let serial: UInt64
    var changed = false
  }
  private(set) var replay: Replay?

  mutating func startReplay(_ notification: Notification, history: UndoManager?,
    selection: NSRange, serial: UInt64 = 0) {
    guard let manager = notification.object as? UndoManager, manager === history else { return }
    replay = Replay(selection: selection,
      owner: notification.name == .NSUndoManagerWillUndoChange ? .undo : .redo, serial: serial)
  }

  mutating func replayChanged() { replay?.changed = true }

  mutating func finishReplay(_ notification: Notification, history: UndoManager?,
    serial: UInt64 = 0) -> Replay? {
    guard let manager = notification.object as? UndoManager, manager === history,
      let state = replay else { return nil }
    replay = nil
    guard state.changed || state.serial != serial else { return nil }
    pending = (state.selection, state.owner)
    return state
  }

  mutating func begin(_ selection: NSRange, owner: EditorTransaction.Owner) {
    if pending == nil { pending = (selection, owner) }
  }

  mutating func reset() {
    generation &+= 1
    pending = nil
    replay = nil
    last = nil
  }

  /// Marked text keeps the original selection until the input method commits.
  mutating func commit(selection: NSRange, changed: NSRange?, history: UndoManager?) -> EditorTransaction {
    generation &+= 1
    let owner: EditorTransaction.Owner = history?.isUndoing == true ? .undo
      : history?.isRedoing == true ? .redo : pending?.owner ?? .native
    let transaction = EditorTransaction(
      generation: generation, owner: owner, before: pending?.selection ?? selection,
      after: selection, changed: changed)
    pending = nil
    last = transaction
    return transaction
  }
}

/// A semantic replacement stores only the affected fragment and the selection
/// to restore. Applying its inverse creates the redo through the same path.
struct EditorReplacement {
  let range: NSRange
  let content: NSAttributedString
  let selection: NSRange

  init(_ range: NSRange, _ content: NSAttributedString, select: Bool = false, selection: NSRange? = nil) {
    self.range = range
    self.content = content
    let map = EditorPositionMap(removed: range, insertedLength: content.length)
    self.selection = selection ?? (select ? map.inserted : NSRange(location: NSMaxRange(map.inserted), length: 0))
  }

  var inserted: NSRange { NSRange(location: range.location, length: content.length) }

  func valid(in storage: NSAttributedString) -> Bool {
    guard range.location >= 0, range.length >= 0, range.location <= storage.length - range.length,
      selection.location >= 0, selection.length >= 0 else { return false }
    return selection.location <= storage.length - range.length + content.length - selection.length
  }

  func inverse(in storage: NSAttributedString, restoring before: NSRange) -> EditorReplacement {
    EditorReplacement(inserted, storage.attributedSubstring(from: range), selection: before)
  }
}

extension EditorReplacement {
  /// Register the inverse before changing storage so the same operation
  /// supplies redo while the native history manager is replaying.
  @MainActor func apply<T: AnyObject>(
    to storage: NSMutableAttributedString, before: NSRange, history: UndoManager?,
    target: T, removedSnapshot: NSAttributedString? = nil, replay: @escaping @MainActor (T, EditorReplacement) -> Void
  ) {
    if let history, history.isUndoRegistrationEnabled {
      let undo = removedSnapshot.map { EditorReplacement(inserted, $0, selection: before) }
        ?? inverse(in: storage, restoring: before)
      history.registerUndo(withTarget: target) { replay($0, undo) }
    }
    storage.replaceCharacters(in: range, with: content)
  }
}

@MainActor enum EditorKeyboard {
  // Dividers may have several backing characters. Their visible unit is
  // one selectable block, just like the single glyph backing an image.
  static func atomicBlock(in storage: NSAttributedString, at index: Int, rich: Bool) -> NSRange? {
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    guard index >= 0, index < limit else { return nil }
    if let embed = storage.attribute(.attachment, at: index, effectiveRange: nil) as? HaruEmbedAttachment,
      embed.kindRaw != "entity" { return NSRange(location: index, length: 1) }
    let key = RichRun.key("rule")
    guard rich, storage.attribute(key, at: index, effectiveRange: nil) != nil else { return nil }
    let text = storage.string as NSString
    let rawLine = text.lineRange(for: NSRange(location: index, length: 0))
    let clampedLine = NSRange(location: rawLine.location, length: min(NSMaxRange(rawLine), limit) - rawLine.location)
    var range = NSRange()
    _ = storage.attribute(key, at: index, longestEffectiveRange: &range, in: clampedLine)
    if range.length > 0, text.character(at: NSMaxRange(range) - 1) == 10 { range.length -= 1 }
    return range.length > 0 ? range : nil
  }

  enum BlockDeletion { case select(NSRange), remove(EditorReplacement) }

  static func deleteBlock(in storage: NSAttributedString, selection: NSRange,
    backwards: Bool, rich: Bool = true) -> BlockDeletion? {
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    guard selection.location >= 0, selection.length >= 0,
      selection.location <= limit - selection.length else { return nil }
    let text = storage.string as NSString
    if selection.length > 0 {
      guard atomicBlock(in: storage, at: selection.location, rich: rich) == selection,
        storage.attribute(RichRun.key("rule"), at: selection.location, effectiveRange: nil) != nil else { return nil }
      var target = selection
      if NSMaxRange(target) < limit, text.character(at: NSMaxRange(target)) == 10 { target.length += 1 }
      return .remove(EditorReplacement(target, NSAttributedString(string: "")))
    }
    var index = selection.location
    if backwards {
      guard index > 0 else { return nil }
      index -= 1
      if text.character(at: index) == 10 { index -= 1 }
    } else if index < limit, text.character(at: index) == 10 {
      index += 1
    }
    return atomicBlock(in: storage, at: index, rich: rich).map(BlockDeletion.select)
  }

  // Exit before a native deletion can join the paragraph to a table or another block.
  static func unwrapQuote(in storage: NSAttributedString, selection: NSRange, onReturn: Bool) -> EditorReplacement? {
    guard selection.length == 0, selection.location < storage.length else { return nil }
    let text = storage.string as NSString
    let line = text.lineRange(for: selection)
    let key = RichRun.key("quote")
    guard line.location == selection.location,
      !onReturn || (line.length == 1 && text.character(at: line.location) == 10),
      storage.attribute(key, at: line.location, effectiveRange: nil) != nil,
      storage.attribute(RichRun.key("tableHeader"), at: line.location, effectiveRange: nil) == nil,
      storage.attribute(RichRun.key("tableRow"), at: line.location, effectiveRange: nil) == nil else { return nil }
    let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: line))
    part.removeAttribute(key, range: NSRange(location: 0, length: part.length))
    return EditorReplacement(line, part, selection: selection)
  }

  static func codeReturn(in storage: NSAttributedString, selection: NSRange,
    attributes: (String) -> [NSAttributedString.Key: Any]) -> EditorReplacement? {
    guard NSMaxRange(selection) <= storage.length,
      case .code(let language) = RichDocument.insertionContext(in: storage, at: selection.location)
    else { return nil }
    let text = storage.string as NSString
    let start = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
    let prefix = text.substring(with: NSRange(location: start, length: selection.location - start))
    if selection.length == 0, ["```", "~~~"].contains(prefix) { return nil }
    let indent = prefix.prefix { $0 == " " || $0 == "\t" }
    return EditorReplacement(selection, NSAttributedString(string: "\n" + indent, attributes: attributes(language)))
  }

  // A block mark can include its terminator or end just before it. Insert
  // a plain paragraph in front of the following content in either case.
  static func exitBlock(in storage: NSAttributedString, block: NSRange,
    rendering preview: NSAttributedString? = nil, newParagraph: Bool = true) -> EditorReplacement {
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    let text = storage.string as NSString
    let end = min(NSMaxRange(block), limit)
    let terminated = end > block.location && text.character(at: end - 1) == 10
    let outsideBreak = !terminated && end < limit && text.character(at: end) == 10
    let after = end + (outsideBreak ? 1 : 0)
    let target = preview == nil ? NSRange(location: after, length: 0)
      : NSRange(location: block.location, length: after - block.location)
    let part = NSMutableAttributedString(attributedString: preview ?? NSAttributedString(string: ""))
    if preview != nil || (!terminated && !outsideBreak) {
      part.append(NSAttributedString(string: "\n"))
    }
    let caret = NSRange(location: target.location + part.length, length: 0)
    let endsInCode = terminated && preview == nil &&
      storage.attribute(RichRun.key("fence"), at: end - 1, effectiveRange: nil) != nil
    if newParagraph && (after < limit || endsInCode) {
      part.append(NSAttributedString(string: "\n"))
    }
    return EditorReplacement(target, part, selection: caret)
  }

  static func exitCode(in storage: NSAttributedString, at location: Int,
    replace: (EditorReplacement) -> Void) -> Bool {
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    guard location <= limit else { return false }
    let start = (storage.string as NSString).lineRange(for: NSRange(location: min(location, max(0, limit - 1)), length: 0)).location
    guard start < limit, storage.attribute(RichRun.key("payload"), at: start, effectiveRange: nil) == nil else { return false }
    for kind in ["fence", "quote"] {
      var block = NSRange()
      if storage.attribute(RichRun.key(kind), at: start, longestEffectiveRange: &block,
        in: NSRange(location: 0, length: limit)) != nil {
        replace(exitBlock(in: storage, block: block))
        return true
      }
    }
    return false
  }

  static func tab(in storage: NSAttributedString, selection: NSRange, backwards: Bool,
    acceptSuggestion: () -> Bool) -> EditorReplacement? {
    guard NSMaxRange(selection) <= storage.length else { return nil }
    let text = storage.string as NSString
    let context = RichDocument.insertionContext(in: storage, at: selection.location)
    let list: Bool
    switch context {
    case .body, .heading, .quote:
      if !backwards { _ = acceptSuggestion() }
      return nil
    case .list:
      if !backwards, acceptSuggestion() { return nil }
      list = true
    case .code(let language):
      // Code, Mermaid and LaTeX own Tab independently of the suggestion menu.
      if !backwards, selection.length == 0 {
        return EditorReplacement(selection, NSAttributedString(string: "\t",
          attributes: [RichRun.key("fence"): language]))
      }
      list = false
    }
    let range = text.lineRange(for: selection)
    let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
    var cursor = NSMaxRange(range)
    var caret = selection.location
    while cursor > range.location {
      let start = text.lineRange(for: NSRange(location: cursor - 1, length: 0)).location
      // Reject a mixed selection before committing any indentation outside the block.
      switch (context, RichDocument.insertionContext(in: storage, at: start)) {
      case (.list, .list): break
      case (.code(let language), .code(let other)) where language == other: break
      default: return nil
      }
      let local = start - range.location
      if backwards {
        var count = 0
        if text.character(at: start) == 9 { count = 1 }
        else {
          while count < (list ? 2 : 4), start + count < cursor, text.character(at: start + count) == 32 { count += 1 }
        }
        part.deleteCharacters(in: NSRange(location: local, length: count))
        caret -= min(count, max(0, caret - start))
      } else {
        let prefix = list ? "  " : "\t"
        part.replaceCharacters(in: NSRange(location: local, length: 0), with: prefix)
        if start <= caret { caret += prefix.utf16.count }
      }
      cursor = start
    }
    guard part.length != range.length else { return nil }
    return EditorReplacement(range, part, select: selection.length > 0,
      selection: selection.length == 0 ? NSRange(location: caret, length: 0) : nil)
  }
}
