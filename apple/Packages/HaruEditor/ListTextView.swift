import AppKit
import UniformTypeIdentifiers

private struct ListMarker: Decodable {
  let indent, raw, display, next: String

  static func read(_ line: String) -> Self? {
    Writing.run(.listMarker(line: line), as: Self.self)
  }
}

final class ListTextView: NSTextView, NSTextContentStorageDelegate {
  private let renders = RenderSession()
  private var lastTableLayoutWidth: CGFloat = 0

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    observeSemanticEdits()
    if window == nil {
      renders.cancel()
      stopObservingExternalViewport()
    } else {
      observeExternalViewport()
      if richEditing { refreshFormatting() }
    }
  }

  // MARK: - Effective viewport for fits-content editors

  private var externalViewportObservers: [NSObjectProtocol] = []
  private var externalVisibleRect: NSRect?
  private weak var externalViewportClip: NSClipView?

  private func stopObservingExternalViewport() {
    let center = NotificationCenter.default
    for observer in externalViewportObservers { center.removeObserver(observer) }
    externalViewportObservers.removeAll(keepingCapacity: true)
    externalViewportClip = nil
    externalVisibleRect = nil
  }

  private func observeExternalViewport() {
    stopObservingExternalViewport()
    guard let scroll = HaruDocumentScrollCoordinator.parentDocumentScrollView(for: self) else {
      return
    }
    let clip = scroll.contentView
    clip.postsBoundsChangedNotifications = true
    externalViewportClip = clip
    let center = NotificationCenter.default
    let update: @MainActor () -> Void = { [weak self] in
      self?.updateExternalVisibleRect()
    }
    externalViewportObservers.append(
      center.addObserver(
        forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
      ) { _ in MainActor.assumeIsolated { update() } })
    externalViewportObservers.append(
      center.addObserver(
        forName: NSView.frameDidChangeNotification, object: scroll, queue: .main
      ) { _ in MainActor.assumeIsolated { update() } })
    updateExternalVisibleRect()
  }

  private func updateExternalVisibleRect() {
    guard let clip = externalViewportClip, clip.window === window else { return }
    let rect = clip.convert(clip.bounds, to: self)
    setExternalVisibleRect(rect)
  }

  private func setExternalVisibleRect(_ rect: NSRect?) {
    let normalized = rect.map { $0.standardized } ?? .null
    guard normalized != externalVisibleRect else { return }
    externalVisibleRect = normalized
    needsDisplay = true
    // Let TextKit 2 materialize only fragments intersecting the effective
    // viewport controlled by the outer document scroll view.
    textLayoutManager?.textViewportLayoutController.layoutViewport()
    HaruEditorTrace.count("viewport.updates")
  }

  override var visibleRect: NSRect {
    let base = super.visibleRect
    guard let external = externalVisibleRect, !external.isNull else { return base }
    // Hidden or windowless hosts report an empty super visible rect. Fall back
    // to the view bounds so the effective viewport still clips external layout.
    let reference = base.isEmpty ? bounds : base
    let clipped = reference.intersection(external)
    return clipped.isNull || clipped.isEmpty ? NSRect.zero : clipped
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    guard richEditing, abs(newSize.width - lastTableLayoutWidth) > 0.5 else { return }
    lastTableLayoutWidth = newSize.width
    relayoutTablesForViewportChange()
  }

  private func relayoutTablesForViewportChange() {
    guard let storage = textStorage, storage.length > 0 else { return }
    var hasTables = false
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
      if let tableAttachment = value as? HaruTableAttachment {
        hasTables = true
        tableAttachment.hostView?.needsLayout = true
      }
    }
    guard hasTables else { return }
    // TextKit handles container-width invalidation for wrapping text. Only the
    // table views need an explicit layout pass when the viewport width changes.
    bumpLayoutRevision()
    onMediaLayout?()
  }

  var submitDraft: (() -> Void)?

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.type == .keyDown, window?.firstResponder === self, isEditable, !hasMarkedText() {
      let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
      // Cmd + Return inside a code block exits below the code block cleanly.
      if (event.keyCode == 36 || event.keyCode == 76), mods == .command {
        if richEditing, insideCode(selectedRange().location) {
          if !event.isARepeat { exitCodeBlockBelow() }
          return true
        }
        if let submitDraft {
          if !event.isARepeat { submitDraft() }
          return true
        }
      }
      // Cmd + Shift + \ converts selection to a code block or inserts one.
      if richEditing, mods == [.command, .shift],
        event.charactersIgnoringModifiers == "\\" || event.charactersIgnoringModifiers == "|"
      {
        if !event.isARepeat { applyStyle(WritingAction.code) }
        return true
      }
    }
    return super.performKeyEquivalent(with: event)
  }

  override func selectAll(_ sender: Any?) {
    if richEditing, !hasMarkedText(), let storage = textStorage, storage.length > 0 {
      let sel = selectedRange()
      let probe = sel.location < storage.length ? sel.location : max(0, sel.location - 1)
      if RichDocument.isCode(storage, at: probe) {
        var blockRange = NSRange()
        _ = storage.attribute(RichRun.key("fence"), at: probe, longestEffectiveRange: &blockRange, in: NSRange(location: 0, length: storage.length))
        if sel != blockRange {
          setSelectedRange(blockRange)
          return
        }
      }
    }
    super.selectAll(sender)
  }

  private func exitCodeBlockBelow() {
    guard let storage = textStorage, storage.length > 0 else { return }
    let loc = min(selectedRange().location, storage.length - 1)
    var blockRange = NSRange()
    _ = storage.attribute(RichRun.key("fence"), at: loc, longestEffectiveRange: &blockRange, in: NSRange(location: 0, length: storage.length))
    let end = NSMaxRange(blockRange)
    if end >= storage.length {
      replaceRich(NSRange(location: storage.length, length: 0), with: NSAttributedString(string: "\n"))
      setSelectedRange(NSRange(location: storage.length, length: 0))
    } else {
      let ns = storage.string as NSString
      let target = ns.character(at: end) == 10 ? min(storage.length, end + 1) : end
      setSelectedRange(NSRange(location: target, length: 0))
    }
    sanitizeTypingAttributes()
  }

  var caretMarkers: Formatting.CaretMarkers?
  func updateMarkers(focused: Bool, force: Bool = false) {
    guard !sourceMode, !hasMarkedText(), let baseFont, let textStorage else { return }
    caretMarkers?.update(textStorage, base: baseFont, caret: focused ? selectedRange().location : nil, force: force)
    needsDisplay = true
  }
  var suggestionKey: ((SuggestionKey) -> Bool)?
  var selectionChanged: (() -> Void)?
  var focusChanged: ((Bool) -> Void)?
  var linkTargets: (() -> [LinkTarget])?
  var linkPlaceholder = "Search or paste URL…"
  var linkPopover: NSPopover?
  var copyParagraphLink: (() -> Void)?
  private(set) var documentRevision: UInt64 = 0
  var appliedSearchHighlightRanges: [NSRange] = []
  var searchHighlightActiveIndex: Int = 0
  var onDocumentFindAction: ((_ showReplace: Bool) -> Void)?
  var onSearchStep: ((_ backward: Bool) -> Void)?
  var onUseSelectionForFind: (() -> Void)?
  private var suppressEmbedSnap = false

  func bumpDocumentRevision() {
    documentRevision &+= 1
  }

  /// Incremented whenever formatting or attachment geometry may change the
  /// document's measured height. Selection, hover and scrolling leave it unchanged.
  private(set) var layoutRevision: UInt64 = 0
  func bumpLayoutRevision() {
    layoutRevision &+= 1
  }

  // Ask AppKit for the document-specific editing commands, but let the
  // hosting editor render them alongside the Haru writing actions.
  var showContextActions: ((NSPoint, NSMenu?) -> Void)?

  /// Visual-only placeholder drawn with the same text origin, font and first-line
  /// paragraph geometry as a typed character. Never part of storage.
  var placeholder: String? {
    didSet {
      if placeholder != oldValue { needsDisplay = true }
    }
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let commands = super.menu(for: event)
    guard let showContextActions else { return commands }
    showContextActions(convert(event.locationInWindow, from: nil), commands)
    return nil
  }

  func selectEmbed(id: String) {
    guard let storage = textStorage else { return }
    var target: Int?
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) {
      value, range, stop in
      if let embed = value as? HaruEmbedAttachment, embed.embedID == id {
        target = range.location
        stop.pointee = true
      }
    }
    guard let target else { return }
    window?.makeFirstResponder(self)
    setSelectedRange(NSRange(location: target, length: 1))
  }

  private func selectedEmbedOffset() -> Int? {
    guard let storage = textStorage, selectedRanges.count == 1 else { return nil }
    let r = selectedRange()
    guard r.length == 1, r.location >= 0, r.location < storage.length,
      let embed = storage.attribute(.attachment, at: r.location, effectiveRange: nil) as? HaruEmbedAttachment,
      embed.kindRaw != "entity"
    else { return nil }
    return r.location
  }

  func isEmptyLine(at index: Int) -> Bool {
    let text = string as NSString
    guard index >= 0, index <= text.length else { return false }
    var start = 0, contentsEnd = 0
    text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd,
      for: NSRange(location: index, length: 0))
    return start == contentsEnd
  }

  private func embedOnLine(at pos: Int) -> Int? {
    guard let storage = textStorage, storage.length > 0 else { return nil }
    let ns = storage.string as NSString
    let clamped = max(0, min(pos, ns.length))
    // If caret is at EOF right after a newline, it's on its own empty line, not the embed's line.
    if clamped == ns.length && clamped > 0 && ns.character(at: clamped - 1) == 10 {
      return nil
    }
    let line = ns.lineRange(for: NSRange(location: min(clamped, max(0, ns.length - 1)), length: 0))
    var found: Int?
    storage.enumerateAttribute(.attachment, in: line) { value, range, stop in
      if let embed = value as? HaruEmbedAttachment, embed.kindRaw != "entity" {
        found = range.location
        stop.pointee = true
      }
    }
    return found
  }

  private var originalSelectionStyle: [NSAttributedString.Key: Any]?
  private func refreshEmbedSelection() {
    guard let storage = textStorage else { return }
    let active = window?.firstResponder === self
    let sel = selectedRange()
    if selectedEmbedOffset() != nil {
      if originalSelectionStyle == nil {
        originalSelectionStyle = selectedTextAttributes
        selectedTextAttributes = [.backgroundColor: NSColor.clear]
      }
    } else if let style = originalSelectionStyle {
      originalSelectionStyle = nil
      selectedTextAttributes = style
    }
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) {
      value, range, _ in
      if let embed = value as? HaruEmbedAttachment {
        embed.isSelected = active && sel.length > 0 && NSIntersectionRange(sel, range).length > 0
      }
    }
  }

  override func setSelectedRanges(
    _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool
  ) {
    super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
    refreshEmbedSelection()
    if richEditing && !stillSelectingFlag {
      sanitizeTypingAttributes()
    }
  }

  private var savedTextBehavior: (spell: Bool, autocorr: Bool, replacement: Bool)?
  private var codeHoverTrackingArea: NSTrackingArea?
  private var hoveredCodeBlockRange: NSRange?
  private var codeOverlayBar: NSView?
  private var codeLanguageButton: NSButton?
  private var codeCopyButton: NSButton?
  private var codeMoreButton: NSButton?
  private var codeCopiedResetWork: DispatchWorkItem?

  /// Recomputes `typingAttributes` from the current insertion context so block-scoped
  /// attributes (`fence`, `code`, `heading`, `tableHeader`, `tableRow`, `quote`, `rule`)
  /// and `.attachment` never leak into subsequent body paragraphs or empty lines.
  func sanitizeTypingAttributes() {
    guard richEditing, let storage = textStorage else { return }
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    let clean = HaruDocumentTypography.defaultTypingAttributes(base: base)
    let sel = selectedRange()
    let context = storage.length > 0
      ? RichDocument.insertionContext(in: storage, at: sel.location)
      : RichDocument.InsertionContext.body
    let inCodeNow: Bool
    if case .code = context { inCodeNow = true } else { inCodeNow = false }
    if inCodeNow {
      if savedTextBehavior == nil {
        savedTextBehavior = (
          isContinuousSpellCheckingEnabled,
          isAutomaticSpellingCorrectionEnabled,
          isAutomaticTextReplacementEnabled
        )
      }
      if isContinuousSpellCheckingEnabled { isContinuousSpellCheckingEnabled = false }
      if isAutomaticSpellingCorrectionEnabled { isAutomaticSpellingCorrectionEnabled = false }
      if isAutomaticTextReplacementEnabled { isAutomaticTextReplacementEnabled = false }
    } else if let saved = savedTextBehavior {
      savedTextBehavior = nil
      if isContinuousSpellCheckingEnabled != saved.spell { isContinuousSpellCheckingEnabled = saved.spell }
      if isAutomaticSpellingCorrectionEnabled != saved.autocorr { isAutomaticSpellingCorrectionEnabled = saved.autocorr }
      if isAutomaticTextReplacementEnabled != saved.replacement { isAutomaticTextReplacementEnabled = saved.replacement }
    }
    guard storage.length > 0 else {
      typingAttributes = clean
      return
    }
    if case .code(let lang) = context {
      typingAttributes = codeTypingAttributes(language: lang, in: storage, at: sel.location, base: base)
      return
    }

    let loc = min(max(0, sel.location), storage.length)
    let ns = storage.string as NSString
    let prevIsAttachment = loc > 0 && ns.character(at: loc - 1) == 0xFFFC
    let nextIsAttachment = loc < storage.length && ns.character(at: loc) == 0xFFFC
    let isEmptyParagraph: Bool = {
      if loc == storage.length {
        return loc == 0 || ns.character(at: loc - 1) == 10
      }
      let line = ns.lineRange(for: NSRange(location: loc, length: 0))
      let end = line.length > 0 && ns.character(at: NSMaxRange(line) - 1) == 10
        ? NSMaxRange(line) - 1 : NSMaxRange(line)
      return line.location >= end
    }()

    // Before/after an attachment or on an empty body paragraph: always reset to
    // canonical body attributes with no inherited attachment or block attributes.
    if sel.length == 0 && (prevIsAttachment || nextIsAttachment || (isEmptyParagraph && context == .body)) {
      typingAttributes = clean
      return
    }

    var next = typingAttributes
    // Always strip attachment and incompatible block-level attributes.
    next.removeValue(forKey: .attachment)
    next.removeValue(forKey: RichRun.key("fence"))
    next.removeValue(forKey: RichRun.key("payload"))
    next.removeValue(forKey: RichRun.key("tableHeader"))
    next.removeValue(forKey: RichRun.key("tableRow"))
    next.removeValue(forKey: RichRun.key("rule"))

    switch context {
    case .body, .list:
      next.removeValue(forKey: RichRun.key("heading"))
      next.removeValue(forKey: RichRun.key("quote"))
      next[.paragraphStyle] = clean[.paragraphStyle]
      if next[.foregroundColor] == nil { next[.foregroundColor] = clean[.foregroundColor] }
      if next[.font] == nil { next[.font] = base }
    case .heading(let level):
      next.removeValue(forKey: RichRun.key("quote"))
      next[RichRun.key("heading")] = String(level)
      next[.font] = HaruDocumentTypography.headingFont(level: level, base: base)
      if next[.foregroundColor] == nil { next[.foregroundColor] = clean[.foregroundColor] }
    case .quote:
      next.removeValue(forKey: RichRun.key("heading"))
      if next[RichRun.key("quote")] == nil { next[RichRun.key("quote")] = "1" }
      if next[.font] == nil { next[.font] = base }
      if next[.foregroundColor] == nil { next[.foregroundColor] = clean[.foregroundColor] }
    case .code:
      break
    }

    // If caret is at the very end of an inline `code` span followed by non-code or EOF,
    // stop propagating inline `code` so typing after `foo` returns to prose.
    if sel.length == 0, loc > 0 {
      let prevIdx = loc - 1
      let prevHasCode = storage.attribute(RichRun.key("code"), at: prevIdx, effectiveRange: nil) != nil
      let nextHasCode = loc < storage.length && storage.attribute(RichRun.key("code"), at: loc, effectiveRange: nil) != nil
      if prevHasCode && !nextHasCode {
        next.removeValue(forKey: RichRun.key("code"))
        next.removeValue(forKey: Formatting.inlineCodePill)
        next.removeValue(forKey: NSAttributedString.Key("HaruStyle`"))
        if case .heading(let level) = context {
          next[.font] = HaruDocumentTypography.headingFont(level: level, base: base)
        } else {
          next[.font] = base
        }
      }
    }

    typingAttributes = next
  }

  private func codeTypingAttributes(
    language: String,
    in storage: NSAttributedString,
    at loc: Int,
    base: EditorFont
  ) -> [NSAttributedString.Key: Any] {
    let full = NSRange(location: 0, length: storage.length)
    let probe = min(max(0, loc), max(0, storage.length - 1))
    var block = NSRange(location: 0, length: storage.length)
    if storage.length > 0 {
      _ = storage.attribute(RichRun.key("fence"), at: probe, longestEffectiveRange: &block, in: full)
    }
    let ns = storage.string as NSString
    // Count logical lines in the contiguous code block for gutter indentation.
    var lineCount = 1
    var pos = block.location
    while pos < NSMaxRange(block) {
      let line = ns.lineRange(for: NSRange(location: pos, length: 0))
      pos = NSMaxRange(line)
      if pos < NSMaxRange(block) { lineCount += 1 }
    }
    let probeLineStart = ns.lineRange(for: NSRange(location: probe, length: 0)).location
    return HaruDocumentTypography.codeTypingAttributes(
      language: language, base: base, lineCount: max(1, lineCount),
      firstLine: probeLineStart <= block.location)
  }

  override func drawInsertionPoint(in rect: NSRect, color: NSColor, turnedOn flag: Bool) {
    // Only hide the text caret during an explicit object selection, never merely
    // because an attachment exists on the same line.
    if !sourceMode, selectedEmbedOffset() != nil {
      return
    }
    super.drawInsertionPoint(in: rect, color: color, turnedOn: flag)
  }

  private func hitAttachmentView(in root: NSView, pointInSelf: NSPoint) -> NSView? {
    for subview in root.subviews.reversed() where !subview.isHidden {
      if subview.identifier?.rawValue == "HaruAttachmentHost" {
        let local = subview.superview.map { convert(pointInSelf, to: $0) } ?? pointInSelf
        if subview.frame.contains(local), let hit = subview.hitTest(local) {
          return hit
        }
      } else if let hit = hitAttachmentView(in: subview, pointInSelf: pointInSelf) {
        return hit
      }
    }
    return nil
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    if !sourceMode {
      let local = convert(point, from: superview)
      if let hit = hitAttachmentView(in: self, pointInSelf: local) {
        return hit
      }
    }
    return super.hitTest(point)
  }

  override func becomeFirstResponder() -> Bool {
    guard super.becomeFirstResponder() else { return false }
    updateMarkers(focused: true)
    refreshEmbedSelection()
    selectionChanged?()
    focusChanged?(true)
    return true
  }
  override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }
    updateMarkers(focused: false)
    refreshEmbedSelection()
    selectionChanged?()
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
    let trace = HaruEditorTrace.begin("ensureLayout")
    HaruEditorTrace.count("ensureLayout.calls")
    HaruEditorTrace.count(
      "ensureLayout.requestedCharacters", UInt64(textStorage?.length ?? 0))
    layout.ensureLayout(for: manager.documentRange)
    trace.end()
    needsDisplay = true
  }

  var inlineFile: ((String) -> Data?)?
  var makeAttachment: ((String) -> HaruEmbedAttachment?)?
  var describeAttachment: ((String) -> HaruEmbedDescriptor?)?

  func currentEmbeds() -> [(Int, String)] {
    guard let storage = textStorage else { return [] }
    var result: [(Int, String)] = []
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) {
      value, range, _ in
      if let embed = value as? HaruEmbedAttachment {
        result.append((range.location, embed.embedID))
      }
    }
    return result
  }

  var onMediaLayout: (() -> Void)?
  private var dragThumbnail: NSImageView?
  private var insertionGuide: NSView?

  private func wireMedia(_ embed: HaruEmbedAttachment) {
    guard embed.kindRaw == "image" || embed.kindRaw == "video" else { return }
    embed.onReflow = { [weak self] in
      guard let self, let layout = textLayoutManager, let manager = layout.textContentManager else { return }
      layout.invalidateLayout(for: manager.documentRange)
      needsLayout = true
      onMediaLayout?()
    }
    embed.onMove = { [weak self, weak embed] image, location, finished in
      guard let self, let embed, let host = embed.mediaHost else { return }
      let local = CGPoint(x: location.x, y: host.isFlipped ? location.y : host.bounds.height - location.y)
      trackMove(embed, image: image, point: convert(local, from: host), finished: finished)
    }
  }

  private func trackMove(_ embed: HaruEmbedAttachment, image: CGImage?, point: CGPoint, finished: Bool) {
    defer {
      if finished {
        dragThumbnail?.removeFromSuperview()
        insertionGuide?.removeFromSuperview()
        dragThumbnail = nil
        insertionGuide = nil
      }
    }
    guard isEditable, !hasMarkedText(), let window, let text = textStorage?.string as NSString? else { return }
    let index = min(text.length, characterIndexForInsertion(at: point))
    let line = text.lineRange(for: NSRange(location: index, length: 0))
    var actual = NSRange()
    let screen = firstRect(forCharacterRange: NSRange(location: line.location, length: 0), actualRange: &actual)
    let rect = convert(window.convertFromScreen(screen), from: nil)
    let below = point.y > rect.midY
    let target = below ? NSMaxRange(line) : line.location
    if finished {
      if visibleRect.insetBy(dx: -8, dy: -8).contains(point) { moveBlock(embed, to: target) }
      return
    }
    if dragThumbnail == nil {
      selectEmbed(id: embed.embedID)
      let guide = NSView()
      guide.wantsLayer = true
      guide.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
      addSubview(guide)
      insertionGuide = guide
      let thumb = NSImageView()
      if let image { thumb.image = NSImage(cgImage: image, size: .zero) }
      thumb.imageScaling = .scaleProportionallyUpOrDown
      thumb.alphaValue = 0.82
      addSubview(thumb)
      dragThumbnail = thumb
    }
    dragThumbnail?.frame = NSRect(x: point.x - 70, y: point.y - 46, width: 140, height: 92)
    insertionGuide?.frame = NSRect(x: 0, y: below ? rect.maxY : rect.minY, width: bounds.width, height: 2)
  }

  func moveBlock(_ embed: HaruEmbedAttachment, to destination: Int) {
    guard isEditable, !hasMarkedText(), let storage = textStorage,
      let offset = currentEmbeds().first(where: {
        storage.attribute(.attachment, at: $0.0, effectiveRange: nil) as? HaruEmbedAttachment === embed
      })?.0 else { return }
    let source = storage.string as NSString
    let block = source.lineRange(for: NSRange(location: offset, length: 1))
    guard destination >= 0, destination <= storage.length,
      destination < block.location || destination > NSMaxRange(block),
      source.substring(with: block).trimmingCharacters(in: .newlines) == "\u{fffc}" else { return }
    let range = NSRange(location: min(destination, block.location),
      length: max(NSMaxRange(block), destination) - min(destination, block.location))
    let edit = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
    let media = storage.attributedSubstring(from: NSRange(location: offset, length: 1))
    edit.deleteCharacters(in: NSRange(location: block.location - range.location, length: block.length))
    let newline = NSAttributedString(string: "\n", attributes: typingAttributes)
    let down = destination > offset
    if down && !edit.string.hasSuffix("\n") { edit.append(newline) }
    let insertion = down ? edit.length : 0
    edit.insert(media, at: insertion)
    if !down || source.substring(with: range).hasSuffix("\n") { edit.insert(newline, at: insertion + 1) }
    breakUndoCoalescing()
    guard shouldChangeText(in: range, replacementString: edit.string) else { return }
    storage.replaceCharacters(in: range, with: edit)
    setSelectedRange(NSRange(location: range.location + insertion, length: 1))
    didChangeText()
    breakUndoCoalescing()
  }

  /// Installs or updates native `HaruTableAttachment` views for every collapsed table
  /// (`\u{fffc}` carrying `tableHeader` + `payload`) in `textStorage`.
  func syncTables(in scope: NSRange? = nil) {
    guard richEditing, let storage = textStorage, !hasMarkedText() else { return }
    let trace = HaruEditorTrace.begin("syncTables")
    defer { trace.end() }
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    let ns = storage.string as NSString
    let full = NSRange(location: 0, length: storage.length)
    let scanRange: NSRange
    if let scope, scope.location >= 0, scope.length > 0, NSMaxRange(scope) <= storage.length {
      scanRange = scope
    } else {
      scanRange = full
    }
    let headerKey = RichRun.key("tableHeader")
    let payloadKey = RichRun.key("payload")
    var changedAttachment = false

    var changedRanges: [NSRange] = []
    var inspected = 0
    storage.beginEditing()
    storage.enumerateAttribute(payloadKey, in: scanRange) { value, range, _ in
      guard let payload = value as? String,
        range.length == 1,
        range.location < ns.length,
        ns.character(at: range.location) == 0xFFFC,
        storage.attribute(headerKey, at: range.location, effectiveRange: nil) != nil,
        let table = HaruTableBlock.fromPayload(payload)
      else { return }
      inspected += 1

      if let existing = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? HaruTableAttachment {
        let editableChanged = existing.isEditable != isEditable
        let fontChanged = abs(existing.baseFont.pointSize - base.pointSize) > 0.1
        existing.baseFont = base
        existing.isEditable = isEditable
        if existing.table != table || editableChanged || fontChanged {
          existing.table = table
          existing.hostView?.refreshLayout()
          changedAttachment = true
          changedRanges.append(range)
        }
        return
      }

      let attachment = HaruTableAttachment(table: table, baseFont: base)
      attachment.isEditable = isEditable
      wireTableAttachment(attachment)
      storage.addAttribute(.attachment, value: attachment, range: range)
      changedAttachment = true
      changedRanges.append(range)
    }
    storage.endEditing()
    HaruEditorTrace.count("syncTables.inspected", UInt64(inspected))

    if changedAttachment {
      HaruEditorTrace.count("syncTables.mutated", UInt64(changedRanges.count))
      for range in changedRanges { invalidateLayout(for: range) }
      bumpLayoutRevision()
      onMediaLayout?()
    }
  }

  private func tableOffset(for attachment: HaruTableAttachment) -> Int? {
    guard let storage = textStorage else { return nil }
    var found: Int?
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
      if (value as? HaruTableAttachment) === attachment {
        found = range.location
        stop.pointee = true
      }
    }
    return found
  }

  private func wireTableAttachment(_ attachment: HaruTableAttachment) {
    attachment.onCommit = { [weak self, weak attachment] updated in
      guard let self, let attachment else { return }
      self.applyTablePayload(updated, to: attachment, undoable: true)
    }
    attachment.onDeleteTable = { [weak self, weak attachment] in
      guard let self, let attachment, let offset = self.tableOffset(for: attachment) else { return }
      self.replaceRich(NSRange(location: offset, length: 1), with: NSAttributedString(string: ""))
      self.window?.makeFirstResponder(self)
    }
    attachment.onExitTable = { [weak self, weak attachment] below in
      guard let self, let attachment, let offset = self.tableOffset(for: attachment),
        let storage = self.textStorage
      else { return }
      self.window?.makeFirstResponder(self)
      if below {
        let after = offset + 1
        if after >= storage.length {
          self.replaceRich(NSRange(location: storage.length, length: 0), with: NSAttributedString(string: "\n"))
          self.setSelectedRange(NSRange(location: storage.length, length: 0))
        } else {
          let ns = storage.string as NSString
          let next = ns.character(at: after) == 10 ? min(storage.length, after + 1) : after
          self.setSelectedRange(NSRange(location: next, length: 0))
        }
      } else {
        self.setSelectedRange(NSRange(location: max(0, offset), length: 0))
      }
      self.sanitizeTypingAttributes()
    }
    attachment.onUndo = { [weak self] in
      self?.undoManager?.undo()
    }
    attachment.onRedo = { [weak self] in
      self?.undoManager?.redo()
    }
    attachment.onReflow = { [weak self, weak attachment] in
      guard let self, let attachment, let offset = self.tableOffset(for: attachment) else { return }
      self.invalidateLayout(for: NSRange(location: offset, length: 1))
      self.bumpLayoutRevision()
      self.onMediaLayout?()
    }
  }

  private func invalidateLayout(for range: NSRange) {
    guard let layout = textLayoutManager, let manager = layout.textContentManager,
      let start = manager.location(manager.documentRange.location, offsetBy: range.location),
      let end = manager.location(start, offsetBy: max(1, range.length)),
      let textRange = NSTextRange(location: start, end: end)
    else { return }
    layout.invalidateLayout(for: textRange)
  }

  /// Updates a table's payload without replacing its attachment character, so
  /// TextKit keeps the provider's view, outer selection and active cell.
  private func applyTablePayload(
    _ updated: HaruTableBlock,
    to attachment: HaruTableAttachment,
    undoable: Bool
  ) {
    guard let storage = textStorage, let offset = tableOffset(for: attachment),
      offset < storage.length
    else { return }
    let previous = attachment.table
    if undoable {
      undoManager?.registerUndo(withTarget: self) { view in
        view.restoreTablePayload(previous, to: attachment)
      }
    }
    writeTablePayload(updated, to: attachment)
  }

  private func restoreTablePayload(_ table: HaruTableBlock, to attachment: HaruTableAttachment) {
    let current = attachment.table
    undoManager?.registerUndo(withTarget: self) { view in
      view.restoreTablePayload(current, to: attachment)
    }
    writeTablePayload(table, to: attachment)
  }

  private func writeTablePayload(_ table: HaruTableBlock, to attachment: HaruTableAttachment) {
    guard let storage = textStorage, let offset = tableOffset(for: attachment),
      offset < storage.length
    else { return }
    let range = NSRange(location: offset, length: 1)
    let attrs = table.attributedPayload().attributes(at: 0, effectiveRange: nil)
    attachment.table = table
    storage.beginEditing()
    if let header = attrs[RichRun.key("tableHeader")] {
      storage.addAttribute(RichRun.key("tableHeader"), value: header, range: range)
    }
    if let payload = attrs[RichRun.key("payload")] {
      storage.addAttribute(RichRun.key("payload"), value: payload, range: range)
    }
    storage.endEditing()
    // Table edits mutate semantic attributes without replacing characters.
    invalidateSemanticRuns()
    attachment.hostView?.refreshLayout()
    editedSpan = range
    bumpDocumentRevision()
    didChangeText()
    invalidateLayout(for: range)
    bumpLayoutRevision()
  }

  func syncEmbeds(_ embeds: [(Int, String)]) {
    guard let storage = textStorage, !hasMarkedText() else { return }
    let desired = Dictionary(embeds, uniquingKeysWith: { _, last in last })
    let text = storage.string as NSString
    var changedRanges: [NSRange] = []
    storage.beginEditing()
    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) {
      value, range, _ in
      if let existing = value as? HaruEmbedAttachment {
        if desired[range.location] != existing.embedID {
          storage.removeAttribute(.attachment, range: range)
          changedRanges.append(range)
        }
      }
    }
    for (offset, id) in embeds {
      guard offset >= 0, offset < text.length, text.character(at: offset) == 0xFFFC else { continue }
      let range = NSRange(location: offset, length: 1)
      if let existing = storage.attribute(.attachment, at: offset, effectiveRange: nil) as? HaruEmbedAttachment,
        existing.embedID == id
      {
        if let desc = describeAttachment?(id) {
          if existing.mediaKey == desc.mediaKey,
            existing.title == desc.title,
            existing.transcript == desc.transcript,
            existing.resizing || existing.displayFraction == desc.displayFraction
          {
            continue
          }
        } else if let fresh = makeAttachment?(id),
          existing.mediaKey == fresh.mediaKey,
          existing.title == fresh.title,
          existing.transcript == fresh.transcript,
          existing.resizing || existing.displayFraction == fresh.displayFraction
        {
          continue
        }
        HaruEditorTrace.count("attachment.replaced")
      }
      if let attachment = makeAttachment?(id) {
        wireMedia(attachment)
        storage.addAttribute(.attachment, value: attachment, range: range)
        changedRanges.append(range)
      }
    }
    storage.endEditing()
    guard !changedRanges.isEmpty else { return }
    for range in changedRanges { invalidateLayout(for: range) }
    bumpLayoutRevision()
  }

  func insertEmbed(_ attachment: HaruEmbedAttachment) {
    guard isEditable, !hasMarkedText(), let storage = textStorage else { return }
    let selection = selectedRange()
    let ns = string as NSString
    let pos = max(0, min(selection.location, ns.length))
    let inline = attachment.kindRaw == "entity"
    let prefix = !inline && pos > 0 && ns.character(at: pos - 1) != 10 ? "\n" : ""
    let hasTrailingNewline =
      !inline && NSMaxRange(selection) < ns.length && ns.character(at: NSMaxRange(selection)) == 10
    let suffix = inline || hasTrailingNewline ? "" : "\n"
    let built = NSMutableAttributedString()
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    let attrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
    if !prefix.isEmpty { built.append(NSAttributedString(string: prefix, attributes: attrs)) }
    wireMedia(attachment)
    let embedAttr = NSMutableAttributedString(attachment: attachment)
    embedAttr.addAttributes(attrs, range: NSRange(location: 0, length: embedAttr.length))
    built.append(embedAttr)
    if !suffix.isEmpty { built.append(NSAttributedString(string: suffix, attributes: attrs)) }
    breakUndoCoalescing()
    if shouldChangeText(in: selection, replacementString: built.string) {
      storage.replaceCharacters(in: selection, with: built)
      noteSemanticEdit(
        old: selection, new: NSRange(location: selection.location, length: built.length))
      let caret = selection.location + built.length + (hasTrailingNewline ? 1 : 0)
      setSelectedRange(NSRange(location: min(caret, storage.length), length: 0))
      sanitizeTypingAttributes()
      didChangeText()
      scrollRangeToVisible(selectedRange())
      window?.makeFirstResponder(self)
    }
    breakUndoCoalescing()
  }

  // Remote projections bypass typing rules. Retain offsets in unchanged
  // prefix/suffix text and invalidate native undo ranges from the old revision.
  var richEditing = false
  private var loadedInput: (String, [RichRun]?, [DocumentEmbed])?
  private var loadedDocument: RichDocument?
  private var publishedBody: String?
  private var publishedRuns: [RichRun]?
  private var publishedEmbeds: [DocumentEmbed]?

  /// The hosting model echoes the editor's own published document back through
  /// SwiftUI. Remember it so loadRich can acknowledge it without re-enumerating
  /// the whole storage for semantic runs or touching unchanged embeds.
  func notePublishedDocument(body: String, runs: [RichRun], embeds: [DocumentEmbed]? = nil) {
    publishedBody = body
    publishedRuns = runs
    publishedEmbeds = embeds
  }

  // MARK: - Incremental semantic runs

  private var semanticRuns: [RichRun]?
  private var semanticLength = 0
  private var semanticEdits: [(old: NSRange, new: NSRange)] = []
  private var semanticNeedsFullRefresh = true
  private var semanticObserver: NSObjectProtocol?

  /// Character-edit sequence used by fits-content hosts to lay out only the
  /// paragraphs touched since their previous height measurement.
  private(set) var layoutEditSerial: UInt64 = 0
  private(set) var lastLayoutEditRange: NSRange?
  private(set) var lastLayoutEditOldRange: NSRange?

  deinit {
    if let semanticObserver { NotificationCenter.default.removeObserver(semanticObserver) }
  }

  private func observeSemanticEdits() {
    guard semanticObserver == nil, let storage = textStorage else { return }
    semanticObserver = NotificationCenter.default.addObserver(
      forName: NSTextStorage.didProcessEditingNotification, object: storage, queue: nil
    ) { [weak self] notification in
      guard let storage = notification.object as? NSTextStorage,
        storage.editedMask.contains(.editedCharacters)
      else { return }
      let edited = storage.editedRange
      let delta = storage.changeInLength
      MainActor.assumeIsolated {
        let old = NSRange(location: edited.location, length: max(0, edited.length - delta))
        self?.noteSemanticEdit(old: old, new: edited)
        self?.recordLayoutEdit(old: old, new: edited)
      }
    }
  }

  private func noteSemanticEdit(old: NSRange, new: NSRange) {
    guard semanticRuns != nil, !semanticNeedsFullRefresh, old.location != NSNotFound,
      new.location != NSNotFound, old.length >= 0, new.length >= 0
    else { return }
    // Observer and explicit call sites can both report the same replacement.
    if let last = semanticEdits.last, last.old == old, last.new == new { return }
    guard semanticEdits.isEmpty else {
      semanticEdits.removeAll(keepingCapacity: true)
      semanticNeedsFullRefresh = true
      return
    }
    semanticEdits.append((old, new))
  }

  private func resetSemanticRuns(_ runs: [RichRun], length: Int) {
    semanticRuns = runs
    semanticLength = length
    semanticEdits.removeAll(keepingCapacity: true)
    semanticNeedsFullRefresh = false
  }

  private func recordLayoutEdit(old: NSRange, new: NSRange) {
    layoutEditSerial &+= 1
    guard new.location != NSNotFound else {
      lastLayoutEditRange = nil
      lastLayoutEditOldRange = nil
      return
    }
    lastLayoutEditRange = new
    lastLayoutEditOldRange = old
  }

  func invalidateSemanticRuns() {
    semanticRuns = nil
    semanticEdits.removeAll(keepingCapacity: true)
    semanticNeedsFullRefresh = true
  }

  /// Returns the document's semantic runs, updating only the range touched by
  /// the last character edit. Falls back to one full single-pass extraction
  /// whenever the exact edit window cannot be proven.
  func currentSemanticRuns() -> [RichRun] {
    guard let storage = textStorage else { return [] }
    observeSemanticEdits()
    let length = storage.length
    if let cached = semanticRuns, !semanticNeedsFullRefresh {
      if semanticEdits.isEmpty, semanticLength == length {
        return cached
      }
      if semanticEdits.count == 1 {
        let edit = semanticEdits[0]
        let expectedLength = semanticLength + edit.new.length - edit.old.length
        if edit.new.location >= 0, NSMaxRange(edit.new) <= length,
          edit.old.location >= 0, NSMaxRange(edit.old) <= semanticLength,
          expectedLength == length
        {
          let replacement = RichDocument.runs(in: storage, range: edit.new)
          if let spliced = RichDocument.spliceRuns(
            cached, replacing: edit.old, newLength: edit.new.length, with: replacement),
            spliced.allSatisfy({ $0.start >= 0 && $0.length > 0 && $0.start + $0.length <= length })
          {
            resetSemanticRuns(spliced, length: length)
            HaruEditorTrace.count("RichDocument.runs.incrementalSplices")
            return spliced
          }
        }
      }
    }
    let runs = RichDocument.runs(in: storage)
    resetSemanticRuns(runs, length: length)
    HaruEditorTrace.count("RichDocument.runs.fullFallbacks")
    return runs
  }

  func loadRich(_ source: String, runs: [RichRun]?, embeds: [DocumentEmbed]) {
    guard !hasMarkedText(), let storage = textStorage else { return }
    observeSemanticEdits()
    richEditing = true
    caretMarkers = nil
    // Fast-path acknowledgement of the editor's own local edit before reconstructing
    // a fresh RichDocument or scanning storage.
    if storage.string == source,
      publishedBody == source,
      let runs, publishedRuns == runs
    {
      if publishedEmbeds == embeds {
        return
      }
      loadProjection(source, embeds: embeds.map { ($0.offset, $0.id) })
      return
    }
    if loadedInput?.0 != source || loadedInput?.1 != runs || loadedInput?.2 != embeds {
      loadedInput = (source, runs, embeds)
      loadedDocument = RichDocument(body: source, runs: runs, embeds: embeds)
    }
    guard let doc = loadedDocument else { return }
    let placements = doc.embeds.map { ($0.offset, $0.id) }
    let isOwnEcho = storage.string == doc.body && publishedBody == doc.body
      && publishedRuns == doc.runs
    if !isOwnEcho && (storage.string != doc.body || RichDocument.runs(in: storage) != doc.runs) {
      let selection = Writing.project(selectedRange(), from: string, to: doc.body)
      breakUndoCoalescing()
      undoManager?.removeAllActions(withTarget: self)
      storage.setAttributedString(doc.attributed())
      // AppKit retains the previous selection's typing attributes when a
      // document is cleared. A new empty document must start unformatted.
      if storage.length == 0 {
        typingAttributes = HaruDocumentTypography.defaultTypingAttributes(
          base: baseFont ?? HaruDocumentTypography.bodyFont())
      }
      syncEmbeds(placements)
      refreshFormatting()
      setSelectedRange(selection)
      sanitizeTypingAttributes()
      resetSemanticRuns(
        doc.runs.filter {
          $0.start >= 0 && $0.length > 0 && $0.start <= storage.length - $0.length
        }, length: storage.length)
      layoutEditSerial &+= 1
      lastLayoutEditRange = nil
      lastLayoutEditOldRange = nil
    } else {
      loadProjection(doc.body, embeds: placements)
    }
  }

  /// Atomically replaces a slash trigger range with a semantic block/style in a single undoable transaction,
  /// establishing persistent typing attributes even when the resulting paragraph is empty.
  func executeSlashStyle(_ action: WritingAction, replacing triggerRange: NSRange) {
    guard isEditable, !hasMarkedText(), let storage = textStorage,
      triggerRange.location != NSNotFound, NSMaxRange(triggerRange) <= storage.length
    else { return }
    if !richEditing {
      if let edit = Writing.edit("slash." + action.command, text: string, selection: triggerRange, label: action.marker) {
        _ = applyEdit(edit)
      }
      return
    }
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    if action.command == "divider" || action.command == "table" {
      if let (range, part) = Formatting.styled(storage, selection: triggerRange, action: action) {
        replaceRich(range, with: part)
      }
      return
    }
    let ns = storage.string as NSString
    let lineRange = ns.lineRange(for: triggerRange)
    guard lineRange.location != NSNotFound, NSMaxRange(lineRange) <= storage.length else { return }
    let relTrigger = NSRange(location: triggerRange.location - lineRange.location, length: triggerRange.length)
    let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: lineRange))
    guard NSMaxRange(relTrigger) <= part.length else { return }
    part.replaceCharacters(in: relTrigger, with: "")

    let hasTrailingNewline = part.length > 0 && (part.string as NSString).character(at: part.length - 1) == 10
    let contentLen = hasTrailingNewline ? part.length - 1 : part.length
    let contentRange = NSRange(location: 0, length: contentLen)

    let blockKeys = action.command == "code"
      ? ["heading", "quote", "fence", "bold", "italic", "strike", "underline", "highlight", "code", "link", "url", "math", "footnote", "wiki", "image"]
      : ["heading", "quote", "fence"]
    for name in blockKeys {
      part.removeAttribute(RichRun.key(name), range: NSRange(location: 0, length: part.length))
    }

    var postTypingAttributes: [NSAttributedString.Key: Any]? = nil
    var targetCaretOffset = lineRange.location + relTrigger.location

    if action.command == "code" {
      for attr in [NSAttributedString.Key.link, .backgroundColor, .underlineStyle, .strikethroughStyle, .baselineOffset] {
        part.removeAttribute(attr, range: NSRange(location: 0, length: part.length))
      }
      if part.length == 0 { part.append(NSAttributedString(string: "\n")) }
      part.addAttribute(RichRun.key("fence"), value: "", range: NSRange(location: 0, length: part.length))
      postTypingAttributes = HaruDocumentTypography.codeTypingAttributes(language: "", base: base, lineCount: 1, firstLine: true)
    } else if action.marker.hasPrefix("#") {
      let level = max(1, min(6, action.marker.count - 1))
      if contentLen > 0 {
        part.addAttribute(RichRun.key("heading"), value: String(level), range: contentRange)
      }
      var attrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
      attrs[RichRun.key("heading")] = String(level)
      attrs[.font] = HaruDocumentTypography.headingFont(level: level, base: base)
      postTypingAttributes = attrs
    } else if action.marker == "> " {
      if contentLen > 0 {
        part.addAttribute(RichRun.key("quote"), value: "1", range: contentRange)
      }
      var attrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
      attrs[RichRun.key("quote")] = "1"
      postTypingAttributes = attrs
    } else if ["- [ ] ", "• ", "1. "].contains(action.marker) {
      let token = action.marker == "- [ ] " ? "☐ " : action.marker
      let partNS = part.string as NSString
      let prefix = partNS.range(of: #"^(?:[☐☑•]|\d+\.) "#, options: .regularExpression)
      let old = prefix.location == NSNotFound ? NSRange(location: 0, length: 0) : prefix
      part.replaceCharacters(in: old, with: token)
      targetCaretOffset = lineRange.location + token.utf16.count
    }

    replaceRich(lineRange, with: part)
    let clampedCaret = min(max(0, targetCaretOffset), string.utf16.count)
    setSelectedRange(NSRange(location: clampedCaret, length: 0))
    if let postTypingAttributes {
      typingAttributes = postTypingAttributes
    }
  }

  /// Atomically executes a structural slash command (e.g. formula, footnote) without
  /// deleting the trigger if the command cannot run.
  func executeSlashCommand(_ command: String, replacing triggerRange: NSRange) {
    guard isEditable, !hasMarkedText(),
      triggerRange.location != NSNotFound, NSMaxRange(triggerRange) <= string.utf16.count
    else { return }
    let baseText = (string as NSString).replacingCharacters(in: triggerRange, with: "")
    let caretAfterDelete = NSRange(location: triggerRange.location, length: 0)
    guard Writing.edit(command, text: baseText, selection: caretAfterDelete) != nil else {
      NSSound.beep()
      return
    }
    undoManager?.beginUndoGrouping()
    defer { undoManager?.endUndoGrouping() }
    replaceRich(triggerRange, with: NSAttributedString(string: ""))
    if !performEdit(command) { NSSound.beep() }
  }

  /// Mutates inline semantic attributes (`bold`, `italic`, `strike`, `underline`, `highlight`, `code`)
  /// in place without replacing characters, avoiding unnecessary layout/selection invalidation.
  func applyInlineAttributes(_ action: WritingAction, in range: NSRange) -> Bool {
    guard isEditable, !hasMarkedText(), richEditing, let storage = textStorage,
      range.length > 0, NSMaxRange(range) <= storage.length
    else { return false }
    let name: String? = action.command == "highlight"
      ? "highlight"
      : ["**": "bold", "*": "italic", "~~": "strike", "++": "underline", "==": "highlight", "`": "code"][action.marker]
    guard let name else { return false }
    let key = RichRun.key(name)
    let remove = action.command == "highlight"
      ? action.marker == "remove"
      : action.state(in: storage, selection: range) == .on
    let newValue: Any? = remove
      ? nil
      : (name == "highlight" ? (action.marker == "==" ? "yellow" : action.marker) : "1")

    // Snapshot previous semantic attribute values for lossless in-place undo.
    var previousRuns: [(NSRange, Any?)] = []
    storage.enumerateAttribute(key, in: range) { value, subrange, _ in
      previousRuns.append((subrange, value))
    }
    let savedSelection = selectedRange()

    breakUndoCoalescing()
    if allowsUndo {
      undoManager?.registerUndo(withTarget: self) { view in
        view.restoreInlineAttribute(key, spans: previousRuns, fullRange: range, selection: savedSelection)
      }
    }
    applying = true
    defer { applying = false }
    storage.beginEditing()
    if let newValue {
      storage.addAttribute(key, value: newValue, range: range)
    } else {
      storage.removeAttribute(key, range: range)
    }
    storage.endEditing()
    noteSemanticEdit(old: range, new: range)
    recordLayoutEdit(old: range, new: range)
    bumpDocumentRevision()
    let lineSpan = (storage.string as NSString).lineRange(for: range)
    editedSpan = lineSpan
    didChangeText()
    if NSMaxRange(savedSelection) <= string.utf16.count, selectedRange() != savedSelection {
      setSelectedRange(savedSelection)
    }
    breakUndoCoalescing()
    return true
  }

  private func restoreInlineAttribute(
    _ key: NSAttributedString.Key,
    spans: [(NSRange, Any?)],
    fullRange: NSRange,
    selection: NSRange
  ) {
    guard let storage = textStorage, NSMaxRange(fullRange) <= storage.length else { return }
    var currentRuns: [(NSRange, Any?)] = []
    storage.enumerateAttribute(key, in: fullRange) { value, subrange, _ in
      currentRuns.append((subrange, value))
    }
    let currentSelection = selectedRange()
    if allowsUndo {
      undoManager?.registerUndo(withTarget: self) { view in
        view.restoreInlineAttribute(key, spans: currentRuns, fullRange: fullRange, selection: currentSelection)
      }
    }
    applying = true
    defer { applying = false }
    storage.beginEditing()
    storage.removeAttribute(key, range: fullRange)
    for (subrange, value) in spans where NSMaxRange(subrange) <= storage.length {
      if let value {
        storage.addAttribute(key, value: value, range: subrange)
      }
    }
    storage.endEditing()
    noteSemanticEdit(old: fullRange, new: fullRange)
    recordLayoutEdit(old: fullRange, new: fullRange)
    bumpDocumentRevision()
    let lineSpan = (storage.string as NSString).lineRange(for: fullRange)
    editedSpan = lineSpan
    didChangeText()
    if NSMaxRange(selection) <= string.utf16.count {
      setSelectedRange(selection)
    }
  }

  func replaceRich(_ range: NSRange, with part: NSAttributedString, select: Bool = false) {
    guard isEditable, !hasMarkedText(), NSMaxRange(range) <= string.utf16.count else { return }
    guard let storage = textStorage else { return }
    // AppKit may coalesce a replacement whose characters are unchanged. Capture
    // the attributed fragment explicitly so formatting-only undo is lossless.
    let before = NSAttributedString(attributedString: storage.attributedSubstring(from: range))
    let inserted = NSRange(location: range.location, length: part.length)
    let selection = selectedRange()
    breakUndoCoalescing()
    if allowsUndo {
      undoManager?.registerUndo(withTarget: self) { view in
        view.replaceRich(inserted, with: before)
        if NSMaxRange(selection) <= view.string.utf16.count { view.setSelectedRange(selection) }
      }
    }
    applying = true
    defer { applying = false }
    storage.replaceCharacters(in: range, with: part)
    noteSemanticEdit(
      old: range, new: NSRange(location: range.location, length: part.length))
    // Carry the changed range through the formatting pipeline instead of
    // falling back to whole-document processing.
    let span = NSUnionRange(
      range, NSRange(location: inserted.location, length: max(inserted.length, 1)))
    editedSpan = NSRange(
      location: max(0, span.location - 1),
      length: min(string.utf16.count, NSMaxRange(span) + 1) - max(0, span.location - 1))
    setSelectedRange(select ? inserted : NSRange(location: NSMaxRange(inserted), length: 0))
    didChangeText()
    breakUndoCoalescing()
  }

  private func richInput(_ value: String, range: NSRange) -> Bool {
    guard let storage = textStorage else { return false }
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    return Formatting.input(value, in: storage, target: range.location == NSNotFound ? selectedRange() : range,
      replaceRich: { replaceRich($0, with: $1) },
      setMark: { key, value in
        if key == RichRun.key("fence") {
          // An opening fence establishes the complete code insertion context:
          // font, paragraph geometry and semantic membership together.
          typingAttributes = HaruDocumentTypography.codeTypingAttributes(
            language: value, base: base, lineCount: 3)
        } else {
          typingAttributes[key] = value
        }
      })
  }

  func loadProjection(_ body: String, embeds: [(Int, String)] = []) {
    guard !hasMarkedText() else { return }
    let textChanged = string != body
    let embedsChanged = !embeds.elementsEqual(currentEmbeds(), by: { $0.0 == $1.0 && $0.1 == $1.1 })
    guard textChanged || embedsChanged || embeds.contains(where: { offset, id in
      guard let old = textStorage?.attribute(.attachment, at: offset, effectiveRange: nil) as? HaruEmbedAttachment,
        !old.resizing else { return false }
      if let desc = describeAttachment?(id) {
        return old.mediaKey != desc.mediaKey || old.title != desc.title || old.transcript != desc.transcript
          || old.displayFraction != desc.displayFraction
      }
      guard let new = makeAttachment?(id) else { return false }
      return old.mediaKey != new.mediaKey || old.title != new.title || old.transcript != new.transcript
        || old.displayFraction != new.displayFraction
    }) else { return }
    if textChanged {
      unfold()
      let range = Writing.project(selectedRange(), from: string, to: body)
      breakUndoCoalescing()
      undoManager?.removeAllActions(withTarget: self)
      string = body
      invalidateSemanticRuns()
      layoutEditSerial &+= 1
      lastLayoutEditRange = nil
      lastLayoutEditOldRange = nil
      syncEmbeds(embeds)
      refreshFormatting()
      setSelectedRange(range)
    } else {
      syncEmbeds(embeds)
      refreshEmbedSelection()
    }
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
      selectionChanged?()
      refreshFormatting()
    }
  }
  private var decoratedBlocks = false
  private func insideCode(_ pos: Int) -> Bool {
    if richEditing {
      guard let storage = textStorage, storage.length > 0 else { return false }
      return RichDocument.isCode(storage, at: pos)
    }
    guard decoratedBlocks else { return false }
    return Writing.spans(string).contains {
      $0.kind == "code" && pos >= $0.start && pos <= NSMaxRange($0.range)
    }
  }
  @discardableResult func performEdit(_ action: String, target: String? = nil, label: String? = nil, copied: ((String) -> Void)? = nil)
    -> Bool
  {
    if richEditing, ["template","footnote","formula","row","column"].contains(action) {
      guard isEditable, !hasMarkedText(), let storage = textStorage,
        let (range, part) = Formatting.insertion(action, label: label, storage: storage, selection: selectedRange()) else { return false }
      replaceRich(range, with: part, select: action == "formula")
      return true
    }
    if richEditing, let style = (WritingAction.all + WritingAction.blocks).first(where: {
      $0.command == action && $0.marker == (label ?? "")
    }) {
      applyStyle(style)
      return true
    }
    guard isEditable, !hasMarkedText(), selectedRanges.count == 1,
      let result = Writing.edit(
        action, text: string, selection: selectedRange(), target: target, label: label)
    else { return false }
    return applyEdit(result, copied: copied)
  }
  @discardableResult func applyEdit(_ result: Writing.Edit, copied: ((String) -> Void)? = nil) -> Bool {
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
    bumpLayoutRevision()
    if richEditing {
      let width = bounds.width > 64 ? bounds.width : 680
      let storageID = ObjectIdentifier(storage)
      Formatting.paint(
        storage, base: baseFont, changed: range, containerWidth: width,
        tokenProvider: { [weak self, weak storage] language, source, blockRange, slot in
          guard let self, let storage, self.textStorage === storage else { return [] }
          return HaruCodeHighlightCache.requestTokens(
            language: language, source: source, storage: storageID,
            slot: slot
          ) { [weak self, weak storage] in
            guard let self, let storage, self.textStorage === storage,
              NSMaxRange(blockRange) <= storage.length,
              (storage.string as NSString).substring(with: blockRange) == source
            else { return }
            self.refreshFormatting(blockRange)
          }
        })
      syncTables(in: range)
      sanitizeTypingAttributes()
      needsDisplay = true
      InlineObjects.install(storage, session: renders, visible: { [weak self] i in
        guard let self, window != nil else { return false }
        let rect = visibleRect
        return i >= characterIndexForInsertion(at: NSPoint(x:rect.minX,y:rect.minY)) - 1 &&
          i <= characterIndexForInsertion(at: NSPoint(x:rect.maxX,y:rect.maxY))
      }, dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, font: baseFont, width: bounds.width > 32 ? bounds.width : 520,
                            local: inlineFile, scope: range) { [weak self] changed in
        guard let self else { return }
        self.invalidateLayout(for: changed)
        self.bumpLayoutRevision()
        self.onMediaLayout?()
      }
      return
    }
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
  override func cut(_ sender: Any?) {
    guard isEditable, !hasMarkedText(), selectedRange().length > 0, let storage = textStorage else {
      return
    }
    let range = selectedRange()
    let item = Formatting.clipboardItem(storage.attributedSubstring(from: range))
    NSPasteboard.general.clearContents()
    guard NSPasteboard.general.writeObjects([item]) else { return }
    replaceListText("", in: range)
  }
  var attach: ((Data, String) -> Void)?
  var importEmbed: ((HaruClipboardEmbed) -> HaruEmbedAttachment?)?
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
      let maxFileBytes = 32 * 1024 * 1024
      for url in urls {
        do {
          let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
          guard bytes.count <= maxFileBytes else {
            NSSound.beep()
            return false
          }
          attach(bytes, haruSanitizeFilename(name: url.lastPathComponent))
        } catch {
          NSSound.beep()
          return false
        }
      }
      return true
    }
    return super.performDragOperation(sender)
  }
  private func isInsideFencedCodeBlock(at utf16Offset: Int) -> Bool {
    let prefix = (string as NSString).substring(to: min(utf16Offset, (string as NSString).length))
    var fenced = false
    for line in prefix.components(separatedBy: "\n") {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        fenced.toggle()
      }
    }
    return fenced
  }
  static let mediaPasteboardTypes: [NSPasteboard.PasteboardType] = [
    .fileURL,
    .png,
    NSPasteboard.PasteboardType(UTType.jpeg.identifier),
    NSPasteboard.PasteboardType(UTType.heic.identifier),
    NSPasteboard.PasteboardType(UTType.webP.identifier),
    .pdf,
    .tiff,
  ]

  override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
    var types = super.readablePasteboardTypes
    types.append(contentsOf: [
      Formatting.nativeFragmentType,
      Formatting.source,
      Formatting.standardMarkdown,
      Formatting.fragmentType,
      Formatting.tsvType,
      .URL,
    ])
    if attach != nil {
      types.append(contentsOf: Self.mediaPasteboardTypes)
    }
    return types
  }

  func canPasteFromPasteboard(_ board: NSPasteboard) -> Bool {
    guard isEditable, !hasMarkedText() else { return false }
    return board.availableType(from: readablePasteboardTypes) != nil
  }

  override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
    if item.action == #selector(paste(_:)) {
      return canPasteFromPasteboard(.general)
    }
    if item.action == #selector(pasteAsPlainText(_:)) {
      guard isEditable, !hasMarkedText() else { return false }
      return NSPasteboard.general.string(forType: .string) != nil
    }
    return super.validateUserInterfaceItem(item)
  }

  override func pasteAsPlainText(_ sender: Any?) {
    guard isEditable, !hasMarkedText() else { return }
    let board = NSPasteboard.general
    guard let plain = board.string(forType: .string) else { return }
    replaceListText(plain, in: selectedRange())
  }
  override func paste(_ sender: Any?) {
    if isEditable, !hasMarkedText(),
      let item = NSPasteboard.general.pasteboardItems?.first,
      let fragment = Formatting.readNativeFragment(item)
    {
      let range = selectedRange()
      let inCode = richEditing ? insideCode(range.location) : isInsideFencedCodeBlock(at: range.location)
      let selected = range.length > 0 ? (string as NSString).substring(with: range) : nil
      let isSmartLink: Bool = {
        guard let selected, !selected.isEmpty else { return false }
        let candidate = item.string(forType: .URL) ?? item.string(forType: .string)
        return candidate.flatMap { haruSmartLinkPaste(url: $0, selected: selected) } != nil
      }()
      if richEditing && !inCode && !isSmartLink {
        pasteNativeFragment(fragment)
        return
      }
    }
    if isEditable, !hasMarkedText(), let attach {
      let board = NSPasteboard.general
      let maxFileBytes = 32 * 1024 * 1024
      let maxBatchBytes = 64 * 1024 * 1024
      if board.availableType(from: [.fileURL]) != nil,
        let urls = board.readObjects(
          forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
        !urls.isEmpty
      {
        var totalBytes = 0
        var attachedAny = false
        for url in urls where url.isFileURL {
          if let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
            bytes.count <= maxFileBytes,
            totalBytes + bytes.count <= maxBatchBytes
          {
            totalBytes += bytes.count
            attach(bytes, haruSanitizeFilename(name: url.lastPathComponent))
            attachedAny = true
          }
        }
        if attachedAny { return }
      }
      let typedMedia: [(NSPasteboard.PasteboardType, String)] = [
        (.png, "Image.png"),
        (NSPasteboard.PasteboardType(UTType.jpeg.identifier), "Image.jpg"),
        (NSPasteboard.PasteboardType(UTType.heic.identifier), "Image.heic"),
        (NSPasteboard.PasteboardType(UTType.webP.identifier), "Image.webp"),
        (.pdf, "Document.pdf"),
      ]
      for (type, filename) in typedMedia {
        if let bytes = board.data(forType: type), bytes.count <= maxFileBytes {
          attach(bytes, filename)
          return
        }
      }
      if board.string(forType: .string) == nil, let bytes = board.data(forType: .tiff),
        bytes.count <= maxFileBytes
      {
        attach(bytes, "Image.tiff")
        return
      }
    }
    guard isEditable, !hasMarkedText(), let item = NSPasteboard.general.pasteboardItems?.first else {
      return super.paste(sender)
    }
    let range = selectedRange()
    let selected = range.length > 0 ? (string as NSString).substring(with: range) : nil
    let inCode = richEditing ? insideCode(range.location) : isInsideFencedCodeBlock(at: range.location)
    if richEditing, !inCode, let plain = item.string(forType: .string), RichDocument.prefersRendererSource(plain) {
      pasteText(plain, from: item)
      return
    }
    guard let value = Formatting.read(item, selectedText: selected, insideCodeBlock: inCode) else {
      return super.paste(sender)
    }
    pasteText(value, from: item)
  }

  private func resolveClipboardAttachment(_ embed: HaruClipboardEmbed) -> HaruEmbedAttachment? {
    if let existing = makeAttachment?(embed.embedID), !existing.isUnavailable {
      return existing
    }
    if let imported = importEmbed?(embed) {
      return imported
    }
    return makeAttachment?(embed.embedID)
  }

  func pasteNativeFragment(_ fragment: HaruRichClipboardFragment) {
    guard isEditable, !hasMarkedText(), richEditing else { return }
    let doc = RichDocument(
      body: fragment.text,
      runs: fragment.runs,
      embeds: fragment.embeds.map { DocumentEmbed(offset: $0.offset, id: $0.embedID) }
    )
    let part = doc.attributed()
    for embed in fragment.embeds where embed.offset >= 0 && embed.offset < part.length {
      if let attachment = resolveClipboardAttachment(embed) {
        wireMedia(attachment)
        part.addAttribute(.attachment, value: attachment, range: NSRange(location: embed.offset, length: 1))
      }
    }
    replaceRich(selectedRange(), with: part)
    sanitizeTypingAttributes()
  }

  func pasteText(_ value: String, from item: NSPasteboardItem) {
    guard isEditable, !hasMarkedText() else { return }
    let copiedEmbeds = Formatting.readEmbeds(item)
    if richEditing {
      if insideCode(selectedRange().location) {
        replaceRich(selectedRange(), with: NSAttributedString(string: value, attributes: [RichRun.key("fence"): ""]))
        return
      }
      if let fragment = Formatting.readNativeFragment(item),
        item.string(forType: .string) == value || item.string(forType: Formatting.source) == value
      {
        pasteNativeFragment(fragment)
        return
      }
      let runs = item.data(forType: Formatting.runsType).flatMap { data in
        try? JSONDecoder().decode([RichRun].self, from: data)
      }
      let doc = RichDocument.pasted(value, runs: item.string(forType: .string) == value ? runs : nil, embeds: copiedEmbeds.map { DocumentEmbed(offset: $0.0, id: $0.1) })
      let part = doc.attributed()
      for embed in doc.embeds where embed.offset >= 0 && embed.offset < part.length {
        if let attachment = makeAttachment?(embed.id) {
          wireMedia(attachment)
          part.addAttribute(.attachment, value: attachment, range: NSRange(location: embed.offset, length: 1))
        }
      }
      replaceRich(selectedRange(), with: part)
      sanitizeTypingAttributes()
      return
    }
    if let fragment = Formatting.readNativeFragment(item), !fragment.embeds.isEmpty,
      let storage = textStorage
    {
      let range = selectedRange()
      let attrs: [NSAttributedString.Key: Any] = [
        .font: baseFont ?? font ?? .systemFont(ofSize: 16),
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: defaultParagraphStyle ?? NSParagraphStyle.default,
      ]
      let built = NSMutableAttributedString(string: fragment.text, attributes: attrs)
      let ns = fragment.text as NSString
      for embed in fragment.embeds {
        if embed.offset >= 0, embed.offset < ns.length, ns.character(at: embed.offset) == 0xFFFC,
          let attachment = resolveClipboardAttachment(embed)
        {
          wireMedia(attachment)
          built.addAttribute(.attachment, value: attachment, range: NSRange(location: embed.offset, length: 1))
        }
      }
      if shouldChangeText(in: range, replacementString: fragment.text) {
        storage.replaceCharacters(in: range, with: built)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + built.length, length: 0))
      }
      return
    }
    if !copiedEmbeds.isEmpty, let storage = textStorage {
      let range = selectedRange()
      let attrs: [NSAttributedString.Key: Any] = [
        .font: baseFont ?? font ?? .systemFont(ofSize: 16),
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: defaultParagraphStyle ?? NSParagraphStyle.default,
      ]
      let built = NSMutableAttributedString(string: value, attributes: attrs)
      let ns = value as NSString
      for (offset, id) in copiedEmbeds {
        if offset >= 0, offset < ns.length, ns.character(at: offset) == 0xFFFC,
          let attachment = makeAttachment?(id)
        {
          built.addAttribute(.attachment, value: attachment, range: NSRange(location: offset, length: 1))
        }
      }
      if shouldChangeText(in: range, replacementString: value) {
        storage.replaceCharacters(in: range, with: built)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + built.length, length: 0))
      }
      return
    }
    replaceListText(value, in: selectedRange())
  }

  func setParagraph(_ marker: String) {
    if richEditing { _ = performEdit("paragraph", label: marker); return }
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
  func showFind() {
    if let onDocumentFindAction {
      onDocumentFindAction(false)
    } else {
      HaruSearchRouter.shared.openFind(showReplace: false)
    }
  }
  func showReplace() {
    if let onDocumentFindAction {
      onDocumentFindAction(true)
    } else {
      HaruSearchRouter.shared.openFind(showReplace: true)
    }
  }

  override func performTextFinderAction(_ sender: Any?) {
    let rawTag = (sender as? NSMenuItem)?.tag ?? (sender as? NSControl)?.tag ?? NSTextFinder.Action.showFindInterface.rawValue
    guard let action = NSTextFinder.Action(rawValue: rawTag) else { return }
    switch action {
    case .showFindInterface:
      showFind()
    case .showReplaceInterface:
      showReplace()
    case .nextMatch:
      if let onSearchStep { onSearchStep(false) } else { HaruSearchRouter.shared.stepMatch(backward: false) }
    case .previousMatch:
      if let onSearchStep { onSearchStep(true) } else { HaruSearchRouter.shared.stepMatch(backward: true) }
    case .setSearchString:
      if let onUseSelectionForFind { onUseSelectionForFind() } else { HaruSearchRouter.shared.useSelectionForFind() }
    default:
      break
    }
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
    if !sourceMode, !hasMarkedText(), let embedPos = selectedEmbedOffset(),
      range.location == NSNotFound || range == selectedRange()
    {
      let ns = string as NSString
      let after = embedPos + 1
      let needsNewline = after >= ns.length || ns.character(at: after) != 10
      let insertion = (needsNewline ? "\n" : "") + (value ?? "")
      suppressEmbedSnap = true
      defer { suppressEmbedSnap = false }
      let target = needsNewline ? after : after + 1
      setSelectedRange(NSRange(location: min(target, ns.length), length: 0))
      super.insertText(insertion, replacementRange: NSRange(location: min(target, ns.length), length: 0))
      return
    }
    if richEditing, !applying, !hasMarkedText(), let value, input is String {
      if richInput(value, range: range) { return }
      return super.insertText(input, replacementRange: range)
    }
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
      Writing.run(.normalizeLists(before: string, body: proposed), as: String.self) ?? proposed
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
    if !richEditing, !sourceMode, !applying, !hasMarkedText(), undoManager?.isUndoing != true,
      undoManager?.isRedoing != true,
      let value, range.location != NSNotFound, NSMaxRange(range) <= (string as NSString).length,
      range.length > 0 || value.contains("\n")
        || (value == " " && range.location > 0
          && (string as NSString).character(at: range.location - 1) == 46)
    {
      let proposed = (string as NSString).replacingCharacters(in: range, with: value)
      if proposed.contains(". "),
        let normalized = Writing.run(.normalizeLists(before: string, body: proposed), as: String.self),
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
    if richEditing {
      guard [0x2610,0x2611].contains(s.character(at: position)), !insideCode(position) else { return false }
      let saved = selectedRange()
      replaceRich(NSRange(location: position, length: 1),
        with: NSAttributedString(string: s.character(at: position) == 0x2610 ? "☑" : "☐"))
      setSelectedRange(saved)
      return true
    }
    let start: Int
    var marker = NSRange()
    if textStorage?.attribute(Formatting.checkMarker, at: position, effectiveRange: &marker) != nil {
      start = marker.location
    } else {
      guard let match = Writing.spans(string).first(where: {
        ($0.kind == "checked" || $0.kind == "unchecked") && ($0.start..<$0.start + $0.length).contains(position)
      }) else { return false }
      start = match.start
    }
    guard start + 2 < s.length, s.character(at: start) == 91, s.character(at: start + 2) == 93 else { return false }
    let selection = selectedRange()
    replaceListText([88, 120].contains(s.character(at: start + 1)) ? " " : "x",
      in: NSRange(location: start + 1, length: 1))
    setSelectedRange(selection)
    return true
  }

  func linkIconRect(at index: Int, kern: CGFloat, font: NSFont) -> NSRect? {
    guard let layout = textLayoutManager, let manager = layout.textContentManager,
      let openStart = manager.location(manager.documentRange.location, offsetBy: index),
      let openEnd = manager.location(openStart, offsetBy: 1),
      let textRange = NSTextRange(location: openStart, end: openEnd)
    else { return nil }
    var rect: NSRect?
    let origin = textContainerOrigin
    layout.enumerateTextSegments(in: textRange, type: .standard, options: .rangeNotRequired) {
      _, frame, _, _ in
      let side = ceil(font.pointSize)
      let x = origin.x + frame.minX
      let y = origin.y + frame.midY - side / 2
      rect = NSRect(x: x, y: y, width: side, height: side)
      return false
    }
    return rect
  }

  private func drawPlaceholder(_ text: String) {
    let base = baseFont ?? HaruDocumentTypography.bodyFont()
    var attrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
    #if os(macOS)
      attrs[.foregroundColor] = NSColor.placeholderTextColor
    #else
      attrs[.foregroundColor] = UIColor.placeholderText
    #endif
    let style = attrs[.paragraphStyle] as? NSParagraphStyle
    let origin = textContainerOrigin
    let pad = textContainer?.lineFragmentPadding ?? 0
    let indent = style?.firstLineHeadIndent ?? 0
    let width = max(1, (textContainer?.size.width ?? bounds.width) - pad * 2 - indent)
    let lineHeight = ceil(style?.minimumLineHeight ?? (base.ascender - base.descender))
    let rect = NSRect(
      x: origin.x + pad + indent,
      y: origin.y,
      width: width,
      height: max(lineHeight + 4, base.ascender - base.descender + 4))
    (text as NSString).draw(
      with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs)
  }

  private func blockBounds(for range: NSRange, ensureLayout: Bool = true) -> NSRect? {
    let trace = HaruEditorTrace.begin("blockBounds")
    defer { trace.end() }
    HaruEditorTrace.count("blockBounds.calls")
    if ensureLayout { HaruEditorTrace.count("blockBounds.forcedLayouts") }
    guard range.length > 0,
      let layout = textLayoutManager, let manager = layout.textContentManager,
      let startLoc = manager.location(manager.documentRange.location, offsetBy: range.location),
      let endLoc = manager.location(startLoc, offsetBy: range.length)
    else { return nil }
    var unionRect = NSRect.null
    let origin = textContainerOrigin
    layout.enumerateTextLayoutFragments(
      from: startLoc, options: ensureLayout ? [.ensuresLayout] : []
    ) { fragment in
      let fragRange = fragment.rangeInElement
      if fragRange.location.compare(endLoc) != .orderedAscending { return false }
      if fragRange.endLocation.compare(startLoc) == .orderedDescending {
        var r = fragment.layoutFragmentFrame
        r.origin.x += origin.x
        r.origin.y += origin.y
        unionRect = unionRect.isNull ? r : unionRect.union(r)
      }
      return true
    }
    return unionRect.isNull ? nil : unionRect
  }

  /// Returns a conservative character range covering the laid-out content near
  /// `rect`, expanded by one line on each side. Never forces layout.
  private func visibleTextRange(for rect: NSRect) -> NSRange {
    guard let storage = textStorage, storage.length > 0 else {
      return NSRange(location: 0, length: 0)
    }
    let ns = storage.string as NSString
    let top = characterIndexForInsertion(at: NSPoint(x: bounds.minX + 2, y: rect.minY))
    let bottom = characterIndexForInsertion(at: NSPoint(x: bounds.maxX - 2, y: rect.maxY))
    let clampedTop = max(0, min(top, storage.length - 1))
    let clampedBottom = max(clampedTop, min(bottom, storage.length - 1))
    var start = ns.lineRange(for: NSRange(location: clampedTop, length: 0)).location
    if start > 0 { start = ns.lineRange(for: NSRange(location: start - 1, length: 0)).location }
    var end = NSMaxRange(ns.lineRange(for: NSRange(location: clampedBottom, length: 0)))
    if end < storage.length {
      end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0)))
    }
    end = min(storage.length, end)
    return NSRange(location: start, length: max(0, end - start))
  }

  private func codeBlockCardRect(
    for range: NSRange,
    storage: NSTextStorage,
    ensureLayout: Bool = false
  ) -> NSRect? {
    guard var box = blockBounds(for: range, ensureLayout: ensureLayout) else { return nil }
    let origin = textContainerOrigin
    let containerWidth = textContainer?.size.width ?? bounds.width
    box.origin.x = origin.x
    box.size.width = max(box.size.width, containerWidth)
    if let pStyle = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle {
      let topPad = max(0, pStyle.paragraphSpacingBefore - 12)
      box.origin.y += topPad
      box.size.height -= topPad
    }
    if let endStyle = storage.attribute(.paragraphStyle, at: NSMaxRange(range) - 1, effectiveRange: nil) as? NSParagraphStyle {
      let bottomPad = max(0, endStyle.paragraphSpacing - 12)
      box.size.height -= bottomPad
    }
    box = box.insetBy(dx: 0, dy: -2)
    return box.height > 4 ? box : nil
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let area = codeHoverTrackingArea {
      removeTrackingArea(area)
    }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    codeHoverTrackingArea = area
  }

  override func mouseMoved(with event: NSEvent) {
    super.mouseMoved(with: event)
    updateCodeBlockHover(at: convert(event.locationInWindow, from: nil))
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    hideCodeBlockOverlay()
  }

  private func updateCodeBlockHover(at point: NSPoint) {
    let trace = HaruEditorTrace.begin("updateCodeBlockHover")
    defer { trace.end() }
    HaruEditorTrace.count("updateCodeBlockHover.events")
    guard richEditing, !sourceMode, let storage = textStorage, storage.length > 0 else {
      hideCodeBlockOverlay()
      return
    }
    // Hit-test the visible fragment first; mouse movement never scans the document.
    let probe = min(max(0, characterIndexForInsertion(at: point)), storage.length - 1)
    HaruEditorTrace.count("updateCodeBlockHover.blocksScanned")
    guard (storage.attribute(Formatting.codeBlockLine, at: probe, effectiveRange: nil) as? Bool) == true
    else {
      hideCodeBlockOverlay()
      return
    }
    let full = NSRange(location: 0, length: storage.length)
    var block = NSRange()
    _ = storage.attribute(
      Formatting.codeBlockLine, at: probe, longestEffectiveRange: &block, in: full)
    if hoveredCodeBlockRange == block, codeOverlayBar?.isHidden == false { return }
    let visible = visibleTextRange(for: visibleRect)
    let part = NSIntersectionRange(block, visible)
    let box: NSRect
    if part.length > 0, let visibleBox = codeBlockCardRect(for: part, storage: storage) {
      var extended = visibleBox
      if block.location < visible.location {
        extended.origin.y -= bounds.height
        extended.size.height += bounds.height
      }
      if NSMaxRange(block) > NSMaxRange(visible) { extended.size.height += bounds.height }
      box = extended
    } else if let fullBox = codeBlockCardRect(for: block, storage: storage) {
      box = fullBox
    } else {
      hideCodeBlockOverlay()
      return
    }
    guard box.contains(point) else {
      hideCodeBlockOverlay()
      return
    }
    let lang = (storage.attribute(RichRun.key("fence"), at: block.location, effectiveRange: nil) as? String) ?? ""
    hoveredCodeBlockRange = block
    showCodeBlockOverlay(in: box, language: lang)
  }

  private func showCodeBlockOverlay(in cardRect: NSRect, language: String) {
    let bar: NSView
    let langBtn: NSButton
    let copyBtn: NSButton
    if let existing = codeOverlayBar, let lb = codeLanguageButton, let cb = codeCopyButton {
      bar = existing
      langBtn = lb
      copyBtn = cb
    } else {
      let container = NSView()
      container.wantsLayer = true
      container.layer?.cornerRadius = 5
      container.layer?.borderWidth = 0.5

      let lb = NSButton(title: "", target: self, action: #selector(openCodeLanguageMenu(_:)))
      lb.isBordered = false
      lb.font = .systemFont(ofSize: 11, weight: .medium)
      lb.contentTintColor = .secondaryLabelColor
      lb.translatesAutoresizingMaskIntoConstraints = false

      let cb = NSButton(title: "Copy", target: self, action: #selector(copyHoveredCodeBlock(_:)))
      cb.isBordered = false
      cb.font = .systemFont(ofSize: 11, weight: .medium)
      cb.contentTintColor = .secondaryLabelColor
      cb.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy code")?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
      cb.imagePosition = .imageLeading
      cb.translatesAutoresizingMaskIntoConstraints = false

      let mb = NSButton(title: "", target: self, action: #selector(openCodeMoreMenu(_:)))
      mb.isBordered = false
      mb.contentTintColor = .secondaryLabelColor
      mb.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Code block options")?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
      mb.translatesAutoresizingMaskIntoConstraints = false

      let stack = NSStackView(views: [lb, cb, mb])
      stack.orientation = .horizontal
      stack.spacing = 8
      stack.edgeInsets = NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)
      stack.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        stack.topAnchor.constraint(equalTo: container.topAnchor),
        stack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
      ])
      addSubview(container)
      codeOverlayBar = container
      codeLanguageButton = lb
      codeCopyButton = cb
      codeMoreButton = mb
      bar = container
      langBtn = lb
      copyBtn = cb
    }

    let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    bar.layer?.backgroundColor = (isDark ? NSColor(white: 0.16, alpha: 0.92) : NSColor(white: 0.99, alpha: 0.94)).cgColor
    bar.layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.09)).cgColor
    langBtn.title = HaruSyntaxTheme.displayLabel(for: language)
    langBtn.isEnabled = isEditable
    let fitting = bar.fittingSize
    bar.frame = NSRect(
      x: max(cardRect.minX + 8, cardRect.maxX - fitting.width - 8),
      y: cardRect.minY + 6,
      width: fitting.width,
      height: max(22, fitting.height)
    )
    bar.isHidden = false
    copyBtn.needsDisplay = true
  }

  private func hideCodeBlockOverlay() {
    hoveredCodeBlockRange = nil
    codeOverlayBar?.isHidden = true
  }

  @objc private func copyHoveredCodeBlock(_ sender: Any?) {
    guard let range = hoveredCodeBlockRange, let storage = textStorage,
      NSMaxRange(range) <= storage.length
    else { return }
    let raw = (storage.string as NSString).substring(with: range)
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(raw, forType: .string)
    codeCopyButton?.title = "Copied"
    codeCopiedResetWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      self?.codeCopyButton?.title = "Copy"
    }
    codeCopiedResetWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
  }

  @objc private func openCodeLanguageMenu(_ sender: NSButton) {
    guard isEditable, let range = hoveredCodeBlockRange, let storage = textStorage,
      NSMaxRange(range) <= storage.length
    else { return }
    let current = ((storage.attribute(RichRun.key("fence"), at: range.location, effectiveRange: nil) as? String) ?? "")
      .split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() } ?? ""
    let menu = NSMenu()
    for lang in HaruSyntaxTheme.supportedLanguages {
      let item = NSMenuItem(title: lang.label, action: #selector(selectCodeLanguage(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = lang.id
      if lang.id == current { item.state = .on }
      menu.addItem(item)
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
  }

  @objc private func selectCodeLanguage(_ sender: NSMenuItem) {
    guard isEditable, !hasMarkedText(),
      let langID = sender.representedObject as? String,
      let range = hoveredCodeBlockRange,
      let storage = textStorage,
      NSMaxRange(range) <= storage.length
    else { return }
    setCodeBlockLanguage(langID, in: range)
  }

  /// Changes a fenced code block's language identifier without altering its source text,
  /// immediately re-highlighting via Tree-sitter.
  func setCodeBlockLanguage(_ language: String, in range: NSRange) {
    guard isEditable, !hasMarkedText(), let storage = textStorage,
      NSMaxRange(range) <= storage.length
    else { return }
    let updated = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
    updated.addAttribute(RichRun.key("fence"), value: language, range: NSRange(location: 0, length: updated.length))
    replaceRich(range, with: updated)
    codeLanguageButton?.title = HaruSyntaxTheme.displayLabel(for: language)
  }

  @objc private func openCodeMoreMenu(_ sender: NSButton) {
    let menu = NSMenu()
    let copyMD = NSMenuItem(title: "Copy as Markdown", action: #selector(copyHoveredCodeAsMarkdown(_:)), keyEquivalent: "")
    copyMD.target = self
    menu.addItem(copyMD)
    menu.addItem(.separator())

    let lineNums = NSMenuItem(title: "Show Line Numbers", action: #selector(toggleCodeLineNumbers(_:)), keyEquivalent: "")
    lineNums.target = self
    lineNums.state = HaruCodePresentation.showLineNumbers ? .on : .off
    menu.addItem(lineNums)

    let wrap = NSMenuItem(title: "Wrap Lines", action: #selector(toggleCodeWrapLines(_:)), keyEquivalent: "")
    wrap.target = self
    wrap.state = HaruCodePresentation.wrapLines ? .on : .off
    menu.addItem(wrap)

    if isEditable {
      menu.addItem(.separator())
      let del = NSMenuItem(title: "Delete Code Block", action: #selector(deleteHoveredCodeBlock(_:)), keyEquivalent: "")
      del.target = self
      menu.addItem(del)
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 2), in: sender)
  }

  @objc private func copyHoveredCodeAsMarkdown(_ sender: Any?) {
    guard let range = hoveredCodeBlockRange, let storage = textStorage,
      NSMaxRange(range) <= storage.length
    else { return }
    let raw = (storage.string as NSString).substring(with: range)
    let lang = (storage.attribute(RichRun.key("fence"), at: range.location, effectiveRange: nil) as? String) ?? ""
    var maxTicks = 0, cur = 0
    for ch in raw {
      if ch == "`" { cur += 1; if cur > maxTicks { maxTicks = cur } } else { cur = 0 }
    }
    let fence = String(repeating: "`", count: max(3, maxTicks + 1))
    let md = "\(fence)\(lang)\n\(raw)\n\(fence)"
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(md, forType: .string)
    board.setString(md, forType: Formatting.standardMarkdown)
  }

  @objc private func toggleCodeLineNumbers(_ sender: Any?) {
    HaruCodePresentation.showLineNumbers.toggle()
    refreshFormatting()
  }

  @objc private func toggleCodeWrapLines(_ sender: Any?) {
    HaruCodePresentation.wrapLines.toggle()
    refreshFormatting()
  }

  @objc private func deleteHoveredCodeBlock(_ sender: Any?) {
    guard isEditable, !hasMarkedText(), let range = hoveredCodeBlockRange,
      let storage = textStorage, NSMaxRange(range) <= storage.length
    else { return }
    hideCodeBlockOverlay()
    replaceRich(range, with: NSAttributedString(string: ""))
  }

  override func drawBackground(in rect: NSRect) {
    let trace = HaruEditorTrace.begin("drawBackground")
    var paintedBlockTotal: UInt64 = 0
    defer {
      HaruEditorTrace.count("drawBackground.paintedBlocks", paintedBlockTotal)
      trace.end()
    }
    super.drawBackground(in: rect)
    defer { drawSearchHighlights(in: rect) }
    guard !sourceMode, let storage = textStorage, storage.length > 0,
      let layout = textLayoutManager, let manager = layout.textContentManager
    else { return }
    let full = NSRange(location: 0, length: storage.length)
    let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let origin = textContainerOrigin
    let containerWidth = textContainer?.size.width ?? bounds.width
    let pixel = 1.0 / max(1.0, window?.backingScaleFactor ?? 2.0)
    let ns = storage.string as NSString
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    let scale = HaruDocumentTypography.scale(for: base)

    // 1. Code block containers (Linear-style light surface, 1px hairline border, logical line-number gutter)
    let codeFill = isDark
      ? NSColor.white.withAlphaComponent(0.038)
      : NSColor(srgbRed: 0.985, green: 0.986, blue: 0.990, alpha: 1)
    let codeBorder = isDark
      ? NSColor.white.withAlphaComponent(0.10)
      : NSColor.black.withAlphaComponent(0.09)
    let gutterNumFont = NSFont.monospacedDigitSystemFont(ofSize: max(10, round(11 * scale)), weight: .regular)
    let gutterStyle = NSMutableParagraphStyle()
    gutterStyle.alignment = .right
    let gutterAttrs: [NSAttributedString.Key: Any] = [
      .font: gutterNumFont,
      .foregroundColor: NSColor.tertiaryLabelColor,
      .paragraphStyle: gutterStyle,
    ]
    let visibleRange = visibleTextRange(for: rect.insetBy(dx: 0, dy: -bounds.height * 0.5))
    var paintedBlocks = Set<Int>()
    storage.enumerateAttribute(Formatting.codeBlockLine, in: visibleRange) { value, range, _ in
      guard value as? Bool == true else { return }
      var block = NSRange()
      _ = storage.attribute(
        Formatting.codeBlockLine, at: range.location, longestEffectiveRange: &block, in: full)
      guard paintedBlocks.insert(block.location).inserted else { return }
      paintedBlockTotal += 1
      let visiblePart = NSIntersectionRange(block, visibleRange)
      guard visiblePart.length > 0,
        let baseBox = codeBlockCardRect(for: visiblePart, storage: storage),
        baseBox.intersects(rect)
      else { return }
      var box = baseBox
      if block.location < visibleRange.location {
        box.origin.y -= bounds.height
        box.size.height += bounds.height
      }
      if NSMaxRange(block) > NSMaxRange(visibleRange) { box.size.height += bounds.height }
      let path = NSBezierPath(roundedRect: box, xRadius: 7, yRadius: 7)
      codeFill.setFill()
      path.fill()
      codeBorder.setStroke()
      path.lineWidth = pixel
      path.stroke()

      // Draw logical line numbers only for visible logical lines. Gutter width
      // derives from the block's line count without laying out offscreen text.
      guard HaruCodePresentation.showLineNumbers else { return }
      var totalLines = 0
      var countPos = block.location
      while countPos < NSMaxRange(block) {
        let line = ns.lineRange(for: NSRange(location: countPos, length: 0))
        totalLines += 1
        let next = NSMaxRange(line)
        if next <= countPos { break }
        countPos = next
      }
      let gutterWidth = HaruDocumentTypography.codeGutterWidth(
        lineCount: max(1, totalLines), scale: scale)
      var pos = ns.lineRange(for: NSRange(location: visiblePart.location, length: 0)).location
      let prefix = ns.substring(
        with: NSRange(location: block.location, length: max(0, pos - block.location)))
      var lineNumber = prefix.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
      let lineLimit = NSMaxRange(visiblePart)
      while pos < lineLimit, pos < NSMaxRange(block) {
        let line = ns.lineRange(for: NSRange(location: pos, length: 0))
        if let lineRect = blockBounds(for: line, ensureLayout: false) {
          let numRect = NSRect(
            x: origin.x + 12,
            y: lineRect.minY + max(0, (lineRect.height - gutterNumFont.pointSize - 3) / 2),
            width: gutterWidth,
            height: lineRect.height
          )
          if numRect.intersects(rect) {
            ("\(lineNumber)" as NSString).draw(in: numRect, withAttributes: gutterAttrs)
          }
        }
        let next = NSMaxRange(line)
        if next <= pos { break }
        pos = next
        lineNumber += 1
      }
    }

    // 2. Blockquote leading accent bar & GFM Callout cards
    let quoteBarColor = isDark ? NSColor.white.withAlphaComponent(0.22) : NSColor.black.withAlphaComponent(0.18)
    var paintedQuotes = Set<Int>()
    storage.enumerateAttribute(Formatting.quoteBlockLine, in: visibleRange) { value, range, _ in
      guard value as? Bool == true else { return }
      var block = NSRange()
      _ = storage.attribute(
        Formatting.quoteBlockLine, at: range.location, longestEffectiveRange: &block, in: full)
      guard paintedQuotes.insert(block.location).inserted else { return }
      paintedBlockTotal += 1
      let visiblePart = NSIntersectionRange(block, visibleRange)
      guard visiblePart.length > 0 else { return }
      guard var box = blockBounds(for: visiblePart, ensureLayout: false) else { return }
      if block.location < visibleRange.location {
        box.origin.y -= bounds.height
        box.size.height += bounds.height
      }
      if NSMaxRange(block) > NSMaxRange(visibleRange) { box.size.height += bounds.height }
      if let pStyle = storage.attribute(.paragraphStyle, at: block.location, effectiveRange: nil) as? NSParagraphStyle {
        box.origin.y += pStyle.paragraphSpacingBefore
        box.size.height -= pStyle.paragraphSpacingBefore
      }
      if let endStyle = storage.attribute(.paragraphStyle, at: NSMaxRange(block) - 1, effectiveRange: nil) as? NSParagraphStyle {
        box.size.height -= endStyle.paragraphSpacing
      }
      let bar = NSRect(x: origin.x + 2, y: box.minY + 2, width: 2.5, height: max(4, box.height - 4))
      guard bar.intersects(rect) else { return }
      quoteBarColor.setFill()
      NSBezierPath(roundedRect: bar, xRadius: 1.25, yRadius: 1.25).fill()
    }

    var paintedCallouts = Set<Int>()
    storage.enumerateAttribute(Formatting.calloutKind, in: visibleRange) { value, range, _ in
      guard let kind = value as? String else { return }
      var block = NSRange()
      _ = storage.attribute(
        Formatting.calloutKind, at: range.location, longestEffectiveRange: &block, in: full)
      guard paintedCallouts.insert(block.location).inserted else { return }
      paintedBlockTotal += 1
      let visiblePart = NSIntersectionRange(block, visibleRange)
      guard visiblePart.length > 0,
        var box = blockBounds(for: visiblePart, ensureLayout: false)
      else { return }
      if block.location < visibleRange.location {
        box.origin.y -= bounds.height
        box.size.height += bounds.height
      }
      if NSMaxRange(block) > NSMaxRange(visibleRange) { box.size.height += bounds.height }
      box.origin.x = origin.x
      box.size.width = max(box.size.width, containerWidth)
      if let pStyle = storage.attribute(.paragraphStyle, at: block.location, effectiveRange: nil) as? NSParagraphStyle {
        let trim = max(0, pStyle.paragraphSpacingBefore - 8)
        box.origin.y += trim
        box.size.height -= trim
      }
      if let endStyle = storage.attribute(.paragraphStyle, at: NSMaxRange(block) - 1, effectiveRange: nil) as? NSParagraphStyle {
        let trim = max(0, endStyle.paragraphSpacing - 8)
        box.size.height -= trim
      }
      guard box.height > 4, box.intersects(rect) else { return }
      let accent: NSColor
      switch kind {
      case "TIP": accent = .systemGreen
      case "IMPORTANT": accent = .systemPurple
      case "WARNING": accent = .systemOrange
      case "CAUTION": accent = .systemRed
      default: accent = .systemBlue
      }
      let bg = accent.withAlphaComponent(isDark ? 0.11 : 0.065)
      let card = NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6)
      bg.setFill()
      card.fill()
      let bar = NSRect(x: box.minX + 1, y: box.minY + 4, width: 3, height: max(8, box.height - 8))
      accent.withAlphaComponent(0.85).setFill()
      NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
    }

    // 3. Tables (outer rounded border, header tint, horizontal row dividers, vertical column dividers)
    let tableBorder = isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.11)
    let tableHeaderFill = isDark ? NSColor.white.withAlphaComponent(0.05) : NSColor.black.withAlphaComponent(0.035)
    var paintedTables = Set<Int>()
    storage.enumerateAttribute(Formatting.tableColumnStops, in: visibleRange) { value, range, _ in
      guard let stops = value as? [CGFloat], stops.count >= 2 else { return }
      var tableRange = NSRange()
      _ = storage.attribute(
        Formatting.tableColumnStops, at: range.location, longestEffectiveRange: &tableRange, in: full)
      guard paintedTables.insert(tableRange.location).inserted else { return }
      paintedBlockTotal += 1
      var rowInfos: [(rect: NSRect, isHeader: Bool)] = []
      var pos = ns.lineRange(for: NSRange(location: max(tableRange.location, visibleRange.location), length: 0)).location
      let limit = min(NSMaxRange(tableRange), NSMaxRange(visibleRange))
      while pos < limit {
        let line = ns.lineRange(for: NSRange(location: pos, length: 0))
        defer { pos = NSMaxRange(line) }
        guard let fragRect = blockBounds(for: line, ensureLayout: false) else { continue }
        let isHeader = storage.attribute(RichRun.key("tableHeader"), at: line.location, effectiveRange: nil) != nil
        var r = fragRect
        if let pStyle = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle {
          if line.location == tableRange.location && pStyle.paragraphSpacingBefore > 8 {
            let trim = pStyle.paragraphSpacingBefore - 8
            r.origin.y += trim
            r.size.height -= trim
          }
          if NSMaxRange(line) >= NSMaxRange(tableRange) && pStyle.paragraphSpacing > 8 {
            let trim = pStyle.paragraphSpacing - 8
            r.size.height -= trim
          }
        }
        rowInfos.append((r, isHeader))
      }
      guard let firstRow = rowInfos.first, let lastRow = rowInfos.last else { return }
      let tableWidth = min(containerWidth, max(stops.last ?? containerWidth, 120))
      var outer = NSRect(
        x: origin.x,
        y: firstRow.rect.minY,
        width: tableWidth,
        height: max(20, lastRow.rect.maxY - firstRow.rect.minY)
      )
      if tableRange.location < visibleRange.location {
        outer.origin.y -= bounds.height
        outer.size.height += bounds.height
      }
      if NSMaxRange(tableRange) > NSMaxRange(visibleRange) { outer.size.height += bounds.height }
      guard outer.intersects(rect) else { return }

      NSGraphicsContext.saveGraphicsState()
      let clipPath = NSBezierPath(roundedRect: outer, xRadius: 6, yRadius: 6)
      clipPath.addClip()

      // Header row tint
      for info in rowInfos where info.isHeader {
        let headerRect = NSRect(x: outer.minX, y: info.rect.minY, width: outer.width, height: info.rect.height)
        tableHeaderFill.setFill()
        headerRect.fill()
      }

      tableBorder.setStroke()
      // Horizontal row dividers
      for idx in 1..<rowInfos.count {
        let y = floor(rowInfos[idx].rect.minY) + 0.5
        let line = NSBezierPath()
        line.move(to: NSPoint(x: outer.minX, y: y))
        line.line(to: NSPoint(x: outer.maxX, y: y))
        line.lineWidth = 1
        line.stroke()
      }

      // Vertical column dividers
      for colIdx in 1..<(stops.count - 1) {
        let x = origin.x + floor(stops[colIdx] - 6) + 0.5
        if x > outer.minX + 4 && x < outer.maxX - 4 {
          let line = NSBezierPath()
          line.move(to: NSPoint(x: x, y: outer.minY))
          line.line(to: NSPoint(x: x, y: outer.maxY))
          line.lineWidth = 1
          line.stroke()
        }
      }
      NSGraphicsContext.restoreGraphicsState()

      // Outer rounded border
      tableBorder.setStroke()
      clipPath.lineWidth = 1
      clipPath.stroke()
    }

    // 4. Inline code pills (subtle rounded capsules, no harsh grey rectangles)
    let pillFill = isDark ? NSColor.white.withAlphaComponent(0.085) : NSColor.black.withAlphaComponent(0.055)
    let pillBorder = isDark ? NSColor.white.withAlphaComponent(0.11) : NSColor.black.withAlphaComponent(0.07)
    storage.enumerateAttribute(Formatting.inlineCodePill, in: visibleRange) { value, range, _ in
      guard value as? Bool == true,
        let startLoc = manager.location(manager.documentRange.location, offsetBy: range.location),
        let endLoc = manager.location(startLoc, offsetBy: range.length),
        let textRange = NSTextRange(location: startLoc, end: endLoc)
      else { return }
      layout.enumerateTextSegments(in: textRange, type: .standard, options: .rangeNotRequired) { _, frame, _, _ in
        let pill = NSRect(
          x: origin.x + frame.minX - 3,
          y: origin.y + frame.minY + 1,
          width: frame.width + 6,
          height: max(12, frame.height - 2)
        )
        if pill.intersects(rect) {
          let path = NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4)
          pillFill.setFill()
          path.fill()
          pillBorder.setStroke()
          path.lineWidth = 0.75
          path.stroke()
        }
        return true
      }
    }
  }

  private struct IconCacheKey: Hashable {
    let symbol: String
    let pointSizeHalf: Int
    let tintKey: String
    let dark: Bool
    let scaleHalf: Int
  }
  private var iconCache: [IconCacheKey: NSImage] = [:]

  private func iconImage(
    symbol: String,
    pointSize: CGFloat,
    tint: NSColor,
    size: NSSize,
    dark: Bool
  ) -> NSImage? {
    let color = tint.usingColorSpace(.sRGB) ?? tint
    let tintKey = String(
      format: "%.3f-%.3f-%.3f-%.3f",
      color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent)
    let key = IconCacheKey(
      symbol: symbol,
      pointSizeHalf: Int((pointSize * 2).rounded()),
      tintKey: tintKey,
      dark: dark,
      scaleHalf: Int(((window?.backingScaleFactor ?? 2) * 2).rounded())
    )
    if let hit = iconCache[key] { return hit }
    HaruEditorTrace.count("draw.iconAllocations")
    guard let baseImg = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: pointSize, weight: .medium))
    else { return nil }
    let image = NSImage(size: size, flipped: false) { bounds in
      let imgSize = baseImg.size
      let scale = min(1, min(bounds.width / max(imgSize.width, 1), bounds.height / max(imgSize.height, 1)))
      let w = imgSize.width * scale
      let h = imgSize.height * scale
      baseImg.draw(in: NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h))
      tint.setFill()
      bounds.fill(using: .sourceAtop)
      return true
    }
    if iconCache.count > 128 { iconCache.removeAll(keepingCapacity: true) }
    iconCache[key] = image
    return image
  }

  override func draw(_ dirtyRect: NSRect) {
    let trace = HaruEditorTrace.begin("draw")
    defer { trace.end() }
    super.draw(dirtyRect)
    if !sourceMode, string.isEmpty, let placeholder, !placeholder.isEmpty {
      drawPlaceholder(placeholder)
    }
    guard !sourceMode, let storage = textStorage, storage.length > 0 else { return }
    let font = baseFont ?? self.font ?? .systemFont(ofSize: 16)
    let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let visible = visibleTextRange(for: dirtyRect)
    storage.enumerateAttribute(Formatting.linkIcon, in: visible) { value, range, _ in
      guard let symbol = value as? String,
        let kern = storage.attribute(.kern, at: range.location, effectiveRange: nil) as? CGFloat,
        kern > 0,
        range.location + 1 < storage.length,
        let iconRect = linkIconRect(at: range.location, kern: kern, font: font),
        iconRect.intersects(dirtyRect)
      else { return }
      let tint =
        storage.attribute(Formatting.linkTint, at: range.location, effectiveRange: nil) as? NSColor
        ?? .linkColor
      iconImage(
        symbol: symbol, pointSize: font.pointSize * 0.75, tint: tint,
        size: iconRect.size, dark: isDark
      )?.draw(in: iconRect)
    }
  }

  override func mouseDown(with event: NSEvent) {
    (enclosingScrollView as? WritingScrollView)?.dismissPalette(reason: "editorClick")
    let point = convert(event.locationInWindow, from: nil)
    if !sourceMode, let storage = textStorage, storage.length > 0 {
      if let window, let layout = textLayoutManager, let manager = layout.textContentManager {
        let i = characterIndexForInsertion(at: point)
        for index in [i, i-1] {
          guard let vector = InlineObjects.vector(in: storage, at: index),
            let start = manager.location(manager.documentRange.location, offsetBy:index),
            let end = manager.location(start, offsetBy:1), let range = NSTextRange(location:start,end:end)
          else { continue }
          var hit = false
          let origin = textContainerOrigin
          layout.enumerateTextSegments(in:range,type:.standard,options:.rangeNotRequired) { _,frame,_,_ in
            hit = frame.offsetBy(dx:origin.x,dy:origin.y).contains(point)
            return false
          }
          if hit { DiagramViewer.open(vector, from:window); return }
        }
      }
      let font = baseFont ?? self.font ?? .systemFont(ofSize: 16)
      var hitURL: URL?
      var hitCheck: Int?
      let probe = characterIndexForInsertion(at: point)
      for candidate in [probe, probe - 1, probe + 1] {
        guard candidate >= 0,
          candidate < storage.length,
          storage.attribute(Formatting.linkIcon, at: candidate, effectiveRange: nil) is String,
          let kern = storage.attribute(.kern, at: candidate, effectiveRange: nil) as? CGFloat,
          kern > 0,
          candidate + 1 < storage.length,
          let iconRect = linkIconRect(at: candidate, kern: kern, font: font),
          iconRect.insetBy(dx: -2, dy: -2).contains(point)
        else { continue }
        if storage.attribute(Formatting.checkMarker, at: candidate, effectiveRange: nil) != nil {
          hitCheck = candidate
        }
        hitURL = storage.attribute(.link, at: candidate + 1, effectiveRange: nil) as? URL
        break
      }
      if let hitCheck, toggleCheck(at: hitCheck) { return }
      if let hitURL {
        NSWorkspace.shared.open(hitURL)
        return
      }
    }
    let i = characterIndexForInsertion(at: point)
    if !sourceMode && event.modifierFlags.contains(.command), i < string.utf16.count,
      let link = textStorage?.attribute(.link, at: i, effectiveRange: nil) as? URL
    {
      NSWorkspace.shared.open(link)
      return
    }
    super.mouseDown(with: event)
    selectionChanged?()
    (enclosingScrollView as? WritingScrollView)?.finishMouseSelection()
    if !sourceMode && richEditing && selectedRange().length == 0,
      event.clickCount == 1,
      let storage = textStorage, i < storage.length
    {
      var effective = NSRange(location: 0, length: 0)
      if let urlStr = storage.attribute(RichRun.key("url"), at: i, longestEffectiveRange: &effective, in: NSRange(location: 0, length: storage.length)) as? String,
        !urlStr.isEmpty
      {
        presentLinkControls(range: effective, urlString: urlStr)
      }
    }
  }

  override func doCommand(by command: Selector) {
    if !sourceMode && !hasMarkedText() && isEditable, let suggestionKey {
      switch command {
      case #selector(NSResponder.moveUp(_:)): if suggestionKey(.up) { return }
      case #selector(NSResponder.moveDown(_:)): if suggestionKey(.down) { return }
      case #selector(NSResponder.cancelOperation(_:)): if suggestionKey(.cancel) { return }
      case #selector(NSResponder.insertNewline(_:)): if suggestionKey(.accept) { return }
      default: break
      }
    }
    if richEditing && !hasMarkedText() && isEditable {
      if command == #selector(NSResponder.insertNewline(_:)) {
        // Code-specific editing semantics take precedence over generic Markdown transforms.
        if handleCodeBlockReturn() { return }
        if richInput("\n", range: selectedRange()) { return }
      } else if command == #selector(NSResponder.insertTab(_:)) {
        if handleCodeBlockIndent(unindent: false) { return }
      } else if command == #selector(NSResponder.insertBacktab(_:)) {
        if handleCodeBlockIndent(unindent: true) { return }
      }
    }
    if !sourceMode && !hasMarkedText() && isEditable {
      if command == #selector(NSResponder.deleteBackward(_:)), singleCaret,
        selectedRange().location > 0, let storage = textStorage {
        let pos = selectedRange().location
        let text = storage.string as NSString
        let index = pos - (text.character(at: pos - 1) == 10 ? 2 : 1)
        if index >= 0, let embed = storage.attribute(.attachment, at: index, effectiveRange: nil) as? HaruEmbedAttachment,
          embed.kindRaw != "entity" {
          setSelectedRange(NSRange(location: index, length: 1))
          return
        }
      }
      if let embedPos = selectedEmbedOffset() {
        let ns = string as NSString
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
          let after = embedPos + 1
          suppressEmbedSnap = true
          defer { suppressEmbedSnap = false }
          setSelectedRange(NSRange(location: after, length: 0))
          super.insertText("\n", replacementRange: NSRange(location: after, length: 0))
          return
        case #selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveDown(_:)):
          let after = embedPos + 1
          if after < ns.length && ns.character(at: after) == 10 {
            setSelectedRange(NSRange(location: after + 1, length: 0))
          } else {
            suppressEmbedSnap = true
            defer { suppressEmbedSnap = false }
            setSelectedRange(NSRange(location: after, length: 0))
            super.insertText("\n", replacementRange: NSRange(location: after, length: 0))
          }
          return
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveUp(_:)):
          if embedPos > 0 && ns.character(at: embedPos - 1) == 10 {
            setSelectedRange(NSRange(location: embedPos - 1, length: 0))
          } else {
            suppressEmbedSnap = true
            defer { suppressEmbedSnap = false }
            setSelectedRange(NSRange(location: 0, length: 0))
            super.insertText("\n", replacementRange: NSRange(location: 0, length: 0))
            setSelectedRange(NSRange(location: 0, length: 0))
          }
          return
        default:
          break
        }
      }
      let tab = command == #selector(NSResponder.insertTab(_:))
      let back = command == #selector(NSResponder.insertBacktab(_:))
      let enter = command == #selector(NSResponder.insertNewline(_:))
      if !richEditing && (tab || back || enter) && string.contains("|")
        && performEdit(tab ? "next" : back ? "back" : "down")
      {
        return
      }
      if !richEditing && singleCaret && !insideCode(selectedRange().location) && handleListCommand(command) {
        return
      }
    }
    super.doCommand(by: command)
  }

  private func codeBlockLanguage(at location: Int, in storage: NSTextStorage) -> String? {
    guard storage.length > 0 else { return nil }
    let probes = [location, location > 0 ? location - 1 : location]
    for p in probes where p >= 0 && p < storage.length {
      if let lang = storage.attribute(RichRun.key("fence"), at: p, effectiveRange: nil) as? String,
        storage.attribute(RichRun.key("payload"), at: p, effectiveRange: nil) == nil
      {
        return lang
      }
    }
    return nil
  }

  private func handleCodeBlockReturn() -> Bool {
    guard let storage = textStorage, storage.length > 0 else { return false }
    let sel = selectedRange()
    guard sel.length == 0 else { return false }
    guard let lang = codeBlockLanguage(at: sel.location, in: storage) else { return false }
    let ns = storage.string as NSString
    let lineRange = ns.lineRange(for: NSRange(location: min(sel.location, storage.length - 1), length: 0))
    let linePrefix = ns.substring(with: NSRange(location: lineRange.location, length: max(0, sel.location - lineRange.location)))
    // An explicit closing fence remains an intentional exit; let the generic
    // Markdown input rule handle it.
    if ["```", "~~~"].contains(linePrefix) { return false }
    let indent = String(linePrefix.prefix { $0 == " " || $0 == "\t" })
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    var attrs = codeTypingAttributes(language: lang, in: storage, at: sel.location, base: base)
    attrs.removeValue(forKey: RichRun.key("heading"))
    attrs.removeValue(forKey: RichRun.key("quote"))
    let inserted = NSAttributedString(string: "\n" + indent, attributes: attrs)
    replaceRich(sel, with: inserted)
    return true
  }

  private func handleCodeBlockIndent(unindent: Bool) -> Bool {
    guard let storage = textStorage, storage.length > 0 else { return false }
    let sel = selectedRange()
    guard let lang = codeBlockLanguage(at: sel.location, in: storage) else { return false }
    let ns = storage.string as NSString
    if !unindent && sel.length == 0 {
      replaceRich(sel, with: NSAttributedString(string: "    ", attributes: [RichRun.key("fence"): lang]))
      return true
    }
    let linesRange = ns.lineRange(for: sel)
    let blockText = ns.substring(with: linesRange)
    var lines = blockText.components(separatedBy: "\n")
    let trailingEmpty = blockText.hasSuffix("\n")
    let count = trailingEmpty ? lines.count - 1 : lines.count
    for i in 0..<count {
      if unindent {
        if lines[i].hasPrefix("\t") {
          lines[i].removeFirst()
        } else {
          var removed = 0
          while removed < 4 && lines[i].hasPrefix(" ") {
            lines[i].removeFirst()
            removed += 1
          }
        }
      } else {
        lines[i] = "    " + lines[i]
      }
    }
    let replacement = lines.joined(separator: "\n")
    guard replacement != blockText else { return true }
    let part = NSAttributedString(string: replacement, attributes: [RichRun.key("fence"): lang])
    replaceRich(linesRange, with: part, select: sel.length > 0)
    return true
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
