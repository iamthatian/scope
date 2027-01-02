import AppKit

// MARK: - Transient TextKit 2 Search Highlights & Revision-Safe Replace

extension ListTextView {
  /// Find uses logical editor text, including folded text revealed by navigation.
  /// Nested cell contents and attachment labels belong to the separate block index.
  func connectFindSession(_ findSession: DocumentFindSession) {
    let view = self
    findSession.currentIdentity = { [weak view] in
      guard let view else { return nil }
      return .init(record: view.editorHistory.documentID, revision: view.acceptedRevision)
    }
    findSession.currentTextProvider = { [weak view] in
      guard let view, let storage = view.textStorage else { return ("", 0, nil) }
      let cursor = view.selectedRange().location
      return (HaruBlockSentinel.logicalString(of: storage), view.documentRevision, cursor == NSNotFound ? nil : cursor)
    }
    findSession.onMatchesUpdated = { [weak view, weak findSession] in
      guard let view, let findSession else { return }
      if findSession.isPresented && !findSession.matches.isEmpty {
        view.applySearchHighlights(findSession.matches, activeIndex: findSession.activeIndex)
      } else {
        view.clearSearchHighlights()
      }
    }
    findSession.onNavigateToMatch = { [weak view] range in
      view?.scrollSearchMatchToVisible(range)
    }
    findSession.onReplaceCurrent = { [weak view] range, replacement, revision in
      view?.replaceSearchMatch(range, with: replacement, expectedRevision: revision) ?? false
    }
    findSession.onReplaceAll = { [weak view] matches, replacement, revision in
      view?.replaceAllSearchMatches(matches, with: replacement, expectedRevision: revision) ?? false
    }
    findSession.onDismiss = { [weak view] navigatedRange in
      guard let view else { return }
      view.clearSearchHighlights()
      view.window?.makeFirstResponder(view)
      if let navigatedRange, view.isEditable,
        NSMaxRange(navigatedRange) <= (view.string as NSString).length
      {
        view.setSelectedRange(NSRange(location: navigatedRange.location, length: 0))
      }
    }
  }

  /// Searches across both flat document text and collapsed structured blocks
  /// (tables, equations, diagrams, and media/bookmark titles) in document order.
  func searchAllBlocks(
    query: String,
    options: BlockSearchIndex.Options = BlockSearchIndex.Options()
  ) -> Result<[BlockSearchMatch], Error> {
    guard let storage = textStorage else { return .success([]) }
    return BlockSearchIndex.search(query: query, in: storage, options: options)
  }

  /// Applies transient search match highlights drawn directly in `drawBackground(in:)`
  /// using TextKit 2 segment geometry. Never mutates `NSTextStorage`, never triggers
  /// `textDidChange`, never adds undo entries, and never alters text or image selection.
  func applySearchHighlights(_ matches: [NSRange], activeIndex: Int) {
    let docLength = textStorage.map { HaruBlockSentinel.logicalLength(of: $0) } ?? (string as NSString).length
    let valid = matches.filter { $0.location >= 0 && NSMaxRange($0) <= docLength && $0.length > 0 }
    appliedSearchHighlightRanges = valid
    searchHighlightActiveIndex = valid.indices.contains(activeIndex) ? activeIndex : 0
    setNeedsDisplay(bounds)
    updateScrollbarMatchMarkers(matches: valid, activeIndex: searchHighlightActiveIndex, docLength: docLength)
  }

  /// Removes all transient search highlights without touching document content or selection.
  func clearSearchHighlights() {
    if !appliedSearchHighlightRanges.isEmpty {
      appliedSearchHighlightRanges = []
      searchHighlightActiveIndex = 0
      setNeedsDisplay(bounds)
    }
    (enclosingScrollView as? WritingScrollView)?.updateSearchMarkers(fractions: [], activeFraction: nil)
  }

  /// Draws viewport-culled rounded amber highlights directly in `drawBackground(in:)`
  /// so matches render above block backgrounds and below text glyphs in both rich and source modes.
  func drawSearchHighlights(in dirtyRect: NSRect) {
    guard !appliedSearchHighlightRanges.isEmpty,
      let layoutManager = textLayoutManager,
      let contentManager = layoutManager.textContentManager
    else { return }

    let docLength = (string as NSString).length
    let origin = textContainerOrigin
    let ordinaryColor = HaruSearchHighlights.ordinaryMatchNSColor
    let activeColor = HaruSearchHighlights.activeMatchNSColor
    let activeOutline = HaruSearchHighlights.activeScrollbarTickNSColor
    let pixel = 1.0 / max(1.0, window?.backingScaleFactor ?? 2.0)

    for (idx, range) in appliedSearchHighlightRanges.enumerated() {
      guard range.location >= 0, NSMaxRange(range) <= docLength, range.length > 0 else { continue }
      guard let textRange = textRange(forUTF16Range: range, in: contentManager) else { continue }
      let isActive = idx == searchHighlightActiveIndex

      layoutManager.enumerateTextSegments(
        in: textRange,
        type: .highlight,
        options: []
      ) { _, segmentFrame, _, _ in
        let shifted = segmentFrame.offsetBy(dx: origin.x, dy: origin.y)
        let pill = shifted.insetBy(dx: -1.5, dy: -0.5)
        guard pill.intersects(dirtyRect) else { return true }
        let path = NSBezierPath(roundedRect: pill, xRadius: 3, yRadius: 3)
        (isActive ? activeColor : ordinaryColor).setFill()
        path.fill()
        if isActive {
          activeOutline.withAlphaComponent(0.75).setStroke()
          path.lineWidth = max(1, pixel)
          path.stroke()
        }
        return true
      }
    }
  }

  /// Scrolls minimally to reveal a search match without changing the editor's selection or focus.
  /// Handles both directly-scrollable editors (Notes, Journal) and `fitsContent` editors embedded
  /// inside an outer SwiftUI `ScrollView` (Tasks `TaskDetailView`).
  func scrollSearchMatchToVisible(_ range: NSRange) {
    let docLength = (string as NSString).length
    guard range.location >= 0, NSMaxRange(range) <= docLength else { return }
    revealFold(containing: range)

    guard let layoutManager = textLayoutManager,
      let contentManager = layoutManager.textContentManager,
      let textRange = textRange(forUTF16Range: range, in: contentManager)
    else {
      scrollRangeToVisible(range)
      return
    }

    let layoutTrace = HaruEditorTrace.begin("ensureLayout")
    HaruEditorTrace.count("ensureLayout.calls")
    layoutManager.ensureLayout(for: textRange)
    layoutTrace.end()
    var matchRect = CGRect.null
    layoutManager.enumerateTextSegments(
      in: textRange,
      type: .highlight,
      options: []
    ) { _, segmentFrame, _, _ in
      matchRect = matchRect.union(segmentFrame)
      return true
    }

    guard !matchRect.isNull else {
      scrollRangeToVisible(range)
      return
    }

    let origin = textContainerOrigin
    // Extra top clearance so a scrolled match isn't tucked under the top-right Find bar.
    let viewRect = matchRect.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -8, dy: -52)

    // Walk up the view hierarchy to find the nearest actually scrollable NSScrollView.
    var cursor: NSView? = superview
    while let view = cursor {
      if let scroll = view as? NSScrollView, let docView = scroll.documentView,
        docView.bounds.height > scroll.contentView.bounds.height + 1
      {
        let rectInDoc = docView.convert(viewRect, from: self)
        if !scroll.contentView.bounds.contains(rectInDoc) {
          docView.scrollToVisible(rectInDoc)
        }
        return
      }
      cursor = view.superview
    }

    if !visibleRect.contains(viewRect) {
      scrollToVisible(viewRect)
    }
  }

  /// Returns selected text suitable for `⌘E` (Use Selection for Find), ignoring attachment placeholders.
  func selectedFindText() -> String? {
    let range = selectedRange()
    let ns = string as NSString
    guard range.length > 0, NSMaxRange(range) <= ns.length else { return nil }
    let raw = ns.substring(with: range)
      .replacingOccurrences(of: "\u{fffc}", with: "")
      .trimmingCharacters(in: .newlines)
    return raw.isEmpty ? nil : raw
  }

  private func permitsSearchReplacement(_ range: NSRange, in storage: NSTextStorage) -> Bool {
    let length = HaruBlockSentinel.logicalLength(of: storage)
    guard range.location >= 0, range.length > 0, range.location <= length,
      range.length <= length - range.location,
      storage.mutableString.range(of: "\u{fffc}", options: .literal, range: range).location == NSNotFound
    else { return false }
    guard richEditing, !sourceMode else { return true }
    guard ListProjection.permitsNativeEdit(range, in: storage) else { return false }
    // Even a complete prefix is structural. Check interior lines of regex matches too.
    var offset = range.location
    while offset < NSMaxRange(range) {
      if let item = ListProjection.at(offset, in: storage), offset < item.contentStart { return false }
      offset = NSMaxRange(storage.mutableString.lineRange(for: NSRange(location: offset, length: 0)))
    }
    return true
  }

  /// Replaces a single match range in a revision-safe, undoable edit preserving surrounding formatting.
  @discardableResult
  func replaceSearchMatch(_ range: NSRange, with replacement: String, expectedRevision: UInt64? = nil) -> Bool {
    guard isEditable, !hasMarkedText(), expectedRevision == nil || expectedRevision == documentRevision,
      let storage = textStorage, permitsSearchReplacement(range, in: storage)
    else { return false }
    forcedNativeIntent = (.findReplace, .replaceAll, .isolate)
    guard shouldChangeText(in: range, replacementString: replacement) else {
      forcedNativeIntent = nil
      return false
    }
    let map = EditorPositionMap(removed: range, insertedLength: replacement.utf16.count)
    let selection = map.map(selectedRange())
    storage.replaceCharacters(in: range, with: replacement)
    setSelectedRange(selection)
    didChangeText()
    return true
  }

  /// Replaces all revision-validated match ranges from end to start in one undoable transaction
  /// so a single ⌘Z restores the entire document.
  @discardableResult
  func replaceAllSearchMatches(
    _ matches: [NSRange],
    with replacement: String,
    expectedRevision: UInt64
  ) -> Bool {
    guard isEditable, !hasMarkedText(), documentRevision == expectedRevision,
      let storage = textStorage, !matches.isEmpty
    else { return false }

    guard matches.allSatisfy({ permitsSearchReplacement($0, in: storage) }) else { return false }
    let validMatches = matches.sorted { $0.location > $1.location }
    guard zip(validMatches, validMatches.dropFirst()).allSatisfy({
      NSMaxRange($1) <= $0.location
    }) else { return false }

    let values = validMatches.map { NSValue(range: $0) }
    let replacements = Array(repeating: replacement, count: validMatches.count)
    guard shouldChangeText(inRanges: values, replacementStrings: replacements) else { return false }
    pendingNativeEdit = nil

    let selectionBefore = SelectionBookmark(range: selectedRange())
    let removedSnapshots = validMatches.map { storage.attributedSubstring(from: $0) }
    var selection = selectedRange()
    beginNativeBatch()
    let length = replacement.utf16.count
    storage.beginEditing()
    for range in validMatches {
      selection = EditorPositionMap(removed: range, insertedLength: length).map(selection)
      storage.replaceCharacters(in: range, with: replacement)
    }
    storage.endEditing()
    setSelectedRange(selection)
    // One `replace all` is one atomic history event spanning every match.
    if allowsUndo, !editorHistory.isReplaying {
      var operations: [EditorOperation] = []
      var shift = 0
      for (index, range) in validMatches.reversed().enumerated() {
        let originalIndex = validMatches.count - 1 - index
        let finalStart = range.location + shift
        let insertedRange = NSRange(location: finalStart, length: length)
        let inserted = NSMaxRange(insertedRange) <= storage.length
          ? storage.attributedSubstring(from: insertedRange)
          : NSAttributedString(string: replacement)
        // Store the range in final-state coordinates: redo applies the
        // operations ascending (each already shifted by lower replacements)
        // and undo reverses them descending, so both stay valid.
        operations.append(.replaceText(TextReplacementOp(
          range: NSRange(location: finalStart, length: range.length),
          removed: removedSnapshots[originalIndex],
          inserted: inserted)))
        shift += length - range.length
      }
      editorHistory.record(
        origin: .findReplace,
        intent: .replaceAll,
        policy: .isolate,
        operation: .batch(operations),
        selectionBefore: selectionBefore,
        selectionAfter: SelectionBookmark(range: selection)
      )
    }
    didChangeText()
    return true
  }

  private func textRange(
    forUTF16Range range: NSRange,
    in contentManager: NSTextContentManager
  ) -> NSTextRange? {
    let startDoc = contentManager.documentRange.location
    guard let start = contentManager.location(startDoc, offsetBy: range.location),
      let end = contentManager.location(start, offsetBy: range.length)
    else { return nil }
    return NSTextRange(location: start, end: end)
  }

  private func updateScrollbarMatchMarkers(matches: [NSRange], activeIndex: Int, docLength: Int) {
    guard let scroll = enclosingScrollView as? WritingScrollView else { return }
    guard docLength > 0, !matches.isEmpty, scroll.hasVerticalScroller else {
      scroll.updateSearchMarkers(fractions: [], activeFraction: nil)
      return
    }
    let denom = CGFloat(max(1, docLength))
    // Cap rendered tick density for massive documents.
    let strideStep = max(1, matches.count / 300)
    var fractions: [CGFloat] = []
    fractions.reserveCapacity(min(matches.count, 300))
    var i = 0
    while i < matches.count {
      fractions.append(min(1, max(0, CGFloat(matches[i].location) / denom)))
      i += strideStep
    }
    let activeFraction: CGFloat? = matches.indices.contains(activeIndex)
      ? min(1, max(0, CGFloat(matches[activeIndex].location) / denom))
      : nil
    scroll.updateSearchMarkers(fractions: fractions, activeFraction: activeFraction)
  }
}

// MARK: - Scrollbar Match Indicators (Chrome / VS Code Style)

final class SearchScrollbarOverlayView: NSView {
  private var fractions: [CGFloat] = []
  private var activeFraction: CGFloat?

  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  func update(fractions: [CGFloat], activeFraction: CGFloat?) {
    self.fractions = fractions
    self.activeFraction = activeFraction
    isHidden = fractions.isEmpty
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    guard !fractions.isEmpty, bounds.height > 8 else { return }
    let insetTop: CGFloat = 4
    let usableHeight = max(1, bounds.height - insetTop * 2)
    let tickWidth: CGFloat = max(4, bounds.width - 4)
    let tickX: CGFloat = (bounds.width - tickWidth) / 2

    HaruSearchHighlights.scrollbarTickNSColor.setFill()
    for fraction in fractions {
      let y = insetTop + round(fraction * usableHeight)
      NSBezierPath(roundedRect: CGRect(x: tickX, y: y, width: tickWidth, height: 2), xRadius: 1, yRadius: 1).fill()
    }

    if let active = activeFraction {
      HaruSearchHighlights.activeScrollbarTickNSColor.setFill()
      let y = insetTop + round(active * usableHeight) - 0.5
      NSBezierPath(roundedRect: CGRect(x: tickX - 1, y: y, width: tickWidth + 2, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
    }
  }
}
