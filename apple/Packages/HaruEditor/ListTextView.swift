import AppKit

private struct ListMarker: Decodable {
  let indent, raw, display, next: String

  static func read(_ line: String) -> Self? {
    guard let data = try? JSONEncoder().encode(["action": "listMarker", "line": line]) else {
      return nil
    }
    let reply = haruCommand(input: String(decoding: data, as: UTF8.self))
    return try? JSONDecoder().decode(Self.self, from: Data(reply.utf8))
  }
}

final class ListTextView: NSTextView, NSTextContentStorageDelegate {
  private let markers = Formatting.CaretMarkers()
  func updateMarkers(focused: Bool, force: Bool = false) {
    guard !sourceMode, !hasMarkedText(), let baseFont, let textStorage else { return }
    markers.update(textStorage, base: baseFont, caret: focused ? selectedRange().location : nil, force: force)
  }
  var focusChanged: ((Bool) -> Void)?
  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    updateMarkers(focused: true)
    focusChanged?(true)
    return true
  }
  override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }
    updateMarkers(focused: false)
    focusChanged?(false)
    return true
  }
  private(set) var folds: [Int: Writing.Fold] = [:]
  func textContentManager(
    _ manager: NSTextContentManager, shouldEnumerate element: NSTextElement,
    options: NSTextContentManager.EnumerationOptions
  ) -> Bool {
    guard !folds.isEmpty, let range = element.elementRange else { return true }
    let at = manager.offset(from: manager.documentRange.location, to: range.location)
    return !folds.values.contains { $0.start <= at && at < $0.end }
  }
  func toggleFold() {
    guard !hasMarkedText(), !sourceMode, let manager = textLayoutManager?.textContentManager,
      let fold = Writing.fold(string, caret: selectedRange().location)
    else { return }
    manager.delegate = self
    if folds.removeValue(forKey: fold.header) == nil {
      setSelectedRange(NSRange(location: fold.header, length: 0))
      folds[fold.header] = fold
    }
    refreshFolds()
  }
  func unfold() {
    guard !folds.isEmpty else { return }
    folds.removeAll()
    refreshFolds()
  }
  private func refreshFolds() {
    guard let layout = textLayoutManager, let manager = layout.textContentManager else { return }
    manager.performEditingTransaction { layout.invalidateLayout(for: manager.documentRange) }
    layout.ensureLayout(for: manager.documentRange)
    needsDisplay = true
  }

  // Remote projections bypass typing rules. Retain offsets in unchanged
  // prefix/suffix text and invalidate native undo ranges from the old revision.
  func loadProjection(_ body: String) {
    guard !hasMarkedText(), string != body else { return }
    unfold()
    let range = Writing.project(selectedRange(), from: string, to: body)
    breakUndoCoalescing()
    undoManager?.removeAllActions(withTarget: self)
    string = body
    refreshFormatting()
    setSelectedRange(range)
  }

  func navigate(_ query: String, backward: Bool = false, first: Bool = false) {
    guard !hasMarkedText() else { return }
    unfold()
    let selection = selectedRange()
    let cursor = first ? 0 : (backward ? selection.location : NSMaxRange(selection))
    if let hit = Writing.occurrence(query, in: string, from: cursor, backward: backward) {
      setSelectedRange(hit)
      scrollRangeToVisible(hit)
      if !first { window?.makeFirstResponder(self) }
    }
  }
  var sourceMode = false {
    didSet {
      unfold()
      refreshFormatting()
    }
  }
  private var decoratedBlocks = false
  private func insideCode(_ pos: Int) -> Bool {
    guard decoratedBlocks else { return false }
    return Writing.spans(string).contains {
      $0.kind == "code" && pos >= $0.start && pos <= NSMaxRange($0.range)
    }
  }
  @discardableResult func performEdit(_ action: String, target: String? = nil, label: String? = nil, copied: ((String) -> Void)? = nil)
    -> Bool
  {
    guard isEditable, !hasMarkedText(), selectedRanges.count == 1,
      let result = Writing.edit(
        action, text: string, selection: selectedRange(), target: target, label: label)
    else { return false }
    if result.body != string { apply(result.body, caret: result.location) }
    guard string == result.body else { return false }
    if let anchor = result.anchor { copied?(anchor) }
    setSelectedRange(result.selection)
    scrollRangeToVisible(result.selection)
    window?.makeFirstResponder(self)
    return true
  }
  var baseFont: NSFont?
  func refreshFormatting(_ range: NSRange? = nil) {
    guard let baseFont, let storage = textStorage, !hasMarkedText() else { return }
    let full = NSRange(location: 0, length: storage.length)
    let previous = decoratedBlocks
    decoratedBlocks = string.contains("~~~") || string.contains("```")
    let span = previous || decoratedBlocks ? full : range ?? full
    if sourceMode {
      storage.setAttributes(
        [
          .font: NSFont.monospacedSystemFont(ofSize: baseFont.pointSize, weight: .regular),
          .foregroundColor: NSColor.labelColor,
        ], range: span)
    } else {
      Formatting.render(storage, base: baseFont, range: span)
      updateMarkers(focused: window?.firstResponder === self, force: true)
    }
    typingAttributes = [
      .font: baseFont, .foregroundColor: NSColor.labelColor,
      .paragraphStyle: defaultParagraphStyle ?? NSParagraphStyle.default,
    ]
  }

  private var editedSpan: NSRange?
  override func didChangeText() {
    if let span = editedSpan, NSMaxRange(span) <= string.utf16.count {
      refreshFormatting((string as NSString).lineRange(for: span))
    } else {
      refreshFormatting()
    }
    editedSpan = nil
    super.didChangeText()
  }
  override func copy(_ sender: Any?) {
    guard selectedRange().length > 0, let storage = textStorage else { return }
    let item = Formatting.clipboardItem(storage.attributedSubstring(from: selectedRange()))
    NSPasteboard.general.clearContents()
    NSPasteboard.general.writeObjects([item])
  }
  var attach: ((Data, String) -> Void)?
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    if isEditable && attach != nil
      && sender.draggingPasteboard.availableType(from: [.fileURL]) != nil
    {
      return .copy
    }
    return super.draggingEntered(sender)
  }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    if isEditable && attach != nil
      && sender.draggingPasteboard.availableType(from: [.fileURL]) != nil
    {
      return .copy
    }
    return super.draggingUpdated(sender)
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    if isEditable, !hasMarkedText(), let attach,
      sender.draggingPasteboard.availableType(from: [.fileURL]) != nil,
      let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty
    {
      let offset = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
      setSelectedRange(NSRange(location: min(offset, string.utf16.count), length: 0))
      for url in urls {
        do {
          attach(try Data(contentsOf: url, options: .mappedIfSafe), url.lastPathComponent)
        } catch {
          NSSound.beep()
          return false
        }
      }
      return true
    }
    return super.performDragOperation(sender)
  }
  override func paste(_ sender: Any?) {
    if isEditable, !hasMarkedText(), let attach {
      let board = NSPasteboard.general
      if let url = NSURL(from: board) as URL?, url.isFileURL,
        board.availableType(from: [.fileURL]) != nil
      {
        if let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) {
          attach(bytes, url.lastPathComponent)
        }
        return
      }
      if let bytes = board.data(forType: .png) {
        attach(bytes, "Image.png")
        return
      }
      if board.string(forType: .string) == nil, let bytes = board.data(forType: .tiff) {
        attach(bytes, "Image.tiff")
        return
      }
    }
    guard isEditable, !hasMarkedText(), let item = NSPasteboard.general.pasteboardItems?.first,
      let value = Formatting.read(item)
    else { return super.paste(sender) }
    replaceListText(value, in: selectedRange())
  }

  func setParagraph(_ marker: String) {
    guard isEditable, !hasMarkedText() else { return }
    window?.makeFirstResponder(self)
    let text = string as NSString
    let start = text.lineRange(for: selectedRange()).location
    let line = text.substring(from: start)
    let prefix = (line as NSString).range(of: #"^(#{1,6}|>) "#, options: .regularExpression)
    replaceListText(marker, in: NSRange(location: start, length: prefix.length))
  }
  func wrapSelection(_ token: String) {
    performEdit("wrap",label:token)
  }
  func jumpToHeading(_ offset: Int) {
    guard !hasMarkedText(), offset >= 0, offset <= string.utf16.count else { return }
    window?.makeFirstResponder(self)
    unfold()
    let range = NSRange(location: offset, length: 0)
    setSelectedRange(range)
    scrollRangeToVisible(range)
  }
  func showReplace() {
    unfold()
    window?.makeFirstResponder(self)
    let action = NSMenuItem()
    action.tag = NSTextFinder.Action.showReplaceInterface.rawValue
    performTextFinderAction(action)
  }
  func prefixLine(_ prefix: String) {
    guard isEditable, !hasMarkedText() else { return }
    window?.makeFirstResponder(self)
    let s = string as NSString
    let line = s.paragraphRange(for: selectedRange())
    let marker = ListMarker.read(s.substring(with: line))
    let indent = marker?.indent.utf16.count ?? 0
    let length = marker?.raw.utf16.count ?? 0
    replaceListText(
      marker?.display == prefix ? "" : prefix,
      in: NSRange(location: line.location + indent, length: length))
  }

  private var singleCaret: Bool {
    isEditable && !hasMarkedText() && selectedRanges.count == 1 && selectedRange().length == 0
  }

  // Only committed single-space input triggers a shortcut. Pasting or loading
  // a document never runs the rules over its contents.
  override func insertText(_ input: Any, replacementRange range: NSRange) {
    let value = (input as? NSAttributedString)?.string ?? input as? String
    if !sourceMode, value == " ", singleCaret, !insideCode(selectedRange().location),
      range.location == NSNotFound || range == selectedRange(),
      selectedRange().location > 0
    {
      let s = string as NSString
      let previous = s.character(at: selectedRange().location - 1)
      guard let scalar = Unicode.Scalar(previous), "-*+.)]".unicodeScalars.contains(scalar) else {
        return super.insertText(input, replacementRange: range)
      }
      let start = s.lineRange(for: selectedRange()).location
      let prefix = NSRange(location: start, length: selectedRange().location - start)
      if prefix.length <= 128,
        let marker = ListMarker.read(s.substring(with: prefix) + " "),
        marker.indent.utf16.count + marker.raw.utf16.count == prefix.length + 1,
        marker.raw != marker.display
      {
        replaceListText(marker.indent + marker.display, in: prefix)
        return
      }
    }
    super.insertText(input, replacementRange: range)
  }

  private var applying = false
  private func request(_ message: [String: Any]) -> String? {
    guard let data = try? JSONSerialization.data(withJSONObject: message) else { return nil }
    let reply = haruCommand(input: String(decoding: data, as: UTF8.self))
    return try? JSONDecoder().decode(String.self, from: Data(reply.utf8))
  }

  // Use one native replacement so undo restores both the edit and every
  // derived sibling number. Exclude unaffected paragraphs from the undo record.
  private func apply(_ result: String, caret: Int) {
    let old = string as NSString
    let new = result as NSString
    guard result != string else { return }
    var start = 0
    var lastOld = old.length
    var lastNew = new.length
    while start < min(lastOld, lastNew), old.character(at: start) == new.character(at: start) {
      start += 1
    }
    if start > 0 { start = old.rangeOfComposedCharacterSequence(at: start - 1).location }
    while lastOld > start && lastNew > start
      && old.character(at: lastOld - 1) == new.character(at: lastNew - 1)
    {
      lastOld -= 1
      lastNew -= 1
    }
    while lastOld < old.length && old.character(at: lastOld) != 10 {
      lastOld += 1
      lastNew += 1
    }
    applying = true
    defer { applying = false }
    breakUndoCoalescing()
    super.insertText(
      new.substring(with: NSRange(location: start, length: lastNew - start)),
      replacementRange: NSRange(location: start, length: lastOld - start))
    setSelectedRange(NSRange(location: max(0, min(caret, (string as NSString).length)), length: 0))
    breakUndoCoalescing()
  }

  private func replaceListText(_ text: String, in range: NSRange) {
    var proposed = (string as NSString).replacingCharacters(in: range, with: text)
    var caret = range.location + text.utf16.count
    // A deleted leading item passes its starting number to its successor.
    if text.isEmpty, range.length > 0 {
      let old = string as NSString
      let removed = old.substring(with: range)
      if removed.hasSuffix("\n"),
        old.lineRange(for: NSRange(location: range.location, length: 0)).location == range.location,
        let first = ListMarker.read(removed), first.display.hasSuffix(". "),
        let next = ListMarker.read((proposed as NSString).substring(from: caret)),
        next.indent == first.indent, next.display.hasSuffix(". "), next.display != "1. "
      {
        proposed = (proposed as NSString).replacingCharacters(
          in: NSRange(location: caret + next.indent.utf16.count, length: next.raw.utf16.count),
          with: first.display)
      }
    }
    let normalized =
      request(["action": "normalizeLists", "body": proposed, "before": string]) ?? proposed
    if normalized != proposed {
      let prefix = (proposed as NSString).substring(to: caret)
      let line = prefix.utf8.filter { $0 == 10 }.count
      let end = (proposed as NSString).lineRange(for: NSRange(location: caret, length: 0))
      let newLines = normalized.components(separatedBy: "\n")
      let newEnd =
        newLines.prefix(line + 1).reduce(0) { $0 + $1.utf16.count + 1 }
        - (line + 1 == newLines.count ? 1 : 0)
      caret = max(0, caret + newEnd - NSMaxRange(end))
    }
    apply(normalized, caret: caret)
  }

  override func shouldChangeText(in range: NSRange, replacementString value: String?) -> Bool {
    if !folds.isEmpty {
      let hidden = folds.values.contains {
        range.location < $0.end && (NSMaxRange(range) > $0.start || range.location == $0.start)
      }
      unfold()
      if hidden { return false }
    }
    if !sourceMode, !applying, !hasMarkedText(), undoManager?.isUndoing != true,
      undoManager?.isRedoing != true,
      let value, range.location != NSNotFound, NSMaxRange(range) <= (string as NSString).length,
      range.length > 0 || value.contains("\n")
        || (value == " " && range.location > 0
          && (string as NSString).character(at: range.location - 1) == 46)
    {
      let proposed = (string as NSString).replacingCharacters(in: range, with: value)
      if proposed.contains(". "),
        let normalized = request(["action": "normalizeLists", "body": proposed, "before": string]),
        normalized != proposed
          || (value.isEmpty && (string as NSString).substring(with: range).hasSuffix("\n"))
      {
        replaceListText(value, in: range)
        return false
      }
    }
    if let value { editedSpan = NSRange(location: range.location, length: value.utf16.count) }
    return super.shouldChangeText(in: range, replacementString: value)
  }

  @discardableResult func toggleCheck(at position: Int) -> Bool {
    let s = string as NSString
    guard isEditable, !hasMarkedText(), position >= 0, position < s.length else { return false }
    let line = s.lineRange(for: NSRange(location: position, length: 0))
    guard let item = ListMarker.read(s.substring(with: line)), item.display.hasPrefix("- ["),
      let bracket = item.raw.firstIndex(of: "[")
    else { return false }
    let start = line.location + item.indent.utf16.count + item.raw[..<bracket].utf16.count
    guard (start...start + 2).contains(position) else { return false }
    let selection = selectedRange()
    replaceListText(
      item.display.contains("[ ]") ? "x" : " ", in: NSRange(location: start + 1, length: 1))
    setSelectedRange(selection)
    return true
  }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    let i = characterIndexForInsertion(at: point)
    if !sourceMode && event.modifierFlags.contains(.command), i < string.utf16.count,
      let link = textStorage?.attribute(.link, at: i, effectiveRange: nil) as? URL
    {
      NSWorkspace.shared.open(link)
      return
    }
    if sourceMode || insideCode(i) || !toggleCheck(at: i) { super.mouseDown(with: event) }
  }

  override func doCommand(by command: Selector) {
    if !sourceMode && !hasMarkedText() && isEditable {
      let tab = command == #selector(NSResponder.insertTab(_:))
      let back = command == #selector(NSResponder.insertBacktab(_:))
      let enter = command == #selector(NSResponder.insertNewline(_:))
      if (tab || back || enter) && string.contains("|")
        && performEdit(tab ? "next" : back ? "back" : "down")
      {
        return
      }
      if singleCaret && !insideCode(selectedRange().location) && handleListCommand(command) {
        return
      }
    }
    super.doCommand(by: command)
  }

  private func handleListCommand(_ command: Selector) -> Bool {
    switch command {
    case #selector(NSResponder.insertNewline(_:)): return performEdit("listReturn")
    case #selector(NSResponder.insertTab(_:)): return performEdit("indent")
    case #selector(NSResponder.insertBacktab(_:)): return performEdit("outdent")
    case #selector(NSResponder.deleteBackward(_:)): return performEdit("listDelete")
    case #selector(NSResponder.insertLineBreak(_:)):
      guard Writing.edit("listReturn", text: string, selection: selectedRange()) != nil else { return false }
      replaceListText("\u{2028}", in: selectedRange())
      return true
    default: return false
    }
  }
}
