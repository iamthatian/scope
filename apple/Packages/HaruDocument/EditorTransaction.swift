import Foundation

enum EditOrigin: String, Codable, Equatable, Sendable {
  case userKeyboard
  case userToolbar
  case userMenu
  case userDrag
  case inputRule
  case slashCommand
  case paste
  case cut
  case findReplace
  case ai
  case undo
  case redo
  case remoteSync
  case system
}

enum EditIntent: String, Codable, Equatable, Sendable {
  case typing
  case deleteBackward
  case deleteForward
  case replaceSelection
  case composition
  case formatting
  case inputRule
  case slashCommand
  case paste
  case cut
  case moveBlock
  case resizeAttachment
  case editTable
  case structural
  case replaceAll
  case external
}

enum HistoryPolicy: String, Codable, Equatable, Sendable {
  case coalesce
  case isolate
  case appendToCurrent
  case exclude
}

enum SelectionAffinity: String, Codable, Equatable, Sendable {
  case upstream
  case downstream
}

struct DocumentPosition: Codable, Equatable, Sendable {
  let offset: Int
  let blockID: String?

  init(offset: Int, blockID: String? = nil) {
    self.offset = max(0, offset)
    self.blockID = blockID
  }
}

enum SelectionBookmark: Codable, Equatable, Sendable {
  case text(anchor: DocumentPosition, head: DocumentPosition, affinity: SelectionAffinity = .downstream)
  case block(id: UUID, range: NSRange)
  case tableCell(tableID: UUID, row: Int, column: Int, textRange: NSRange?)
  case document

  init(range: NSRange, affinity: SelectionAffinity = .downstream, blockID: String? = nil) {
    let start = max(0, range.location)
    let end = start + max(0, range.length)
    self = .text(
      anchor: DocumentPosition(offset: start, blockID: blockID),
      head: DocumentPosition(offset: end, blockID: blockID),
      affinity: affinity
    )
  }

  var nsRange: NSRange? {
    switch self {
    case .text(let anchor, let head, _):
      let start = min(anchor.offset, head.offset)
      let end = max(anchor.offset, head.offset)
      return NSRange(location: start, length: end - start)
    case .block(_, let range):
      return range
    case .tableCell(_, _, _, let textRange):
      return textRange
    case .document:
      return nil
    }
  }

  var isCollapsed: Bool {
    switch self {
    case .text(let anchor, let head, _):
      return anchor.offset == head.offset
    case .block(_, let range):
      return range.length == 0
    case .tableCell(_, _, _, let textRange):
      return (textRange?.length ?? 0) == 0
    case .document:
      return false
    }
  }

  func clamped(to length: Int) -> SelectionBookmark {
    let limit = max(0, length)
    switch self {
    case .text(let anchor, let head, let affinity):
      return .text(
        anchor: DocumentPosition(offset: min(max(0, anchor.offset), limit), blockID: anchor.blockID),
        head: DocumentPosition(offset: min(max(0, head.offset), limit), blockID: head.blockID),
        affinity: affinity
      )
    case .block(let id, let range):
      let loc = min(max(0, range.location), limit)
      let len = min(max(0, range.length), limit - loc)
      return .block(id: id, range: NSRange(location: loc, length: len))
    case .tableCell, .document:
      return self
    }
  }
}

/// Semantic transaction representing one committed editor change.
/// Owns its intent, origin, history policy, and before/after selection bookmarks.
struct EditorTransaction {
  enum Owner { case native, command, undo, redo }
  let id: UUID
  let documentID: UUID
  let generation: UInt64
  let owner: Owner
  let origin: EditOrigin
  let intent: EditIntent
  let timestamp: ContinuousClock.Instant
  let before: NSRange
  let after: NSRange
  let selectionBefore: SelectionBookmark
  let selectionAfter: SelectionBookmark
  let changed: NSRange?
  let historyPolicy: HistoryPolicy

  init(
    id: UUID = UUID(),
    documentID: UUID = UUID(),
    generation: UInt64,
    owner: Owner,
    origin: EditOrigin = .userKeyboard,
    intent: EditIntent = .typing,
    timestamp: ContinuousClock.Instant = ContinuousClock.now,
    before: NSRange,
    after: NSRange,
    selectionBefore: SelectionBookmark? = nil,
    selectionAfter: SelectionBookmark? = nil,
    changed: NSRange?,
    historyPolicy: HistoryPolicy = .coalesce
  ) {
    self.id = id
    self.documentID = documentID
    self.generation = generation
    self.owner = owner
    self.origin = origin
    self.intent = intent
    self.timestamp = timestamp
    self.before = before
    self.after = after
    self.selectionBefore = selectionBefore ?? SelectionBookmark(range: before)
    self.selectionAfter = selectionAfter ?? SelectionBookmark(range: after)
    self.changed = changed
    self.historyPolicy = historyPolicy
  }
}

struct EditorTransactions {
  private(set) var generation: UInt64 = 0

  // Backspace restores the complete typed shortcut. Undo still replays the
  // actual conversion, whose input did not yet contain the final delimiter.
  private var inlineReversal: EditorReplacement?

  mutating func rememberInlineRule(_ reversal: EditorReplacement, after previous: UInt64) {
    guard generation == previous &+ 1, last?.after == NSRange(location: NSMaxRange(reversal.range), length: 0)
    else { return }
    inlineReversal = reversal
  }

  mutating func selectionChanged(to selection: NSRange?) {
    if inlineReversal != nil, selection != last?.after { inlineReversal = nil }
  }

  mutating func takeInlineReversal(at selection: NSRange) -> EditorReplacement? {
    defer { inlineReversal = nil }
    return last?.after == selection ? inlineReversal : nil
  }

  private var pending: (
    selection: NSRange,
    owner: EditorTransaction.Owner,
    origin: EditOrigin,
    intent: EditIntent,
    policy: HistoryPolicy
  )?
  private(set) var last: EditorTransaction?
  var documentID: UUID = UUID()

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

  mutating func startSemanticReplay(owner: EditorTransaction.Owner, selection: NSRange, serial: UInt64 = 0) {
    replay = Replay(selection: selection, owner: owner, serial: serial)
  }

  mutating func replayChanged() { replay?.changed = true }

  mutating func finishReplay(_ notification: Notification, history: UndoManager?,
    serial: UInt64 = 0) -> Replay? {
    guard let manager = notification.object as? UndoManager, manager === history,
      let state = replay else { return nil }
    replay = nil
    guard state.changed || state.serial != serial else { return nil }
    pending = (
      state.selection,
      state.owner,
      state.owner == .undo ? .undo : .redo,
      .structural,
      .exclude
    )
    return state
  }

  mutating func finishSemanticReplay(serial: UInt64 = 0) -> Replay? {
    guard let state = replay else { return nil }
    replay = nil
    guard state.changed || state.serial != serial else { return nil }
    pending = (
      state.selection,
      state.owner,
      state.owner == .undo ? .undo : .redo,
      .structural,
      .exclude
    )
    return state
  }

  mutating func begin(
    _ selection: NSRange,
    owner: EditorTransaction.Owner,
    origin: EditOrigin = .userKeyboard,
    intent: EditIntent = .typing,
    policy: HistoryPolicy = .coalesce
  ) {
    if pending == nil {
      pending = (selection, owner, origin, intent, policy)
    }
  }

  mutating func reset(documentID: UUID? = nil) {
    inlineReversal = nil
    generation &+= 1
    if let documentID { self.documentID = documentID }
    pending = nil
    replay = nil
    last = nil
  }

  /// Marked text keeps the original selection until the input method commits.
  mutating func commit(selection: NSRange, changed: NSRange?, history: UndoManager?) -> EditorTransaction {
    inlineReversal = nil
    generation &+= 1
    let owner: EditorTransaction.Owner = history?.isUndoing == true ? .undo
      : history?.isRedoing == true ? .redo : pending?.owner ?? .native
    let origin: EditOrigin = owner == .undo ? .undo : owner == .redo ? .redo : (pending?.origin ?? .userKeyboard)
    let intent: EditIntent = pending?.intent ?? (owner == .native ? .typing : .structural)
    let policy: HistoryPolicy = (owner == .undo || owner == .redo) ? .exclude : (pending?.policy ?? .coalesce)
    let before = pending?.selection ?? selection
    let transaction = EditorTransaction(
      documentID: documentID,
      generation: generation,
      owner: owner,
      origin: origin,
      intent: intent,
      before: before,
      after: selection,
      changed: changed,
      historyPolicy: policy
    )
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
  var identityChange: SemanticBlocks.IdentityChange?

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
  /// Tab only leaves a text editor at an unambiguous edge. This keeps a caret
  /// in the middle of prose, and any active selection, from unexpectedly
  /// handing focus to another control.
  static func shouldTraverseFocus(in storage: NSAttributedString, selection: NSRange,
    backwards: Bool) -> Bool {
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    guard selection.location >= 0, selection.length == 0,
      selection.location <= limit else { return false }
    if limit == 0 { return true }
    if backwards {
      return selection.location == 0
        || ListProjection.at(selection.location, in: storage).map {
          $0.preamble.location == 0 && $0.contentStart == selection.location
        } == true
    }
    return selection.location == limit
  }

  static func isSlashTriggerBoundary(in text: NSString, at location: Int) -> Bool {
    guard location > 0 else { return true }
    guard location <= text.length else { return false }
    let scalar = UnicodeScalar(text.character(at: location - 1))
    return scalar.map(CharacterSet.whitespacesAndNewlines.contains) ?? false
  }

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

  enum CodeReturnAction {
    case replace(EditorReplacement)
    case exitSource(block: NSRange, language: String, trimmedSource: String)
  }

  /// Marks whitespace inserted automatically by source-block auto-indent so
  /// triple-Return exit only discards editor-generated indentation and never
  /// destroys deliberate user-typed whitespace.
  static let autoIndentAttribute = NSAttributedString.Key("haru.autoIndent")

  /// Outcome of routing a structural keyboard command through the shared semantic router.
  enum CommandOutcome: Equatable {
    case handled
    case nativeFallback
    case rejected
  }

  private static func isDisposableBlankSourceLine(
    _ range: NSRange,
    in storage: NSAttributedString,
    text: NSString
  ) -> Bool {
    guard range.length > 0 else { return true }
    let endsNL = text.character(at: NSMaxRange(range) - 1) == 10
    let contentLen = endsNL ? range.length - 1 : range.length
    if contentLen == 0 { return true }
    for idx in range.location..<(range.location + contentLen) {
      let ch = text.character(at: idx)
      guard ch == 32 || ch == 9 else { return false }
      guard storage.attribute(autoIndentAttribute, at: idx, effectiveRange: nil) as? Bool == true else {
        return false
      }
    }
    return true
  }

  /// Handles `Return` (and `Shift-Return` with `allowExit: false`) inside a fenced
  /// code, Mermaid, or LaTeX source block using `BlockSchema.ReturnPolicy.source`.
  ///
  /// - First and second Returns at the end of content stay inside the block.
  /// - Third Return (when `exitAfterTrailingBreaks` trailing blank lines already exist)
  ///   atomically removes the trailing blank lines and exits into one prose paragraph.
  /// - Preserves interior blank lines, deliberate user whitespace, and an initially empty card.
  /// - For `mermaid-source` / `latex-source`, exiting signals `.exitSource` with the
  ///   exact block range, language, and trimmed source so the host renders preview without
  ///   re-resolving block boundaries.
  /// - `allowExit == false` (Shift-Return) always inserts a newline inside the block.
  static func codeReturnAction(
    in storage: NSAttributedString,
    selection: NSRange,
    allowExit: Bool = true,
    attributes: (String) -> [NSAttributedString.Key: Any],
    bodyAttributes: [NSAttributedString.Key: Any] = [:]
  ) -> CodeReturnAction? {
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    guard selection.location >= 0, selection.length >= 0, NSMaxRange(selection) <= limit,
      case .code(let language) = RichDocument.insertionContext(in: storage, at: selection.location)
    else { return nil }
    let text = (storage as? NSMutableAttributedString)?.mutableString ?? (storage.string as NSString)

    let requiredTrailingBreaks: Int
    if case .source(let count) = BlockSchema.spec(for: .code).returnPolicy {
      requiredTrailingBreaks = count
    } else {
      requiredTrailingBreaks = 0
    }

    if allowExit, requiredTrailingBreaks > 0, selection.length == 0, limit > 0 {
      let probe = selection.location < limit ? selection.location : limit - 1
      if let block = BlockDropResolver.cardRange(at: probe, in: storage, logicalLength: limit) {
        let isSourcePreview = language == "mermaid-source" || language == "latex-source"
        let blockEnd = NSMaxRange(block)
        let blockEndsWithNL = blockEnd > block.location && text.character(at: blockEnd - 1) == 10

        // Partition `block` into logical line ranges (plus a virtual trailing empty
        // line at EOF when the block ends with `\n` at `limit`).
        var lines: [NSRange] = []
        var cursor = block.location
        while cursor < blockEnd {
          let raw = text.lineRange(for: NSRange(location: cursor, length: 0))
          let end = min(NSMaxRange(raw), blockEnd)
          lines.append(NSRange(location: raw.location, length: max(0, end - raw.location)))
          guard end > cursor else { break }
          cursor = end
        }
        let hasVirtualEOFLine = blockEnd == limit && blockEndsWithNL
        if hasVirtualEOFLine {
          lines.append(NSRange(location: limit, length: 0))
        }

        if let lastLine = lines.last {
          let caretOnFinalLine: Bool
          if hasVirtualEOFLine {
            caretOnFinalLine = selection.location == limit
          } else {
            caretOnFinalLine = selection.location >= lastLine.location && selection.location <= NSMaxRange(lastLine)
          }

          if caretOnFinalLine {
            // Count consecutive disposable blank lines from the end of the block.
            var trailingBlanks = 0
            for line in lines.reversed() {
              if isDisposableBlankSourceLine(line, in: storage, text: text) {
                trailingBlanks += 1
              } else {
                break
              }
            }
            // Exit when we have at least `requiredTrailingBreaks` trailing blank lines
            // AND at least one line remains before them (preserving an initially empty card
            // as 1 row when exiting after 3 Returns).
            if trailingBlanks >= requiredTrailingBreaks && lines.count > requiredTrailingBreaks {
              let firstRemovedLine = lines[lines.count - requiredTrailingBreaks]
              let keptEnd = firstRemovedLine.location
              // `keptEnd` is immediately after the `\n` terminating the last kept line.
              let precedingNL = keptEnd > block.location && text.character(at: keptEnd - 1) == 10
                ? keptEnd - 1
                : keptEnd

              if isSourcePreview {
                let sourceLen = max(0, precedingNL - block.location)
                let source = sourceLen > 0
                  ? text.substring(with: NSRange(location: block.location, length: sourceLen))
                  : ""
                return .exitSource(block: block, language: language, trimmedSource: source)
              }

              let replaceRange = NSRange(location: precedingNL, length: blockEnd - precedingNL)
              if blockEnd < limit {
                // Mid-document: plain separator `\n` + blank body line `\n`, caret on blank body line.
                let out = NSAttributedString(string: "\n\n", attributes: bodyAttributes)
                return .replace(EditorReplacement(
                  replaceRange,
                  out,
                  selection: NSRange(location: precedingNL + 1, length: 0)
                ))
              } else {
                // EOF: plain separator `\n`, caret on trailing prose paragraph.
                let out = NSAttributedString(string: "\n", attributes: bodyAttributes)
                return .replace(EditorReplacement(
                  replaceRange,
                  out,
                  selection: NSRange(location: precedingNL + 1, length: 0)
                ))
              }
            }
          }
        }
      }
    }

    let lineAnchor = min(selection.location, max(0, limit - 1))
    let start: Int
    if selection.location == limit && limit > 0 && text.character(at: limit - 1) == 10 {
      start = limit
    } else if limit > 0 {
      start = text.lineRange(for: NSRange(location: lineAnchor, length: 0)).location
    } else {
      start = 0
    }
    let prefix = text.substring(with: NSRange(location: start, length: selection.location - start))
    if selection.length == 0, ["```", "~~~"].contains(prefix) { return nil }
    let indent = String(prefix.prefix { $0 == " " || $0 == "\t" })
    // Keep semantic block identity on new lines inside the same fenced block.
    var lineAttributes = attributes(language)
    lineAttributes.removeValue(forKey: autoIndentAttribute)
    if limit > 0 {
      let probe = min(max(0, selection.location), limit - 1)
      if let blockId = storage.attribute(RichRun.key("blockId"), at: probe, effectiveRange: nil) as? String {
        lineAttributes[RichRun.key("blockId")] = blockId
      }
    }

    // If the current line only contains editor-generated auto-indent, clear that
    // auto-indent before inserting the next newline so blank lines stay clean while
    // preserving auto-indent on the newly created line.
    var targetRange = selection
    if selection.length == 0 && !prefix.isEmpty {
      let prefixRange = NSRange(location: start, length: selection.location - start)
      if isDisposableBlankSourceLine(prefixRange, in: storage, text: text) {
        targetRange = prefixRange
      }
    }

    let insertion = NSMutableAttributedString(string: "\n", attributes: lineAttributes)
    if !indent.isEmpty {
      var indentAttrs = lineAttributes
      indentAttrs[autoIndentAttribute] = true
      insertion.append(NSAttributedString(string: indent, attributes: indentAttrs))
    }
    return .replace(EditorReplacement(targetRange, insertion))
  }

  // A block mark can include its terminator or end just before it. Insert
  // a plain paragraph in front of the following content in either case.
  static func exitBlock(in storage: NSAttributedString, block: NSRange,
    rendering preview: NSAttributedString? = nil, newParagraph: Bool = true,
    bodyAttributes: [NSAttributedString.Key: Any] = [:]) -> EditorReplacement {
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    let text = storage.string as NSString
    let end = min(NSMaxRange(block), limit)
    let terminated = end > block.location && text.character(at: end - 1) == 10
    let outsideBreak = !terminated && end < limit && text.character(at: end) == 10
    let after = end + (outsideBreak ? 1 : 0)
    let endsInCode = terminated && preview == nil &&
      storage.attribute(RichRun.key("fence"), at: end - 1, effectiveRange: nil) != nil
    // At EOF of a code block whose trailing `\n` carries `fence`, strip `fence`
    // from that terminator so the caret lands in clean body prose without creating
    // a phantom blank line inside the code card.
    if preview == nil && newParagraph && after == limit && endsInCode {
      return EditorReplacement(
        NSRange(location: end - 1, length: 1),
        NSAttributedString(string: "\n", attributes: bodyAttributes),
        selection: NSRange(location: end, length: 0)
      )
    }
    let target = preview == nil ? NSRange(location: after, length: 0)
      : NSRange(location: block.location, length: after - block.location)
    let part = NSMutableAttributedString(attributedString: preview ?? NSAttributedString(string: ""))
    if preview != nil || (!terminated && !outsideBreak) {
      part.append(NSAttributedString(string: "\n", attributes: bodyAttributes))
    }
    let caret = NSRange(location: target.location + part.length, length: 0)
    if newParagraph && (after < limit || endsInCode) {
      part.append(NSAttributedString(string: "\n", attributes: bodyAttributes))
    }
    return EditorReplacement(target, part, selection: caret)
  }

  static func exitCode(in storage: NSAttributedString, at location: Int,
    replace: (EditorReplacement) -> Void) -> Bool {
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    guard location <= limit else { return false }
    let start = (storage.string as NSString).lineRange(for: NSRange(location: min(location, max(0, limit - 1)), length: 0)).location
    guard start < limit, storage.attribute(RichRun.key("payload"), at: start, effectiveRange: nil) == nil else { return false }
    guard let block = BlockDropResolver.cardRange(at: start, in: storage, logicalLength: limit) else { return false }
    replace(exitBlock(in: storage, block: block))
    return true
  }

  static func tab(in storage: NSAttributedString, selection: NSRange, backwards: Bool,
    projection: EditorProjection? = nil, acceptSuggestion: () -> Bool) -> EditorReplacement? {
    guard NSMaxRange(selection) <= storage.length else { return nil }
    let text = storage.string as NSString
    let context = RichDocument.insertionContext(in: storage, at: selection.location)
    switch context {
    case .body, .heading, .quote:
      if !backwards { _ = acceptSuggestion() }
      return nil
    case .list:
      if !backwards, acceptSuggestion() { return nil }
      // A rich list prefix is a native projection of the shared V3 document.
      // Without its session projection we cannot commit a semantic transaction,
      // so do not let the native prefix patch become an independent edit path.
      guard let projection else { return nil }
      // U+2028 wraps within a list item and owns no additional marker.
      let range = text.paragraphRange(for: selection)
      let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
      let localSelection = NSRange(location: selection.location - range.location, length: selection.length)
      let mappedSelection = selection.length == 0 ? nil
        : ListProjection.selectionAfterPrefixes(localSelection,
          command: backwards ? "outdent" : "indent", in: part.string)
      if selection.length > 0 && mappedSelection == nil { return nil }
      guard let mapped = ListProjection.applyPrefixes(backwards ? "outdent" : "indent", to: part,
        caret: selection.location - range.location), part.length != range.length,
        projection.commitListCommand(backwards ? "outdent" : "indent", in: storage, at: range.location,
          selection: selection, projected: part) else { return nil }
      let after = mappedSelection ?? NSRange(location: mapped, length: 0)
      return EditorReplacement(range, part,
        selection: NSRange(location: range.location + after.location, length: after.length))
    case .code(let language):
      // Code, Mermaid and LaTeX own Tab independently of the suggestion menu.
      if !backwards, selection.length == 0 {
        var lineAttributes: [NSAttributedString.Key: Any] = [RichRun.key("fence"): language]
        if storage.length > 0 {
          let probe = min(max(0, selection.location), storage.length - 1)
          if let blockId = storage.attribute(RichRun.key("blockId"), at: probe, effectiveRange: nil) as? String {
            lineAttributes[RichRun.key("blockId")] = blockId
          }
        }
        return EditorReplacement(selection, NSAttributedString(string: "\t", attributes: lineAttributes))
      }
    }
    let range = text.lineRange(for: selection)
    let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
    var cursor = NSMaxRange(range)
    var caret = selection.location
    while cursor > range.location {
      let start = text.lineRange(for: NSRange(location: cursor - 1, length: 0)).location
      // Reject a mixed selection before committing any indentation outside the block.
      switch (context, RichDocument.insertionContext(in: storage, at: start)) {
      case (.code(let language), .code(let other)) where language == other: break
      default: return nil
      }
      let local = start - range.location
      if backwards {
        var count = 0
        if text.character(at: start) == 9 { count = 1 }
        else {
          while count < 4, start + count < cursor, text.character(at: start + count) == 32 { count += 1 }
        }
        part.deleteCharacters(in: NSRange(location: local, length: count))
        caret -= min(count, max(0, caret - start))
      } else {
        let prefix = "\t"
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
