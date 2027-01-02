import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

/// View-only trailing-break sentinel for TextKit 2.
///
/// TextKit 2 folds a trailing empty line (after a terminal `\n`) into the preceding
/// paragraph's `NSTextLayoutFragment` as an `extraLineFragment`, dropping inter-block
/// spacing until the first character is typed. Placing a tagged zero-width space
/// (`\u{200B}` + `.haruTrailingBreak`) exclusively in the view's `NSTextStorage`
/// mirrors ProseMirror's `<br class="ProseMirror-trailingBreak">`: every trailing
/// empty block is a real `NSTextLayoutFragment` with identical geometry (0.00 pt shift)
/// while remaining completely invisible to `SemanticBlocks` v2, Loro, SQLite,
/// clipboard exports, search, undo history, and IME composition.
@MainActor enum HaruBlockSentinel {
  static let attributeKey = NSAttributedString.Key("HaruTrailingBreak")
  static let character: unichar = 0x200B
  static let string = "\u{200B}"

  /// O(1) check for whether `storage` currently ends with our view-only sentinel.
  static func hasSentinel(in storage: NSAttributedString) -> Bool {
    let len = storage.length
    guard len >= 2 else { return false }
    let str = (storage as? NSTextStorage)?.mutableString ?? (storage.string as NSString)
    guard str.character(at: len - 1) == character else { return false }
    return storage.attribute(attributeKey, at: len - 1, effectiveRange: nil) != nil
  }

  /// The logical UTF-16 length of the document, excluding any view-only trailing sentinel.
  static func logicalLength(of storage: NSAttributedString) -> Int {
    storage.length - (hasSentinel(in: storage) ? 1 : 0)
  }

  /// Extracts the logical document string (never containing the view-only sentinel).
  static func logicalString(of storage: NSTextStorage) -> String {
    let len = logicalLength(of: storage)
    guard len > 0 else { return "" }
    if len >= 32_768 {
      return withUnsafeTemporaryAllocation(of: unichar.self, capacity: len) { buffer in
        storage.mutableString.getCharacters(buffer.baseAddress!, range: NSRange(location: 0, length: len))
        return String(decoding: buffer, as: UTF16.self)
      }
    }
    var value = len == storage.length
      ? storage.string
      : storage.mutableString.substring(with: NSRange(location: 0, length: len))
    value.makeContiguousUTF8()
    return value
  }

  /// Clamps a UTF-16 range so selection/caret never lands after or encompasses the sentinel.
  static func clampRange(_ range: NSRange, in storage: NSAttributedString) -> NSRange {
    let limit = logicalLength(of: storage)
    let loc = max(0, min(range.location, limit))
    let maxLen = max(0, limit - loc)
    let len = max(0, min(range.length, maxLen))
    return NSRange(location: loc, length: len)
  }

  /// Clamps an array of `NSValue`-wrapped `NSRange`s (for `NSTextView.setSelectedRanges`).
  static func clampRanges(_ ranges: [NSValue], in storage: NSAttributedString) -> [NSValue] {
    guard hasSentinel(in: storage) else { return ranges }
    let limit = logicalLength(of: storage)
    var changed = false
    let clamped: [NSValue] = ranges.map { value in
      let r = value.rangeValue
      if r.location <= limit && NSMaxRange(r) <= limit { return value }
      changed = true
      let loc = max(0, min(r.location, limit))
      let len = max(0, min(r.length, limit - loc))
      return NSValue(range: NSRange(location: loc, length: len))
    }
    return changed ? clamped : ranges
  }

  /// Strips any view-only trailing sentinel from a copied/exported attributed substring.
  static func strip(from attributed: NSAttributedString) -> NSAttributedString {
    guard attributed.length > 0 else { return attributed }
    var sentinelRanges: [NSRange] = []
    attributed.enumerateAttribute(
      attributeKey, in: NSRange(location: 0, length: attributed.length), options: .reverse
    ) { value, range, _ in
      if value != nil { sentinelRanges.append(range) }
    }
    guard !sentinelRanges.isEmpty else { return attributed }
    let mutable = NSMutableAttributedString(attributedString: attributed)
    for range in sentinelRanges {
      mutable.deleteCharacters(in: range)
    }
    return mutable
  }

  /// Removes any view-only trailing sentinel immediately (e.g., before IME `setMarkedText`
  /// or full document replacement) without recording an undo entry.
  /// Returns `true` if a sentinel was removed.
  @discardableResult
  static func removeIfPresent(in storage: NSTextStorage, undoManager: UndoManager?) -> Bool {
    guard hasSentinel(in: storage) else { return false }
    let target = NSRange(location: storage.length - 1, length: 1)
    let wasEnabled = undoManager?.isUndoRegistrationEnabled ?? false
    if wasEnabled { undoManager?.disableUndoRegistration() }
    defer { if wasEnabled { undoManager?.enableUndoRegistration() } }
    storage.beginEditing()
    storage.deleteCharacters(in: target)
    storage.endEditing()
    return true
  }

  /// Reconciles the view-only trailing sentinel so that a trailing empty block at EOF
  /// is always a real `NSTextLayoutFragment` with exact typography and `0.00 pt` shift.
  ///
  /// - Parameters:
  ///   - storage: The view's `NSTextStorage`.
  ///   - enabled: `true` for rich-editing non-source mode.
  ///   - hasMarkedText: `true` while an IME composition is active (sentinel is suppressed).
  ///   - typingAttributes: Attributes to paint onto the trailing empty block.
  ///   - undoManager: The view's undo manager (undo registration is suspended around sentinel edits).
  /// - Returns: `true` if characters were added or removed in `storage`.
  @discardableResult
  static func reconcile(
    in storage: NSTextStorage,
    enabled: Bool,
    hasMarkedText: Bool,
    typingAttributes: [NSAttributedString.Key: Any],
    undoManager: UndoManager?,
    updateAttributes: Bool = true
  ) -> Bool {
    let currentlyHas = hasSentinel(in: storage)
    let logicalLen = storage.length - (currentlyHas ? 1 : 0)
    let endsWithNewline = logicalLen > 0 && storage.mutableString.character(at: logicalLen - 1) == 10
    let shouldHave = enabled && !hasMarkedText && endsWithNewline

    // Fast path: sentinel presence is already correct and we don't need to repaint its attributes.
    if shouldHave == currentlyHas && (!shouldHave || !updateAttributes) {
      return false
    }

    // Build clean sentinel attributes (never carry .attachment, auto-indent, or stale payload).
    var attrs = typingAttributes
    attrs.removeValue(forKey: .attachment)
    attrs.removeValue(forKey: RichRun.key("payload"))
    attrs.removeValue(forKey: RichRun.key("tableHeader"))
    attrs.removeValue(forKey: RichRun.key("tableRow"))
    attrs.removeValue(forKey: RichRun.key("rule"))
    attrs.removeValue(forKey: EditorKeyboard.autoIndentAttribute)
    attrs[attributeKey] = true

    if shouldHave && !currentlyHas {
      let wasEnabled = undoManager?.isUndoRegistrationEnabled ?? false
      if wasEnabled { undoManager?.disableUndoRegistration() }
      defer { if wasEnabled { undoManager?.enableUndoRegistration() } }
      storage.beginEditing()
      storage.append(NSAttributedString(string: string, attributes: attrs))
      storage.endEditing()
      return true
    }

    if !shouldHave && currentlyHas {
      return removeIfPresent(in: storage, undoManager: undoManager)
    }

    if shouldHave && currentlyHas {
      let pos = storage.length - 1
      let existing = storage.attributes(at: pos, effectiveRange: nil)
      if !NSDictionary(dictionary: existing).isEqual(to: attrs) {
        let wasEnabled = undoManager?.isUndoRegistrationEnabled ?? false
        if wasEnabled { undoManager?.disableUndoRegistration() }
        defer { if wasEnabled { undoManager?.enableUndoRegistration() } }
        storage.beginEditing()
        storage.setAttributes(attrs, range: NSRange(location: pos, length: 1))
        storage.endEditing()
      }
    }
    return false
  }
}
