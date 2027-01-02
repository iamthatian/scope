import AppKit
import UniformTypeIdentifiers

private struct ListMarker: Decodable {
  let indent, raw, display, next: String

  static func read(_ line: String) -> Self? {
    Writing.run(.listMarker(line: line), as: Self.self)
  }
}

final class ListTextView: NSTextView, NSTextContentStorageDelegate, AttachmentRendererHost {
  var attachmentPreviews: Set<ExtensionRegistry.Preview> { projection.session.extensions.previews }

  var nativeTextSystem: NativeTextSystem?
  let selectionCoordinator = EditorSelectionCoordinator()
  private let renders = RenderSession()
  private var lastTableLayoutWidth: CGFloat = 0
  private var lastKnownFrameSize: NSSize = .zero
  private var pendingReveal: (generation: UInt64, selection: NSRange)?
  private var revealQueued = false

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    focusRingType = .none
    enclosingScrollView?.focusRingType = .none
    observeSemanticEdits()
    reconcileSelection()
    NotificationCenter.default.removeObserver(self, name: InteractionContext.interrupted, object: nil)
    if window == nil {
      editorHistory.detachResponder()
      renders.cancel()
      endMoveDrag()
      hideMoveHandle()
      stopObservingExternalViewport()
      if let obs = outlineJumpObserver {
        NotificationCenter.default.removeObserver(obs)
        outlineJumpObserver = nil
      }
    } else {
      NotificationCenter.default.addObserver(self, selector: #selector(interactionInterrupted(_:)),
        name: InteractionContext.interrupted, object: window)
      observeExternalViewport()
      if outlineJumpObserver == nil {
        outlineJumpObserver = NotificationCenter.default.addObserver(
          forName: .haruOutlineJumpToOffset, object: nil, queue: .main
        ) { [weak self] note in
          guard let offset = note.userInfo?["offset"] as? Int else { return }
          MainActor.assumeIsolated {
            guard let self, self.window != nil else { return }
            let clamped = min(max(0, offset), (self.string as NSString).length)
            let target = NSRange(location: clamped, length: 0)
            self.setSelectedRange(target)
            self.scrollRangeToVisible(target)
            self.window?.makeFirstResponder(self)
          }
        }
      }
      if richEditing { refreshFormatting() }
      refreshUnifiedGutter()
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    moveHandleView?.needsDisplay = true
    needsDisplay = true
    guard window != nil, richEditing, !hasMarkedText(), let storage = textStorage, let baseFont else { return }
    installRenderObjects(in: storage, baseFont: baseFont, range: nil)
  }

  @objc private func interactionInterrupted(_ note: Notification) {
    hideCodeBlockOverlay()
    if trackingMove {
      if window?.isKeyWindow == true && window?.interaction.permits(.receiveDrop, self) == true { return }
      endMoveDrag()
    }
    hoveredMoveTarget = nil
    hideUnifiedGutter(animated: false)
  }

  // MARK: - Outer scroll notifications for fits-content editors

  private var externalViewportObservers: [NSObjectProtocol] = []
  private var outlineJumpObserver: NSObjectProtocol?
  private weak var externalViewportClip: NSClipView?
  private var lastExternalRect: NSRect?

  private func stopObservingExternalViewport() {
    let center = NotificationCenter.default
    for observer in externalViewportObservers { center.removeObserver(observer) }
    externalViewportObservers.removeAll(keepingCapacity: true)
    externalViewportClip = nil
    lastExternalRect = nil
    pendingHeightRefresh?.cancel()
    pendingHeightRefresh = nil
    lastScrollTime = 0
    pendingReveal = nil
  }

  private func observeExternalViewport() {
    stopObservingExternalViewport()
    if let scroll = enclosingScrollView, scroll.documentView === self {
      let clip = scroll.contentView
      clip.postsBoundsChangedNotifications = true
      externalViewportObservers.append(NotificationCenter.default.addObserver(
        forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.moveHandleView?.layer?.removeAnimation(forKey: GutterMotion.key) }
      })
    }
    // A fitted editor can sit directly inside the outer document, without
    // a nested scroll view. Skip only the clip that scrolls the text itself.
    guard let scroll = outerDocumentScrollView ?? HaruDocumentScrollCoordinator.parentDocumentScrollView(for: self),
      scroll.documentView !== self else { return }
    let clip = scroll.contentView
    clip.postsBoundsChangedNotifications = true
    externalViewportClip = clip
    let center = NotificationCenter.default
    let update: @MainActor () -> Void = { [weak self] in
      self?.handleExternalScrollChange()
    }
    externalViewportObservers.append(
      center.addObserver(
        forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
      ) { _ in MainActor.assumeIsolated { update() } })
    externalViewportObservers.append(
      center.addObserver(
        forName: NSView.frameDidChangeNotification, object: scroll, queue: .main
      ) { _ in MainActor.assumeIsolated { update() } })
    if let document = scroll.documentView, document !== self {
      document.postsFrameChangedNotifications = true
      externalViewportObservers.append(center.addObserver(
        forName: NSView.frameDidChangeNotification, object: document, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.queueCaretReveal() }
      })
    }
  }

  // The outer SwiftUI document can grow after the text view. Coalesce
  // layout notifications and only retry a reveal for the original edit.
  private func queueCaretReveal() {
    guard pendingReveal != nil, !revealQueued else { return }
    revealQueued = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.revealQueued = false
      guard let pending = self.pendingReveal, self.window?.firstResponder === self,
        pending.generation == self.documentRevision, pending.selection == self.selectedRange(),
        !self.hasMarkedText() else {
        self.pendingReveal = nil
        return
      }
      if let rect = self.caretSelectionRect(for: pending.selection) {
        if let storage = self.textStorage,
          pending.selection.location == HaruBlockSentinel.logicalLength(of: storage),
          pending.selection.location > 0,
          storage.mutableString.character(at: pending.selection.location - 1) == 10 {
          // SwiftUI may have clipped the first caret draw to the old height.
          self.setNeedsDisplay(rect.insetBy(dx: -2, dy: -1))
          self.updateInsertionPointStateAndRestartTimer(true)
        }
        let caret = NSRect(x: rect.minX, y: rect.minY, width: 1, height: rect.height)
        if !self.visibleRect.insetBy(dx: -1, dy: -1).contains(caret) {
          let beforeScroll = self.currentScrollOrigin()
          self.scrollRangeToVisible(pending.selection)
          let afterScroll = self.currentScrollOrigin()
          if let observer = self.caretJumpObserver, abs(afterScroll.y - beforeScroll.y) > 0.5 {
            observer(CaretJumpEvent(
              kind: .scroll,
              phase: "queueCaretReveal",
              beforeSelection: pending.selection,
              afterSelection: self.selectedRange(),
              beforeCaretRect: rect,
              afterCaretRect: self.caretSelectionRect(for: self.selectedRange()) ?? rect,
              beforeScrollOrigin: beforeScroll,
              afterScrollOrigin: afterScroll
            ))
          }
        }
        if self.visibleRect.insetBy(dx: -1, dy: -1).contains(caret) { self.pendingReveal = nil }
      }
    }
  }

  private func handleExternalScrollChange() {
    guard let clip = externalViewportClip, clip.window === window else { return }
    if clip.bounds.origin != lastScrollOrigin {
      moveHandleView?.layer?.removeAnimation(forKey: GutterMotion.key)
      lastScrollOrigin = clip.bounds.origin
      lastScrollTime = ProcessInfo.processInfo.systemUptime
    }
    let visible = visibleRect
    let previous = lastExternalRect
    lastExternalRect = visible
    guard !visible.isEmpty, previous != visible else { return }
    // The clip view retains the overlap. Invalidate only the exposed strip
    // plus a line of bleed for glyphs and block edges. TextKit still owns
    // invalidation for edits, selection and attachment changes.
    var dirty = visible
    if let previous, previous.size == visible.size, previous.minX == visible.minX,
      previous.intersects(visible) {
      if visible.minY > previous.minY {
        dirty.origin.y = max(visible.minY, previous.maxY - 32)
        dirty.size.height = visible.maxY - dirty.minY
      } else {
        dirty.size.height = min(visible.height, previous.minY - visible.minY + 32)
      }
    }
    setNeedsDisplay(dirty)
    HaruEditorTrace.count("viewport.updates")
  }

  private var outerDocumentScrollView: NSScrollView? {
    guard let host = enclosingScrollView else {
      return HaruDocumentScrollCoordinator.parentDocumentScrollView(for: self)
    }
    guard !host.hasVerticalScroller else { return nil }
    return HaruDocumentScrollCoordinator.parentDocumentScrollView(for: host)
  }

  // Let TextKit estimate offscreen paragraphs. A full document layout here
  // retains thousands of fragments that must be discarded on the next resize.
  static let viewportThreshold = 32_768
  var usesViewportSizing: Bool { (textStorage?.length ?? 0) >= Self.viewportThreshold }
  // A viewport containing mostly tables can overestimate the document by
  // several times. For bounded mixed documents use the existing incremental
  // fragment-height cache, while still drawing only the visible range.
  var estimatesDocumentHeight: Bool {
    guard usesViewportSizing else { return false }
    return (textStorage?.length ?? 0) > 192 * 1024 || tableAttachments.count == 0
  }

  private struct ViewportMeasurement: Equatable {
    let width: CGFloat
    let inset: NSSize
    let revision: UInt64
    let generation: UInt64
  }
  private var lastViewport: ViewportMeasurement?
  private var measuringViewport = false
  private var proposedHeight: CGFloat = 0
  private var heightUpdateQueued = false
  private var lastScrollOrigin = CGPoint.zero
  private var lastScrollTime: TimeInterval = 0
  var scrollSettleDelay: TimeInterval { max(0, lastScrollTime + 0.12 - ProcessInfo.processInfo.systemUptime) }
  private var pendingHeightRefresh: DispatchWorkItem?

  func viewportHeight(for width: CGFloat) -> CGFloat {
    guard let layout = textLayoutManager, !measuringViewport else { return max(28, proposedHeight) }
    measuringViewport = true
    defer { measuringViewport = false }
    let measurement = ViewportMeasurement(width: width, inset: textContainerInset,
      revision: layoutRevision, generation: documentRevision)
    // TextKit owns viewport movement. Repeated SwiftUI proposals during a
    // scroll only need the last published height for this document and width.
    if measurement == lastViewport { return proposedHeight }
    lastViewport = measurement
    HaruEditorTrace.count("viewport.measurements")
    let visible = visibleRect
    layout.ensureLayout(for: CGRect(x: 0, y: max(0, visible.minY), width: width,
      height: min(1600, max(600, visible.height))))
    layout.textViewportLayoutController.layoutViewport()
    proposedHeight = max(28, ceil(layout.usageBoundsForTextContainer.maxY + 2 * textContainerInset.height))
    return proposedHeight
  }

  // During attachment to a scroll view AppKit can propose an effectively
  // infinite viewport. Avoid populating TextKit's paragraph cache for the
  // whole document before the clip has its first real bounds.
  override func viewportBounds(for controller: NSTextViewportLayoutController) -> CGRect {
    let viewport = super.viewportBounds(for: controller)
    guard viewport.height > 100_000, usesViewportSizing,
      let clip = enclosingScrollView?.contentView else { return viewport }
    let visible = convert(clip.bounds, from: clip)
    guard visible.height > 0, visible.height < 100_000 else { return viewport }
    return viewport.intersection(visible.insetBy(dx: 0, dy: -256))
  }

  override func layout() {
    selectionCoordinator.geometry = nil
    super.layout()
    // TextKit finalizes the new line's position during layout, after
    // didChangeText. Reveal it before AppKit paints the bottom edge.
    if let pending = pendingReveal, pending.generation == documentRevision,
      pending.selection == selectedRange(), window?.firstResponder === self,
      !hasMarkedText(), pending.selection.location > 0, let storage = textStorage,
      pending.selection.location <= storage.length,
      storage.mutableString.character(at: pending.selection.location - 1) == 10 {
      scrollRangeToVisible(pending.selection)
    }
    refreshEstimatedHeight()
    if unifiedGutterEnabled, gutterHasTarget || window?.firstResponder === self { refreshUnifiedGutter() }
  }

  private func refreshEstimatedHeight() {
    guard proposedHeight > 0, !measuringViewport, !heightUpdateQueued, estimatesDocumentHeight,
      outerDocumentScrollView != nil, let layout = textLayoutManager else { return }
    let height = ceil(layout.usageBoundsForTextContainer.maxY + 2 * textContainerInset.height)
    guard abs(height - proposedHeight) > 1 else { return }
    // TextKit revises its offscreen estimate as paragraphs enter the viewport.
    // Avoid resizing the whole SwiftUI task for every revision. Extend early
    // near the bottom so the next scroll event still has room to advance.
    let remaining = scrollSettleDelay
    let viewport = visibleRect
    // Large estimate swings are common when alternating tables and prose.
    // Publishing those during a gesture changes the scrollbar denominator on
    // every frame. Only grow early if the user is nearing the published end.
    let needsRoom = height > proposedHeight && viewport.maxY + viewport.height >= proposedHeight
    let pastEnd = viewport.maxY >= height
    if remaining > 0, !needsRoom, !pastEnd {
      guard pendingHeightRefresh == nil else { return }
      let work = DispatchWorkItem { [weak self] in
        self?.pendingHeightRefresh = nil
        self?.refreshEstimatedHeight()
      }
      pendingHeightRefresh = work
      DispatchQueue.main.asyncAfter(deadline: .now() + remaining, execute: work)
      return
    }
    pendingHeightRefresh?.cancel()
    pendingHeightRefresh = nil
    heightUpdateQueued = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      heightUpdateQueued = false
      if scrollSettleDelay > 0 && !needsRoom && !pastEnd {
        refreshEstimatedHeight()
        return
      }
      lastViewport = nil
      onMediaLayout?()
    }
  }

  override func setFrameSize(_ newSize: NSSize) {
    let oldSize = lastKnownFrameSize
    lastKnownFrameSize = newSize
    super.setFrameSize(newSize)
    if oldSize != newSize { moveHandleView?.layer?.removeAnimation(forKey: GutterMotion.key) }
    // AppKit can leave the container at the previous width during live
    // resizing, even with tracking enabled. Only correct a stale width.
    if let container = textContainer, container.widthTracksTextView, bounds.width > 0 {
      let width = max(1, bounds.width - 2 * textContainerInset.width)
      if abs(container.size.width - width) > 0.5 {
        container.size = NSSize(width: width, height: container.size.height)
        needsLayout = true
      }
    }
    if window?.firstResponder === self, selectedRange().length == 0, !hasMarkedText(),
      outerDocumentScrollView != nil,
      pendingReveal != nil || abs(newSize.width - oldSize.width) > 0.5
    {
      pendingReveal = (documentRevision, selectedRange())
      queueCaretReveal()
    }
    guard richEditing, abs(newSize.width - lastTableLayoutWidth) > 0.5 else { return }
    lastTableLayoutWidth = newSize.width
    relayoutTablesForViewportChange()
  }

  // The storage pass that installs a table already knows its attachment.
  // A width change should never enumerate all attributed runs again.
  private let tableAttachments = NSHashTable<HaruTableAttachment>.weakObjects()
  private func relayoutTablesForViewportChange() {
    var changed = false
    for attachment in tableAttachments.allObjects {
      guard let host = attachment.hostView, host.window != nil else { continue }
      host.needsLayout = true
      changed = true
    }
    if changed {
      bumpLayoutRevision()
      onMediaLayout?()
    }
  }

  var submitDraft: (() -> Void)?

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.type == .keyDown, window?.firstResponder === self, isEditable, !hasMarkedText() {
      let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
      // Cmd + Return inside a code block exits below the code block cleanly.
      if (event.keyCode == 36 || event.keyCode == 76), mods == .command {
        if richEditing, exitEditingBlock(repeatKey: event.isARepeat) {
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
      if RichDocument.isCode(storage, at: probe),
        let blockRange = BlockDropResolver.cardRange(at: probe, in: storage, logicalLength: HaruBlockSentinel.logicalLength(of: storage)) {
        if sel != blockRange {
          setSelectedRange(blockRange)
          return
        }
      }
    }
    super.selectAll(sender)
  }

  func editSource(_ object: WritingObject, replacing range: NSRange) {
    guard let storage = textStorage else { return }
    let existing = WritingObject.read(storage, at: range.location) != nil
    let language = object.diagram ? "mermaid-source" : "latex-source"
    let text = storage.string as NSString
    let prefix = range.location > 0 && text.character(at: range.location - 1) != 10 ? "\n" : ""
    let part = NSMutableAttributedString(string: prefix)
    let source = existing ? object.source : ""
    part.append(NSAttributedString(string: source + "\n", attributes: [RichRun.key("fence"): language]))
    var target = range
    if NSMaxRange(range) < text.length, text.character(at: NSMaxRange(range)) == 10 { target.length += 1 }
    applyReplacement(EditorReplacement(target, part, selection: NSRange(
      location: range.location + prefix.utf16.count + source.utf16.count, length: 0)))
    sanitizeTypingAttributes()
  }

  private func exitEditingBlock(
    repeatKey: Bool,
    newParagraph: Bool = true,
    overrideSource: String? = nil,
    resolvedBlock: NSRange? = nil,
    resolvedLanguage: String? = nil
  ) -> Bool {
    guard let storage = textStorage else { return false }
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    guard limit > 0 else { return false }
    let ns = storage.mutableString
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: base)

    func performExit(block: NSRange, value: String) -> Bool {
      if repeatKey { return true }
      if value == "mermaid-source" || value == "latex-source" {
        var source = overrideSource ?? ns.substring(with: block)
        if overrideSource == nil, source.hasSuffix("\n") { source.removeLast() }
        if !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          let object = WritingObject.new(value == "mermaid-source" ? "mermaid" : "latex") {
          let result = NSMutableAttributedString(attributedString: object.replacement(source: source, day: Date()))
          applyReplacement(EditorKeyboard.exitBlock(
            in: storage, block: block, rendering: result,
            newParagraph: newParagraph, bodyAttributes: bodyAttrs))
          sanitizeTypingAttributes()
          return true
        }
        if !newParagraph { return true }
      }
      let patch = EditorKeyboard.exitBlock(
        in: storage, block: block, newParagraph: newParagraph, bodyAttributes: bodyAttrs)
      if patch.content.length == 0 { setSelectedRange(patch.selection) }
      else { applyReplacement(patch) }
      setTypingAttributesIfNeeded(bodyAttrs)
      return true
    }

    if let block = resolvedBlock, let language = resolvedLanguage,
      block.location >= 0, NSMaxRange(block) <= limit
    {
      return performExit(block: block, value: language)
    }

    let caret = min(selectedRange().location, limit)
    let probe: Int
    if caret == limit {
      probe = limit - 1
    } else {
      probe = ns.lineRange(for: NSRange(location: caret, length: 0)).location
    }
    guard probe < limit else { return false }
    for kind in ["fence", "quote"] {
      guard let value = storage.attribute(RichRun.key(kind), at: probe, effectiveRange: nil) as? String,
        let block = BlockDropResolver.cardRange(at: probe, in: storage, logicalLength: limit),
        storage.attribute(RichRun.key("payload"), at: probe, effectiveRange: nil) == nil else { continue }
      return performExit(block: block, value: value)
    }
    return false
  }

  var caretMarkers: Formatting.CaretMarkers?
  func updateMarkers(focused: Bool, force: Bool = false) {
    guard !sourceMode, !hasMarkedText(), let baseFont, let textStorage, let caretMarkers else { return }
    caretMarkers.update(textStorage, base: baseFont, caret: focused ? selectedRange().location : nil, force: force)
    needsDisplay = true
  }
  var suggestionEdit: ((NSRange, String) -> Void)?
  var suggestionKey: ((SuggestionKey) -> Bool)?
  var selectionChanged: (() -> Void)?
  var focusChanged: ((Bool) -> Void)?
  var linkTargets: (() -> [LinkTarget])?
  var linkPlaceholder = "Search or paste URL…"
  var linkPopover: NSPopover?
  var copyParagraphLink: (() -> Void)?
  private var transactions = EditorTransactions()
  /// Single authoritative semantic undo/redo history for this editing session.
  private(set) lazy var editorHistory: EditorHistory = {
    let history = EditorHistory()
    history.projection = projection
    history.replayInView = { [weak self] event, undo in
      guard let self, self.window != nil, let storage = self.textStorage else { return nil }
      guard self.isEditable, !self.hasMarkedText(), !self.sourceMode else { return false }
      return self.replayHistoryEvent(event, isUndo: undo, in: storage)
    }
    return history
  }()
  private lazy var undoBridge: EditorUndoManagerBridge = {
    let bridge = EditorUndoManagerBridge()
    bridge.history = editorHistory
    bridge.onUndo = { [weak self] in self?.performSemanticUndo() }
    bridge.onRedo = { [weak self] in self?.performSemanticRedo() }
    return bridge
  }()
  override var undoManager: UndoManager? {
    allowsUndo ? undoBridge : nil
  }

  struct PendingNativeEdit {
    let range: NSRange
    let removed: NSAttributedString
    let selectionBefore: SelectionBookmark
    let origin: EditOrigin
    let intent: EditIntent
    let policy: HistoryPolicy
    let storageLengthBefore: Int
  }
  var pendingNativeEdit: PendingNativeEdit?
  /// Selection produced by the edit that was just recorded; a selection set to
  /// this exact range is part of the edit, not an explicit movement boundary.
  private var lastEditSelectionAfter: NSRange?
  private var changingMarkedText = false
  private var activeNativeDeleteIntent: EditIntent?
  private var activePasteIntent = false
  private var activeCutIntent = false
  /// Forces the next natively delivered change into an explicit semantic intent
  /// (find/replace drives storage directly after `shouldChangeText`).
  var forcedNativeIntent: (origin: EditOrigin, intent: EditIntent, policy: HistoryPolicy)?

  var documentRevision: UInt64 { transactions.generation }
  var lastTransaction: EditorTransaction? { transactions.last }
  private var unpublished: EditorTransaction?
  private var replaySpan: NSRange?
  private var replayPaintSpan: NSRange?
  private var repaintedReplaySteps: UInt64 = 0
  private var replay: EditorTransactions.Replay? { transactions.replay }

  override func breakUndoCoalescing() {
    editorHistory.closeGroup()
    super.breakUndoCoalescing()
  }

  @objc func undo(_ sender: Any?) {
    performSemanticUndo()
  }

  @objc func redo(_ sender: Any?) {
    performSemanticRedo()
  }

  /// Replays one atomic undo event from `editorHistory`, restoring exact
  /// before-selection and publishing exactly once.
  @discardableResult
  func performSemanticUndo() -> Bool {
    guard allowsUndo, isEditable, !hasMarkedText(), let storage = textStorage else { return false }
    guard let event = editorHistory.performUndo({ [weak self] event in
      self?.replayHistoryEvent(event, isUndo: true, in: storage) ?? false
    }) else { return false }
    _ = event
    return true
  }

  /// Replays one atomic redo event from `editorHistory`, restoring exact
  /// post-edit selection and publishing exactly once.
  @discardableResult
  func performSemanticRedo() -> Bool {
    guard allowsUndo, isEditable, !hasMarkedText(), let storage = textStorage else { return false }
    guard let event = editorHistory.performRedo({ [weak self] event in
      self?.replayHistoryEvent(event, isUndo: false, in: storage) ?? false
    }) else { return false }
    _ = event
    return true
  }

  private func replayHistoryEvent(_ event: HistoryEvent, isUndo: Bool, in storage: NSTextStorage) -> Bool {
    guard let steps = ReplayStep.prepare(event, undo: isUndo, in: storage, projection: projection) else { return false }
    let prior = selectedRange()
    let binding = projection.bindingID
    let accepted = projection.publishReplay(steps, in: storage) {
      applyReplay(steps, event: event, isUndo: isUndo, in: storage)
    }
    if !accepted, binding == projection.bindingID, NSMaxRange(prior) <= storage.length {
      setSelectedRange(prior)
    }
    return accepted
  }

  private func applyReplay(_ steps: [ReplayStep], event: HistoryEvent, isUndo: Bool, in storage: NSTextStorage) -> Bool {
    replaySpan = nil
    replayPaintSpan = nil
    repaintedReplaySteps = 0
    transactions.startSemanticReplay(
      owner: isUndo ? .undo : .redo,
      selection: selectedRange(),
      serial: layoutEditSerial
    )
    applying = true
    for step in steps { applyHistoryOperation(step, in: storage) }
    applying = false

    // Routing already selected the original responder or its replacement.
    let targetBookmark = isUndo ? event.selectionBefore : event.selectionAfter
    let clamped = targetBookmark.clamped(to: HaruBlockSentinel.logicalLength(of: storage))
    defer { selectionCoordinator.replayAnchor = nil }
    restoreHistorySelection(clamped)

    guard let state = transactions.finishSemanticReplay(serial: layoutEditSerial) else {
      replaySpan = nil
      replayPaintSpan = nil
      return false
    }
    preformattedChange = repaintedReplaySteps > 0 && layoutEditSerial == state.serial &+ repaintedReplaySteps
    editedSpan = replaySpan
    replaySpan = nil
    defer { replayPaintSpan = nil }
    didChangeText()

    // Reveal restored selection only when outside the visible viewport.
    if let range = clamped.nsRange, NSMaxRange(range) <= storage.length {
      revealSelectionIfOutsideViewport(range)
    }
    return true
  }

  private func revealSelectionIfOutsideViewport(_ range: NSRange) {
    guard let rect = caretSelectionRect(for: range) else { return }
    let probe = NSRect(x: rect.minX, y: rect.minY, width: max(1, rect.width), height: max(1, rect.height))
    if !visibleRect.insetBy(dx: -1, dy: -1).contains(probe) {
      scrollRangeToVisible(range)
    }
  }

  private func applyHistoryOperation(_ step: ReplayStep, in storage: NSTextStorage) {
    switch step {
    case .replaceText(let targetRange, let replacement, let move):
      projection.stageIdentity(move, at: targetRange.location, in: storage)
      removeTrailingSentinelIfTouchingEOF(targetRange)
      // Coalesced undo can delete adjacent characters before TextKit settles
      // the previous edit. Resolve just the fragment at the deletion boundary
      // so the next invalidation cannot encounter a detached fragment.
      if replacement.length == 0, targetRange.length > 0,
        let layout = textLayoutManager, let content = layout.textContentManager,
        let start = content.location(content.documentRange.location, offsetBy: targetRange.location),
        let end = content.location(start, offsetBy: 1),
        let boundary = NSTextRange(location: start, end: end) {
        layout.ensureLayout(for: boundary)
      }
      storage.replaceCharacters(in: targetRange, with: replacement)
      let newRange = NSRange(location: targetRange.location, length: replacement.length)
      // The storage observer records the character edit (and replay span)
      // once; recording it again here would double-count the inserted length
      // and make redo repaint the whole document.
      transactions.replayChanged()
      if richEditing {
        // Rebind any restored table or render attachments within the replaced span.
        if replacement.length > 0 {
          syncTables(in: newRange)
        }
      }

    case .setAttributes(let attr, let spans):
      let fullRange = attr.range
      storage.beginEditing()
      let emphasis = attr.key == RichRun.key("bold") || attr.key == RichRun.key("italic")
      let repaint = emphasis && baseFont != nil && richEditing
      if repaint, let baseFont {
        for span in spans where NSMaxRange(span.range) <= storage.length {
          Formatting.repaintEmphasis(storage, in: span.range, key: attr.key, base: baseFont, adding: span.value)
        }
      } else {
        storage.removeAttribute(attr.key, range: fullRange)
        for span in spans where NSMaxRange(span.range) <= storage.length {
          if let value = span.value {
            storage.addAttribute(attr.key, value: value, range: span.range)
          }
        }
      }
      storage.endEditing()
      projection.recordAttributes(in: fullRange)
      recordLayoutEdit(old: fullRange, new: fullRange, repainted: repaint)
      if repaint { repaintedReplaySteps &+= 1 }
      transactions.replayChanged()

    case .table(let attachment, let offset, let table):
      writeTablePayloadInternal(table, to: attachment, at: offset, in: storage)
      transactions.replayChanged()

    case .resize(let embed, let offset, let fraction):
      projection.stageResize(embed, at: offset, from: embed.displayFraction, to: fraction)
      embed.displayFraction = min(1, max(0.1, fraction))
      let range = NSRange(location: offset, length: 1)
      projection.invalidateEmbeds()
      recordLayoutEdit(old: range, new: range, repainted: true)
      repaintedReplaySteps &+= 1
      requestAttachmentLayout(embed)
      transactions.replayChanged()
    }
  }

  /// Records a completed attachment resize gesture as a single isolated history event.
  func recordAttachmentResize(
    embed: HaruEmbedAttachment,
    offset: Int,
    previousFraction: Double,
    updatedFraction: Double
  ) {
    guard allowsUndo, updatedFraction != previousFraction,
      let storage = textStorage, offset >= 0, offset < storage.length,
      storage.attribute(.attachment, at: offset, effectiveRange: nil) as? HaruEmbedAttachment === embed else { return }
    projection.bindOccurrences(in: storage)
    let sel = historyBookmark()
    editorHistory.record(
      origin: .userDrag,
      intent: .resizeAttachment,
      policy: .isolate,
      operation: .resizeAttachment(AttachmentResizeChange(
        occurrence: projection.occurrence(of: embed),
        attachmentID: embed.embedID,
        kind: embed.kindRaw,
        mediaKey: embed.mediaKey,
        offset: offset,
        previousFraction: previousFraction,
        updatedFraction: updatedFraction
      )),
      selectionBefore: sel,
      selectionAfter: sel
    )
  }

  func takePublication() -> EditorTransaction? {
    defer { unpublished = nil }
    return unpublished
  }
  var appliedSearchHighlightRanges: [NSRange] = []
  var searchHighlightActiveIndex: Int = 0
  var onDocumentFindAction: ((_ showReplace: Bool) -> Void)?
  var onSearchStep: ((_ backward: Bool) -> Void)?
  var onUseSelectionForFind: (() -> Void)?
  private var suppressEmbedSnap = false

  func bumpDocumentRevision() {
    transactions.reset()
    unpublished = nil
    reconcileSelection()
  }

  /// Incremented whenever formatting or attachment geometry may change the
  /// document's measured height. Selection, hover and scrolling leave it unchanged.
  private(set) var layoutRevision: UInt64 = 0
  func bumpLayoutRevision() {
    preparedCopy = nil
    layoutRevision &+= 1
  }

  /// Visual-only placeholder drawn with the same text origin, font and first-line
  /// paragraph geometry as a typed character. Never part of storage.
  var placeholder: String? {
    didSet {
      if placeholder != oldValue { needsDisplay = true }
    }
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    writingMenu(including: super.menu(for: event))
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

  private func atomicBlock(at index: Int) -> NSRange? {
    guard let storage = textStorage else { return nil }
    return EditorKeyboard.atomicBlock(in: storage, at: index, rich: richEditing)
  }

  private func selectedBlock() -> NSRange? {
    let selection = selectedRange()
    guard selection.length > 0, selectedRanges.count == 1, atomicBlock(at: selection.location) == selection else { return nil }
    return selection
  }

  private func deleteBlock(backwards: Bool) -> Bool {
    guard !sourceMode, isEditable, !hasMarkedText(), selectedRanges.count == 1,
      let storage = textStorage else { return false }
    guard let action = EditorKeyboard.deleteBlock(in: storage, selection: selectedRange(),
      backwards: backwards, rich: richEditing) else { return false }
    switch action {
    case .select(let range): setSelectedRange(range)
    case .remove(let patch):
      applyReplacement(patch)
      sanitizeTypingAttributes()
    }
    return true
  }

  func isEmptyLine(at index: Int) -> Bool {
    let text = string as NSString
    guard index >= 0, index <= text.length else { return false }
    var start = 0, contentsEnd = 0
    text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd,
      for: NSRange(location: index, length: 0))
    return start == contentsEnd || textStorage.map {
      start == HaruBlockSentinel.logicalLength(of: $0) || ListProjection.isEmptyItem(at: index, in: $0)
    } == true
  }

  private func embedOnLine(at pos: Int) -> Int? {
    guard let storage = textStorage else { return nil }
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    guard logicalLen > 0 else { return nil }
    let ns = storage.mutableString
    let clamped = max(0, min(pos, logicalLen))
    // If caret is at EOF right after a newline, it's on its own empty line, not the embed's line.
    if clamped == logicalLen && clamped > 0 && ns.character(at: clamped - 1) == 10 {
      return nil
    }
    let line = ns.lineRange(for: NSRange(location: min(clamped, max(0, logicalLen - 1)), length: 0))
    var found: Int?
    storage.enumerateAttribute(.attachment, in: line) { value, range, stop in
      if let embed = value as? HaruEmbedAttachment, embed.kindRaw != "entity" {
        found = range.location
        stop.pointee = true
      }
    }
    return found
  }

  private func matchesLogicalBody(_ body: String, in storage: NSTextStorage) -> Bool {
    if !HaruBlockSentinel.hasSentinel(in: storage) {
      return storage.mutableString.isEqual(to: body)
    }
    return Writing.sameText(HaruBlockSentinel.logicalString(of: storage), body)
  }

  private func removeTrailingSentinel() {
    guard let storage = textStorage, HaruBlockSentinel.hasSentinel(in: storage) else { return }
    projection.suppressingSentinelChanges = true
    defer { projection.suppressingSentinelChanges = false }
    _ = HaruBlockSentinel.removeIfPresent(in: storage, undoManager: undoManager)
  }

  /// Removes the view-only EOF sentinel ONLY when the incoming edit actually
  /// touches EOF, avoiding offscreen EOF layout invalidation during mid-document edits.
  private func removeTrailingSentinelIfTouchingEOF(_ range: NSRange) {
    guard let storage = textStorage, HaruBlockSentinel.hasSentinel(in: storage) else { return }
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    let effective = range.location == NSNotFound ? selectedRange() : range
    if NSMaxRange(effective) >= logicalLen {
      removeTrailingSentinel()
    }
  }

  private func reconcileTrailingSentinel(invalidatedThroughEOF: Bool = false) {
    guard let storage = textStorage else { return }
    let enabled = richEditing && !sourceMode
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    let caretAtEOF = selectedRange().location >= logicalLen
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    let sentinelHasFence = HaruBlockSentinel.hasSentinel(in: storage)
      && storage.length > 0
      && storage.attribute(RichRun.key("fence"), at: storage.length - 1, effectiveRange: nil) != nil
    let sentinelAttrs = caretAtEOF ? typingAttributes : HaruDocumentTypography.defaultTypingAttributes(base: base)
    projection.suppressingSentinelChanges = true
    let changed: Bool
    do {
      defer { projection.suppressingSentinelChanges = false }
      changed = HaruBlockSentinel.reconcile(
        in: storage,
        enabled: enabled,
        hasMarkedText: hasMarkedText(),
        typingAttributes: sentinelAttrs,
        undoManager: undoManager,
        updateAttributes: caretAtEOF || sentinelHasFence
      )
    }
    if changed {
      // The height cache already incorporates the sentinel length delta
      // when its invalidated slice reaches EOF. A separate style or selection
      // change still needs its own invalidation.
      if !invalidatedThroughEOF { bumpLayoutRevision() }
      let current = selectedRange()
      let clamped = HaruBlockSentinel.clampRange(current, in: storage)
      if clamped != current {
        super.setSelectedRanges([NSValue(range: clamped)], affinity: selectionAffinity, stillSelecting: false)
      }
      if window?.firstResponder === self, clamped.length == 0, !hasMarkedText() {
        ensureInsertionLineLayout()
        if let rect = caretSelectionRect(for: clamped),
          !visibleRect.insetBy(dx: -1, dy: -1).contains(NSRect(x: rect.minX, y: rect.minY, width: 1, height: rect.height))
        {
          if outerDocumentScrollView == nil, enclosingScrollView?.hasVerticalScroller == true,
            let layout = textLayoutManager {
            let needed = ceil(layout.usageBoundsForTextContainer.maxY + 2 * textContainerInset.height)
            if needed > frame.height {
              setFrameSize(NSSize(width: frame.width, height: needed))
            }
          }
          scrollToVisible(rect.insetBy(dx: -2, dy: -2))
        }
      }
    }
  }

  override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    pendingNativeEdit = nil
    if !hasMarkedText(), let storage = textStorage {
      let range = replacementRange.location == NSNotFound ? self.selectedRange() : replacementRange
      let clamped = HaruBlockSentinel.clampRange(range, in: storage)
      if richEditing, !sourceMode, !ListProjection.permitsNativeEdit(clamped, in: storage) { return }
      // TextKit may estimate a cold interior line several viewports away
      // after an attachment edit. Resolve its prefix before the input client
      // requests a scroll. Normal on-screen typing does no prefix layout.
      if usesViewportSizing, !estimatesDocumentHeight, outerDocumentScrollView != nil,
        clamped.length == 0, clamped.location < storage.length, visibleRect.height > 0,
        let caret = caretSelectionRect(for: clamped),
        caret.minY > visibleRect.maxY + visibleRect.height || caret.maxY < visibleRect.minY - visibleRect.height,
        let layout = textLayoutManager, let manager = layout.textContentManager,
        let end = manager.location(manager.documentRange.location, offsetBy: clamped.location),
        let prefix = NSTextRange(location: manager.documentRange.location, end: end) {
        layout.ensureLayout(for: prefix)
      }
      projection.beginComposition(in: storage, range: clamped, selection: historyBookmark())
    }
    removeTrailingSentinelIfTouchingEOF(replacementRange)
    let nested = changingMarkedText
    changingMarkedText = true
    super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
    changingMarkedText = nested
    settleComposition()
    hoveredMoveTarget = nil
    hideUnifiedGutter(animated: false)
  }

  func finishCompositionForHandoff() {
    if hasMarkedText() { unmarkText() }
  }

  override func unmarkText() {
    let nested = changingMarkedText
    changingMarkedText = true
    super.unmarkText()
    changingMarkedText = nested
    settleComposition()
  }

  // AppKit can unmark inside insertText, with or without didChangeText.
  // Publish only when the outermost native call has settled.
  private func settleComposition() {
    guard !changingMarkedText, projection.session.composition.isComposing, let storage = textStorage else { return }
    if hasMarkedText() {
      projection.updateComposition(in: storage, marked: markedRange())
      return
    }
    projection.finishComposition(in: storage) { operation, selection in
      transactions.begin(operation.range, owner: .native, origin: .userKeyboard, intent: .composition, policy: .isolate)
      if allowsUndo, !projection.compositionConflicted {
        editorHistory.record(origin: .userKeyboard, intent: .composition, policy: .isolate,
          operation: .replaceText(operation), selectionBefore: selection, selectionAfter: historyBookmark(), awaitingPublication: true)
      }
      editedSpan = operation.insertedRange
      didChangeText()
    }
    reconcileTrailingSentinel()
    reconcileSelection()
    refreshUnifiedGutter()
  }

  override func setSelectedRanges(
    _ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting stillSelectingFlag: Bool
  ) {
    guard projection.session.composition.shouldReconcileSelection else {
      super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelectingFlag)
      return
    }
    let prior = selectedRange()
    var clamped = textStorage.map { HaruBlockSentinel.clampRanges(ranges, in: $0) } ?? ranges
    if richEditing, !sourceMode, !applying, !hasMarkedText(), pendingNativeEdit == nil,
      let storage = textStorage {
      clamped = clamped.map { value in
        NSValue(range: ListProjection.protectedSelection(value.rangeValue, previous: prior, in: storage))
      }
    }
    let nested = selectionCoordinator.normalizing
    selectionCoordinator.normalizing = true
    super.setSelectedRanges(clamped, affinity: affinity, stillSelecting: stillSelectingFlag)
    selectionCoordinator.normalizing = nested
    guard !nested else { return }
    let generation = selectionCoordinator.generation
    transactions.selectionChanged(to: singleCaret ? selectedRange() : nil)
    selectionCoordinator.trackingNative = stillSelectingFlag
    reconcileSelection()
    guard selectionCoordinator.generation != generation else { return }
    if !applying && !editorHistory.isReplaying && !hasMarkedText() && !stillSelectingFlag && pendingNativeEdit == nil {
      let next = selectedRange()
      if next != prior, next != lastEditSelectionAfter {
        editorHistory.noteSelectionBoundary()
      }
    }
    if !selectionCoordinator.tracking && !hasMarkedText() {
      prepareSelectedDocument()
      if richEditing { sanitizeTypingAttributes() }
    }
    refreshUnifiedGutter()
  }

  private var savedTextBehavior: (spell: Bool, autocorr: Bool, replacement: Bool)?
  private var codeHoverTrackingArea: NSTrackingArea?
  private let codeDropdown = EditorDropdown()
  private var hoveredCodeBlockRange: NSRange?
  private enum BlockControl {
    case code(String), source(String), preview(WritingObject), quote(String)
  }
  private var hoveredControl: BlockControl?
  private var codeOverlayBar: NSView?
  private var codeLanguageButton: NSButton?
  private var codeCopyButton: NSButton?
  private var codeMoreButton: NSButton?
  private var codeCopiedResetWork: DispatchWorkItem?

  /// Assigns `typingAttributes` only when the resulting dictionary actually differs,
  /// avoiding redundant AppKit typing-attribute notifications during ordinary typing.
  private func setTypingAttributesIfNeeded(_ desired: [NSAttributedString.Key: Any]) {
    if NSDictionary(dictionary: typingAttributes).isEqual(to: desired) { return }
    typingAttributes = desired
  }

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
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    guard logicalLen > 0 else {
      setTypingAttributesIfNeeded(clean)
      return
    }
    if case .code(let lang) = context {
      setTypingAttributesIfNeeded(codeTypingAttributes(language: lang, in: storage, at: sel.location, base: base))
      return
    }

    let loc = min(max(0, sel.location), logicalLen)
    let ns = storage.mutableString
    let prevIsAttachment = loc > 0 && ns.character(at: loc - 1) == 0xFFFC
    let nextIsAttachment = loc < logicalLen && ns.character(at: loc) == 0xFFFC
    let isEmptyParagraph: Bool = {
      if loc == logicalLen {
        return loc == 0 || ns.character(at: loc - 1) == 10
      }
      let line = ns.lineRange(for: NSRange(location: loc, length: 0))
      let clampedEnd = min(NSMaxRange(line), logicalLen)
      let end = clampedEnd > line.location && ns.character(at: clampedEnd - 1) == 10
        ? clampedEnd - 1 : clampedEnd
      return line.location >= end
    }()

    // Before/after an attachment or on an empty body paragraph: always reset to
    // canonical body attributes with no inherited attachment or block attributes.
    if sel.length == 0 && (prevIsAttachment || nextIsAttachment || (isEmptyParagraph && context == .body)) {
      setTypingAttributesIfNeeded(clean)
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
    next.removeValue(forKey: RichRun.key("blockId"))

    switch context {
    case .body, .list:
      next.removeValue(forKey: RichRun.key("heading"))
      next.removeValue(forKey: RichRun.key("quote"))
      next[.paragraphStyle] = HaruDocumentTypography.insertionStyle(in: storage, at: loc, context: context, base: base)
      if next[.foregroundColor] == nil { next[.foregroundColor] = clean[.foregroundColor] }
      next[.font] = normalizedBodyFont(from: next[.font] as? EditorFont, base: base)
    case .heading(let level):
      next.removeValue(forKey: RichRun.key("quote"))
      next[RichRun.key("heading")] = String(level)
      next[.font] = HaruDocumentTypography.headingFont(level: level, base: base)
      if next[.foregroundColor] == nil { next[.foregroundColor] = clean[.foregroundColor] }
    case .quote:
      next.removeValue(forKey: RichRun.key("heading"))
      let start = ns.lineRange(for: sel).location
      if start < storage.length {
        next[RichRun.key("quote")] = storage.attribute(RichRun.key("quote"), at: start, effectiveRange: nil)
        next[.paragraphStyle] = storage.attribute(.paragraphStyle, at: start, effectiveRange: nil)
        if let blockId = storage.attribute(RichRun.key("blockId"), at: start, effectiveRange: nil) as? String {
          next[RichRun.key("blockId")] = blockId
        }
      }
      next[.font] = normalizedBodyFont(from: next[.font] as? EditorFont, base: base)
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

    setTypingAttributesIfNeeded(next)
  }

  /// Ensures ordinary body/list/quote contexts never inherit heading sizes, table sizes,
  /// or monospace metrics into the caret or newly typed text, while keeping valid
  /// body-sized inline bold/italic toggles intact.
  private func normalizedBodyFont(from current: EditorFont?, base: EditorFont) -> EditorFont {
    guard let current else { return base }
    if abs(current.pointSize - base.pointSize) > 0.25 { return base }
    if current.fontDescriptor.symbolicTraits.contains(.monoSpace) { return base }
    return current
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
    let blockId = storage.length > 0
      ? storage.attribute(RichRun.key("blockId"), at: probe, effectiveRange: nil) as? String
      : nil
    let ns = storage.string as NSString
    // The painted gutter already knows the number of digits. Reuse its width
    // instead of walking the entire fence on every selection change.
    if storage.length > 0, let digits = storage.attribute(Formatting.codeBlockDigits, at: probe, effectiveRange: nil) as? Int {
      return HaruDocumentTypography.codeTypingAttributes(language: language, base: base,
        lineCount: Int(pow(10.0, Double(min(9, max(0, digits - 1))))),
        firstLine: ns.lineRange(for: NSRange(location: loc, length: 0)).location <= block.location,
        blockId: blockId)
    }
    // Count logical lines in a new block before its first paint.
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
      firstLine: probeLineStart <= block.location, blockId: blockId)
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
    selectionCoordinator.reconcile(self, focused: true)
    focusChanged?(true)
    refreshUnifiedGutter()
    return true
  }
  override func resignFirstResponder() -> Bool {
    guard super.resignFirstResponder() else { return false }
    updateMarkers(focused: false)
    selectionCoordinator.reconcile(self, focused: false)
    focusChanged?(false)
    if hoveredMoveTarget == nil { hideUnifiedGutter(animated: false) }
    return true
  }
  /// Section folding is derived presentation state: collapse identity lives in
  /// `VisibilityState`, never in document content or offset reconciliation.
  private(set) var folds: [Int: Writing.Fold] = [:]

  @discardableResult func revealFold(containing range: NSRange) -> Bool {
    guard let storage = textStorage else { return false }
    let ns = storage.string as NSString
    var changed = false
    for fold in folds.values where range.location < fold.end && NSMaxRange(range) > fold.header {
      let line = SectionEditing.lineRange(in: ns, at: fold.header)
      guard let ref = SectionEditing.lineRef(in: storage, line: line), !ref.id.isEmpty,
        projection.session.visibility.isDisclosureCollapsed(ref.id) else { continue }
      projection.session.visibility.setDisclosureCollapsed(ref.id, false)
      changed = true
    }
    guard changed else { return false }
    projection.session.rebuildProjection()
    refreshFolds()
    return true
  }
  func textContentManager(
    _ manager: NSTextContentManager, shouldEnumerate element: NSTextElement,
    options: NSTextContentManager.EnumerationOptions
  ) -> Bool {
    guard !folds.isEmpty, let range = element.elementRange else { return true }
    let at = manager.offset(from: manager.documentRange.location, to: range.location)
    return !folds.values.contains { $0.start <= at && at < $0.end }
  }
  func toggleDisclosure(at index: Int) -> Bool {
    guard !sourceMode, !hasMarkedText(), textLayoutManager?.textContentManager != nil,
      let storage = textStorage, storage.length > 0 else { return false }
    let ns = string as NSString
    guard index >= 0, index <= ns.length else { return false }
    let line = SectionEditing.lineRange(in: ns, at: index)
    guard let ref = SectionEditing.lineRef(in: storage, line: line), !ref.id.isEmpty else {
      return false
    }
    let collapsed = projection.session.visibility.toggleDisclosure(ref.id)
    if collapsed { setSelectedRange(NSRange(location: line.location, length: 0)) }
    projection.session.rebuildProjection()
    refreshFolds()
    return true
  }
  func unfold() {
    guard !projection.session.visibility.collapsedDisclosureIDs.isEmpty || !folds.isEmpty else {
      return
    }
    projection.session.visibility.expandAllDisclosures()
    projection.session.rebuildProjection()
    refreshFolds()
  }
  private func refreshFolds() {
    guard let storage = textStorage else {
      folds = [:]
      return
    }
    let ns = storage.string as NSString
    let collapsed = projection.session.visibility.collapsedDisclosureIDs
    var next: [Int: Writing.Fold] = [:]
    if !collapsed.isEmpty, ns.length > 0 {
      var cursor = 0
      while cursor < ns.length {
        let line = ns.lineRange(for: NSRange(location: cursor, length: 0))
        if let ref = SectionEditing.lineRef(in: storage, line: line), !ref.id.isEmpty,
          collapsed.contains(ref.id)
        {
          var end = NSMaxRange(line)
          var probe = end
          while probe < ns.length {
            let nextLine = ns.lineRange(for: NSRange(location: probe, length: 0))
            guard let nextRef = SectionEditing.lineRef(in: storage, line: nextLine),
              nextRef.depth > ref.depth else { break }
            end = NSMaxRange(nextLine)
            probe = end
          }
          if end > NSMaxRange(line) {
            next[line.location] = Writing.Fold(
              header: line.location, start: NSMaxRange(line), end: end)
          }
        }
        cursor = NSMaxRange(line)
      }
    }
    folds = next
    guard let layout = textLayoutManager, let manager = layout.textContentManager else { return }
    if folds.isEmpty {
      if manager.delegate === self { manager.delegate = nil }
    } else {
      manager.delegate = self
    }
    manager.performEditingTransaction { layout.invalidateLayout(for: manager.documentRange) }
    if let viewport = layout.textViewportLayoutController.viewportRange {
      layout.ensureLayout(for: viewport)
    }
    needsDisplay = true
  }

  var inlineFile: ((String) -> Data?)?
  var makeAttachment: ((String) -> HaruEmbedAttachment?)?
  var describeAttachment: ((String) -> HaruEmbedDescriptor?)?

  func documentEmbeds() -> [DocumentEmbed] {
    guard let storage = textStorage else { return [] }
    return projection.embeds(in: storage)
  }

  func currentEmbeds() -> [(Int, String)] {
    documentEmbeds().map { ($0.offset, $0.id) }
  }

  var onMediaLayout: (() -> Void)?
  private final class MoveInsertionGuideView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
      NSColor.controlAccentColor.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 1.5, yRadius: 1.5).fill()
    }
  }

  private var insertionGuide: NSView?
  var movesHeadingSections = true

  private final class BlockPreview: NSImageView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
  }
  private var blockPreview: (view: BlockPreview, offset: NSPoint)?
  private enum ActiveMoveSource {
    case media(HaruEmbedAttachment)
    case structural(NSRange)
  }
  /// A semantic-range candidate for contextual structural movement. `blockRange`
  /// is the node's own visible block; `moveRange` additionally includes nested
  /// descendants (list subtrees) or the complete logical heading section.
  struct StructuralMoveTarget: Equatable {
    let source: BlockSchema.StructuralDragSource
    let blockRange: NSRange
    let moveRange: NSRange
    let moveUnit: BlockSchema.MoveUnit
  }
  private var activeMoveSource: ActiveMoveSource?
  private var moveAutoScrollTimer: Timer?
  private var moveMonitor: Any?
  private weak var moveWindow: NSWindow?
  private var trackingMove: Bool { moveMonitor != nil }
  private var moveRevision: UInt64?
  private var hoveredMoveTarget: StructuralMoveTarget?
  private var moveHandleView: EditorGutterView?
  private var gutterHasTarget = false
  private var gutterRefreshPending = false
  var unifiedGutterEnabled = false {
    didSet {
      if unifiedGutterEnabled, textContainerInset.width < 28 {
        textContainerInset = NSSize(width: 28, height: textContainerInset.height)
        needsLayout = true
      }
      refreshUnifiedGutter()
    }
  }

  /// Frame of the visible contextual move handle, or `nil` when hidden.
  var contextualMoveHandleFrame: NSRect? {
    guard gutterHasTarget, let handle = moveHandleView, !handle.isHidden, activeMoveSource == nil else { return nil }
    return handle.frame
  }

  var contextualGutterMode: EditorGutterView.Mode? {
    guard gutterHasTarget, let handle = moveHandleView, !handle.isHidden else { return nil }
    return handle.mode
  }

  /// Currently hovered semantic movement source (for tests and tooling).
  var contextualMoveSource: BlockSchema.StructuralDragSource? { hoveredMoveTarget?.source }

  /// Full native range a drag of the hovered handle would move (section/subtree/node).
  var contextualMoveRange: NSRange? { hoveredMoveTarget?.moveRange }

  private func wireMedia(_ embed: HaruEmbedAttachment) {
    if embed.kindRaw == "bookmark" {
      embed.restoreLink = { [weak self, weak embed] url, label in
        guard let self, let embed, isEditable, !hasMarkedText(), let storage = textStorage,
          let slot = documentEmbeds().first(where: {
            $0.id == embed.embedID && $0.offset < storage.length &&
              storage.attribute(.attachment, at: $0.offset, effectiveRange: nil) as? HaruEmbedAttachment === embed
          }) else { return }
        let text = NSAttributedString(string: label, attributes: [RichRun.key("url"): url.absoluteString])
        replaceRich(NSRange(location: slot.offset, length: 1), with: text)
        sanitizeTypingAttributes()
      }
    }
    guard ["image", "video", "pdf", "bookmark"].contains(embed.kindRaw) else { return }
    embed.onReflow = { [weak self, weak embed] in
      guard let embed else { return }
      (embed.attachmentContent as? MediaPreviewContainer)?.placeCard()
      self?.requestAttachmentLayout(embed)
    }
    guard embed.kindRaw == "image" || embed.kindRaw == "video" else { return }
    embed.onMove = { [weak self, weak embed] image, windowPoint, finished in
      guard let self, let embed else { return }
      trackMove(embed, image: image, windowPoint: windowPoint, finished: finished)
    }
    guard let storage = textStorage else { return }
    projection.wireResize(embed, in: storage, generation: { [weak self] in
      guard let self, isEditable, !hasMarkedText(), window?.interaction.permits(.activate, self) != false else { return nil }
      return documentRevision
    }) { [weak self] embed, offset, old, new in
      guard let self, !applying else { return false }
      guard projection.publishCommand({
        self.beginCommand(origin: .userDrag, intent: .resizeAttachment)
        defer { self.endCommand() }
        embed.displayFraction = new
        self.projection.stageResize(embed, at: offset, from: old, to: new)
        self.editedSpan = NSRange(location: offset, length: 1)
        self.preformattedChange = true
        self.didChangeText()
      }) else { return false }
      recordAttachmentResize(embed: embed, offset: offset, previousFraction: old, updatedFraction: new)
      return true
    }
  }

  private func attachmentOffset(_ attachment: NSTextAttachment) -> Int? {
    if let table = attachment as? HaruTableAttachment { return tableOffset(for: table) }
    guard let embed = attachment as? HaruEmbedAttachment, let storage = textStorage else { return nil }
    var found: Int?
    for slot in documentEmbeds() where slot.id == embed.embedID && slot.offset < storage.length {
      guard storage.attribute(.attachment, at: slot.offset, effectiveRange: nil) as? NSTextAttachment === embed
        else { continue }
      guard found == nil else { return nil }
      found = slot.offset
    }
    return found
  }

  private final class MeasuredAttachment {
    let proposal: AttachmentProposal
    let height: CGFloat
    init(_ proposal: AttachmentProposal, _ measurement: AttachmentMeasurement) {
      self.proposal = proposal
      height = measurement.reserved.height
    }
  }
  private let attachmentSizes = NSMapTable<NSTextAttachment, MeasuredAttachment>(
    keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
  private let pendingAttachments = NSHashTable<NSTextAttachment>(options: [.weakMemory, .objectPointerPersonality])
  private var attachmentLayoutScheduled = false

  func measuredAttachment(_ attachment: NSTextAttachment, proposal: AttachmentProposal,
    measurement: AttachmentMeasurement) {
    attachmentSizes.setObject(MeasuredAttachment(proposal, measurement), forKey: attachment)
  }

  // A renderer can ask for reflow while TextKit is measuring. Invalidate only
  // after that pass, resolving each surviving native occurrence at flush time.
  private func requestAttachmentLayout(_ attachment: NSTextAttachment) {
    pendingAttachments.add(attachment)
    guard !attachmentLayoutScheduled else { return }
    attachmentLayoutScheduled = true
    bumpLayoutRevision()
    DispatchQueue.main.async { [weak self] in self?.flushAttachmentLayout() }
  }

  func flushAttachmentLayout() {
    guard attachmentLayoutScheduled else { return }
    let pending = pendingAttachments.allObjects
    pendingAttachments.removeAllObjects()
    attachmentLayoutScheduled = false
    let targets = pending.compactMap { attachment in
      attachmentOffset(attachment).map { (attachment, NSRange(location: $0, length: 1)) }
    }
    guard !targets.isEmpty else { return }
    let scroll = activeDocumentScrollView()
    var anchor: (range: NSRange, y: CGFloat)?
    if scroll != nil, visibleRect.minY > 0, scrollSettleDelay == 0 {
      let offset = characterIndexForInsertion(at: NSPoint(x: visibleRect.minX + 1, y: visibleRect.minY + 1))
      let range = NSRange(location: offset, length: 0)
      if offset != NSNotFound, targets.contains(where: { $0.1.location < offset }),
        let rect = geometry.caretSelectionRect(for: range) { anchor = (range, rect.minY) }
    }
    var heightChanged = false
    for (attachment, range) in targets {
      if let previous = attachmentSizes.object(forKey: attachment),
        let renderer = attachment as? any NativeAttachmentMeasurer {
        let next = renderer.measureAttachment(previous.proposal)
        heightChanged = heightChanged || previous.height != next.reserved.height
        measuredAttachment(attachment, proposal: previous.proposal, measurement: next)
      } else {
        heightChanged = true
      }
      invalidateLayout(for: range)
    }
    needsLayout = true
    if heightChanged { onMediaLayout?() }
    if heightChanged, let anchor, let scroll, let rect = geometry.caretSelectionRect(for: anchor.range) {
      let clip = scroll.contentView
      var bounds = clip.bounds
      bounds.origin.y += rect.minY - anchor.y
      clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
      scroll.reflectScrolledClipView(clip)
    }
  }

  private func activeDocumentScrollView() -> NSScrollView? {
    if let outer = outerDocumentScrollView { return outer }
    if let scroll = enclosingScrollView, scroll.documentView === self { return scroll }
    return HaruDocumentScrollCoordinator.parentDocumentScrollView(for: self)
  }

  private func endMoveDrag() {
    moveAutoScrollTimer?.invalidate()
    moveAutoScrollTimer = nil
    blockPreview?.view.removeFromSuperview()
    blockPreview = nil
    insertionGuide?.removeFromSuperview()
    insertionGuide = nil
    activeMoveSource = nil
    moveRevision = nil
    if let monitor = moveMonitor {
      NSEvent.removeMonitor(monitor)
      moveMonitor = nil
      NSCursor.pop()
      moveWindow?.interaction.drag(false)
      moveWindow = nil
    }
    moveHandleView?.isHidden = true
    hoveredMoveTarget = nil
  }

  private func beginMoveDrag() {
    let guide = MoveInsertionGuideView()
    guide.wantsLayer = true
    guide.isHidden = true
    addSubview(guide, positioned: .above, relativeTo: nil)
    guide.layer?.zPosition = 9999
    insertionGuide = guide
    if moveAutoScrollTimer == nil {
      let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.tickMoveAutoScroll() }
      }
      RunLoop.main.add(timer, forMode: .common)
      moveAutoScrollTimer = timer
    }
  }

  /// Expand partial endpoints to whole blocks. Dragging outside the selection
  /// retains the usual single node, list subtree or heading section behavior.
  private func dragRange(for target: StructuralMoveTarget) -> NSRange {
    let selection = selectedRange()
    guard let storage = textStorage, selection.length > 0,
      NSIntersectionRange(selection, target.blockRange).length > 0 else { return target.moveRange }
    let length = HaruBlockSentinel.logicalLength(of: storage)
    let text = storage.mutableString
    func endpoint(_ offset: Int) -> NSRange {
      structuralMoveTarget(at: offset, in: storage)?.blockRange
        ?? BlockDropResolver.logicalLineRange(at: offset, in: text, logicalLength: length)
    }
    let range = NSUnionRange(endpoint(selection.location), endpoint(min(NSMaxRange(selection), length) - 1))
    return range == target.blockRange ? target.moveRange : range
  }

  private func startStructuralDrag(_ target: StructuralMoveTarget, event: NSEvent, press: NSPoint) {
    let range = dragRange(for: target)
    guard isEditable, !hasMarkedText(), window?.interaction.permits(.activate, self) == true,
      let host = window?.contentView,
      let (image, rect) = structuralPreview(for: range) else { return }
    // Keep the snapshot in window coordinates so AppKit cannot resize, shadow
    // or animate it. Scrolling moves the document underneath the pointer.
    let preview = BlockPreview(frame: geometry.coordinates.convert(rect, to: host))
    preview.imageScaling = .scaleNone
    preview.image = image
    let start = host.convert(press, from: nil)
    blockPreview = (preview, NSPoint(x: preview.frame.minX - start.x, y: preview.frame.minY - start.y))
    host.addSubview(preview, positioned: .above, relativeTo: nil)
    beginLocalMove(.structural(range), at: event.locationInWindow)
  }

  private func positionBlockPreview(at windowPoint: NSPoint) {
    guard let (preview, offset) = blockPreview, let host = preview.superview else { return }
    let point = host.convert(windowPoint, from: nil)
    preview.setFrameOrigin(NSPoint(x: round(point.x + offset.x), y: round(point.y + offset.y)))
  }

  // Reordering never leaves this editor. Track the original pointer through
  // mouse-up even if scrolling recycles the attachment or hides the grip.
  private func beginLocalMove(_ source: ActiveMoveSource, at point: NSPoint) {
    guard let window, isEditable, !hasMarkedText(), window.interaction.permits(.beginDrag, self) else {
      endMoveDrag()
      return
    }
    activeMoveSource = source
    moveWindow = window
    moveRevision = documentRevision
    moveMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp, .keyDown, .leftMouseDown]) {
      [weak self] event in
      guard let self else { return event }
      if event.type == .keyDown {
        if event.keyCode == 53 { self.endMoveDrag() }
        return nil
      }
      guard event.window === self.moveWindow, event.type != .leftMouseDown else {
        self.endMoveDrag()
        return event
      }
      if event.type == .leftMouseUp {
        self.finishMoveDrag(windowPoint: event.locationInWindow)
        return event
      }
      self.positionBlockPreview(at: event.locationInWindow)
      return nil
    }
    NSCursor.closedHand.push()
    window.interaction.drag(true)
    beginMoveDrag()
    updateMovePointer(at: point)
  }

  private func updateMovePointer(at point: NSPoint) {
    NSCursor.closedHand.set()
    positionBlockPreview(at: point)
    updateMoveGuide(sourceBlock: currentMoveSourceBlock(), at: geometry.coordinates.local(fromWindow: point))
  }

  private func finishMoveDrag(windowPoint: CGPoint) {
    guard let source = activeMoveSource, moveRevision == documentRevision,
      window?.interaction.permits(.receiveDrop, self) == true else {
      endMoveDrag()
      return
    }
    let point = geometry.coordinates.local(fromWindow: windowPoint)
    let sourceBlock = currentMoveSourceBlock()
    let gap = updateMoveGuide(sourceBlock: sourceBlock, at: point)
    let inBounds: Bool
    if let scroll = activeDocumentScrollView() {
      let ptInScroll = scroll.convert(windowPoint, from: nil)
      inBounds = scroll.bounds.insetBy(dx: -48, dy: -48).contains(ptInScroll)
    } else {
      inBounds = visibleRect.insetBy(dx: -48, dy: -48).contains(point)
    }
    endMoveDrag()
    guard let gap, inBounds else { return }
    switch source {
    case .media(let embed):
      moveBlock(embed, to: gap.insertionOffset)
    case .structural(let range):
      moveEmbeddedRange(range, to: gap.insertionOffset)
    }
  }

  private func tickMoveAutoScroll() {
    guard activeMoveSource != nil, let window else {
      endMoveDrag()
      return
    }
    let windowPoint = window.mouseLocationOutsideOfEventStream
    if let scroll = activeDocumentScrollView() {
      let clip = scroll.contentView
      let ptInClip = clip.convert(windowPoint, from: nil)
      let delta = BlockDropResolver.autoScrollDelta(
        pointerYInClip: ptInClip.y - clip.bounds.minY,
        clipHeight: clip.bounds.height,
        isFlipped: clip.isFlipped
      )
      if delta != 0 {
        var target = clip.bounds
        target.origin.y += clip.isFlipped ? delta : -delta
        let constrained = clip.constrainBoundsRect(target)
        if abs(constrained.minY - clip.bounds.minY) > 0.25 {
          clip.scroll(to: constrained.origin)
          scroll.reflectScrolledClipView(clip)
        }
      }
    }
    updateMovePointer(at: windowPoint)
  }

  private func currentMoveSourceBlock() -> NSRange {
    switch activeMoveSource {
    case .structural(let range):
      return range
    case .media(let embed):
      guard let storage = textStorage else { return NSRange(location: NSNotFound, length: 0) }
      let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
      guard let offset = currentEmbeds().first(where: {
        $0.0 < logicalLen && storage.attribute(.attachment, at: $0.0, effectiveRange: nil) as? HaruEmbedAttachment === embed
      })?.0 else { return NSRange(location: NSNotFound, length: 0) }
      let text = storage.mutableString
      let rawLine = text.lineRange(for: NSRange(location: offset, length: 1))
      return NSRange(location: rawLine.location, length: min(NSMaxRange(rawLine), logicalLen) - rawLine.location)
    case .none:
      return NSRange(location: NSNotFound, length: 0)
    }
  }

  @discardableResult
  private func updateMoveGuide(sourceBlock: NSRange, at point: CGPoint) -> BlockDropResolver.DropGap? {
    guard isEditable, !hasMarkedText(), window != nil, let storage = textStorage else {
      insertionGuide?.isHidden = true
      return nil
    }
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    // Resolve all visible midpoints against one layout pass. A later fragment
    // can otherwise shift when TextKit settles preceding paragraph spacing.
    let viewport = visibleRect.insetBy(dx: 0, dy: -160)
    textLayoutManager?.ensureLayout(for: geometry.coordinates.containerRect(viewport))
    let visibleBand = visibleTextRange(for: viewport)
    let gap = BlockDropResolver.resolveDropGap(
      at: point.y,
      sourceBlock: sourceBlock,
      in: storage,
      logicalLength: logicalLen, visibleRange: visibleBand,
      rectForRange: { [geometry] range in
        guard NSIntersectionRange(range, visibleBand).length > 0 else { return nil }
        return geometry.blockBounds(for: range, ensureLayout: false)
      }
    )

    if let gap {
      let pad = textContainer?.lineFragmentPadding ?? 0
      let guideX = textContainerOrigin.x + pad
      let containerWidth = (textContainer?.size.width ?? bounds.width) - pad * 2
      let maxGuideWidth = max(24, bounds.width - guideX - pad)
      let guideWidth = min(maxGuideWidth, max(24, containerWidth))
      let guideY = min(max(2, gap.guideY), max(2, bounds.height - 2))
      insertionGuide?.isHidden = false
      insertionGuide?.frame = NSRect(x: guideX, y: guideY - 1.5, width: guideWidth, height: 3)
      insertionGuide?.needsDisplay = true
    } else {
      insertionGuide?.isHidden = true
    }
    return gap
  }

  private func trackMove(_ embed: HaruEmbedAttachment, image: CGImage?, windowPoint: CGPoint, finished: Bool) {
    guard isEditable, !hasMarkedText(), window != nil else {
      if finished { endMoveDrag() }
      return
    }
    if finished {
      if case .media(let active) = activeMoveSource, active === embed { finishMoveDrag(windowPoint: windowPoint) }
      return
    }
    guard !trackingMove, let host = window?.contentView else { return }
    if let presentation = embed.attachmentPresentation, presentation.editor === self {
      presentation.select()
    } else {
      selectEmbed(id: embed.embedID)
    }
    if let image {
      let scale = min(1, 320 / CGFloat(image.width), 180 / CGFloat(image.height))
      let size = NSSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
      let preview = BlockPreview(frame: NSRect(origin: .zero, size: size))
      preview.image = NSImage(cgImage: image, size: size)
      blockPreview = (preview, NSPoint(x: -size.width / 2, y: -size.height / 2))
      host.addSubview(preview, positioned: .above, relativeTo: nil)
    }
    beginLocalMove(.media(embed), at: windowPoint)
  }

  /// Internal structural range-move primitive shared by embedded objects, paragraph
  /// handles, list-item subtrees, and complete heading sections. Commits one
  /// isolated history transaction and never reconstructs the surrounding document.
  func moveEmbeddedRange(_ blockRange: NSRange, to destination: Int) {
    guard isEditable, !hasMarkedText(), let storage = textStorage else { return }
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    let nlAttrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
    guard let patch = BlockDropResolver.planMoveBlock(
      sourceBlock: blockRange,
      to: destination,
      in: storage,
      logicalLength: logicalLen,
      newlineAttributes: nlAttrs
    ) else { return }
    applyReplacement(patch, origin: .userDrag, intent: .moveBlock, policy: .isolate)
  }

  func moveBlock(_ embed: HaruEmbedAttachment, to destination: Int) {
    guard isEditable, !hasMarkedText(), let storage = textStorage else { return }
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    guard let offset = currentEmbeds().first(where: {
      $0.0 < logicalLen && storage.attribute(.attachment, at: $0.0, effectiveRange: nil) as? HaruEmbedAttachment === embed
    })?.0 else { return }
    let source = storage.mutableString
    let rawBlock = source.lineRange(for: NSRange(location: offset, length: 1))
    let block = NSRange(location: rawBlock.location, length: min(NSMaxRange(rawBlock), logicalLen) - rawBlock.location)
    guard source.substring(with: block).trimmingCharacters(in: .newlines) == "\u{fffc}" else { return }
    moveEmbeddedRange(block, to: destination)
  }

  // MARK: - Contextual structural hover handle (Linear-style, single reusable overlay)

  private func ensureMoveHandle() -> EditorGutterView {
    if let existing = moveHandleView { return existing }
    let handle = EditorGutterView(frame: .zero)
    handle.onInsert = { [weak self] in self?.insertBlockAtCaret() }
    handle.wantsLayer = true
    handle.isHidden = true
    handle.onActivate = { [weak self] event, press in
      guard let self else { return }
      if let target = self.hoveredMoveTarget { self.startStructuralDrag(target, event: event, press: press) }

    }
    addSubview(handle)
    moveHandleView = handle
    return handle
  }

  private func hideMoveHandle() {
    hoveredMoveTarget = nil
    refreshUnifiedGutter()
  }

  private func showMoveHandle(for target: StructuralMoveTarget, firstLine: EditorGeometry.VisualLine) {
    let changed = hoveredMoveTarget.map { $0.blockRange.location != target.blockRange.location } ?? false
    hoveredMoveTarget = target
    refreshUnifiedGutter(moveCenterY: firstLine.bounds.midY, hoverChanged: changed)
  }

  private func insertBlockAtCaret() {
    let range = selectedRange()
    guard isEditable, !sourceMode, !hasMarkedText(), window?.interaction.permits(.activate, self) == true,
      range.length == 0,
      !insideCode(range.location),
      isEmptyLine(at: range.location) else { return }
    window?.makeFirstResponder(self)
    insertText("/", replacementRange: range)
  }

  private var refreshingGutter = false
  private func refreshUnifiedGutter(moveCenterY: CGFloat? = nil, hoverChanged: Bool = false) {
    guard !refreshingGutter else { return }
    refreshingGutter = true
    defer { refreshingGutter = false }
    if trackingMove, !hasMarkedText(), window?.interaction.permits(.receiveDrop, self) == true { return }
    guard unifiedGutterEnabled, let window, isEditable, richEditing, !sourceMode, !hasMarkedText(),
      activeMoveSource == nil, window.interaction.permits(.activate, self) else {
      hideUnifiedGutter(animated: false)
      return
    }
    let range = selectedRange()
    let showsPlus = hoveredMoveTarget == nil && window.firstResponder === self
      && range.length == 0 && !insideCode(range.location) && isEmptyLine(at: range.location)
    let caret = showsPlus
      ? geometry.visualLine(at: range.location)?.bounds.midY ?? caretSelectionRect(for: range)?.midY
      : nil
    guard hoveredMoveTarget != nil || caret != nil else {
      hideUnifiedGutter(animated: moveHandleView?.mode == .move)
      return
    }
    let handle = ensureMoveHandle()
    let targetY = hoveredMoveTarget.flatMap { target in
      geometry.visualLine(at: target.blockRange.location)?.bounds.midY
    }
    guard let centerY = moveCenterY ?? caret ?? targetY else {
      hideUnifiedGutter(animated: false)
      return
    }
    let size = EditorGutterView.size
    let gutterRight = min(textContainerOrigin.x - 2, bounds.width - 2)
    guard gutterRight >= size.width + 2 else {
      hideUnifiedGutter(animated: false)
      return
    }
    let frame = NSRect(x: gutterRight - size.width,
      y: centerY - size.height / 2,
      width: size.width, height: size.height)
    let nextMode: EditorGutterView.Mode = showsPlus ? .insert : .move
    let appearing = handle.isHidden || !gutterHasTarget
    if handle.frame != frame || (showsPlus && handle.layer?.animation(forKey: GutterMotion.key) != nil) {
      GutterMotion.place(handle.layer, animate: hoverChanged && !appearing
        && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) { handle.frame = frame }
    }
    handle.mode = nextMode
    gutterHasTarget = true
    if appearing { handle.alphaValue = 0 }
    handle.isHidden = false
    if appearing && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.1
        context.allowsImplicitAnimation = true
        handle.animator().alphaValue = 1
      }
    } else {
      handle.alphaValue = 1
    }
    handle.needsDisplay = true
  }

  private func hideUnifiedGutter(animated: Bool) {
    if animated && !gutterHasTarget { return }
    gutterHasTarget = false
    moveHandleView?.cancelPress()
    guard let handle = moveHandleView, !handle.isHidden else { return }
    handle.layer?.removeAnimation(forKey: GutterMotion.key)
    guard animated, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
      handle.alphaValue = 1
      handle.isHidden = true
      return
    }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.1
      context.allowsImplicitAnimation = true
      handle.animator().alphaValue = 0
    } completionHandler: { [weak handle] in
      guard let handle, handle.alphaValue < 0.1 else { return }
      handle.isHidden = true
      handle.alphaValue = 1
    }
  }

  /// Updates the single reusable hover handle from a pointer position. Showing or
  /// hiding the handle never changes text layout, selection, focus, or paragraph
  /// spacing, and blank/whitespace-only ordinary paragraphs never receive a handle.
  func updateMoveHandle(at point: NSPoint) {
    guard unifiedGutterEnabled, isEditable, richEditing, !sourceMode, !hasMarkedText(), activeMoveSource == nil,
      window?.interaction.permits(.hover, self) == true, let storage = textStorage
    else {
      hideMoveHandle()
      return
    }
    // Reveal on approach to the gutter, before the pointer reaches the grip.
    // Keep the actual drag hit area outside the text.
    let origin = textContainerOrigin
    let revealInset: CGFloat = 8
    guard point.x >= bounds.minX, point.x <= origin.x + revealInset else {
      if hoveredMoveTarget != nil { hideMoveHandle() }
      return
    }
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    guard logicalLen > 0, let offset = geometry.paragraphStart(atY: point.y) else {
      hideMoveHandle()
      return
    }
    guard let target = structuralMoveTarget(at: min(max(0, offset), logicalLen), in: storage) else {
      hideMoveHandle()
      return
    }
    guard let firstLine = geometry.visualLine(at: target.blockRange.location) else {
      hideMoveHandle()
      return
    }
    showMoveHandle(for: target, firstLine: firstLine)
  }

  private func structuralMoveTarget(at offset: Int, in storage: NSTextStorage) -> StructuralMoveTarget? {
    let logicalLength = HaruBlockSentinel.logicalLength(of: storage)
    guard let block = BlockDropResolver.structuralBlock(
      at: offset,
      in: storage,
      logicalLength: logicalLength,
      isEditable: isEditable,
      projectionIndex: projection.session.projection
    ) else { return nil }
    if block.kind == .heading, !movesHeadingSections {
      let nodeID: String
      switch block.dragSource {
      case .section(let id), .subtree(let id), .node(let id): nodeID = id
      }
      return StructuralMoveTarget(
        source: .node(nodeID),
        blockRange: block.blockRange, moveRange: block.blockRange, moveUnit: .node)
    }
    return StructuralMoveTarget(
      source: block.dragSource,
      blockRange: block.blockRange,
      moveRange: block.moveRange,
      moveUnit: block.moveUnit
    )
  }

  /// Capture the actual TextKit fragments and decorations at backing resolution.
  func structuralPreview(for range: NSRange) -> (NSImage, NSRect)? {
    layoutSubtreeIfNeeded()
    guard let box = blockBounds(for: range), let container = textContainer else { return nil }
    let rect = NSRect(x: textContainerOrigin.x, y: box.minY,
      width: container.size.width, height: box.height).integral
    guard !rect.isEmpty, let bitmap = bitmapImageRepForCachingDisplay(in: rect) else { return nil }
    selectionCoordinator.previewing = true
    let membership = attachmentMembership.ranges
    attachmentMembership.update([])
    defer {
      selectionCoordinator.previewing = false
      attachmentMembership.update(membership)
    }
    // AppKit may cache a selection composite across presentation changes.
    // Suppress it only for this synchronous paint. Bypass editing callbacks,
    // history boundaries and selection notifications during the snapshot.
    let ranges = selectedRanges
    let affinity = selectionAffinity
    let typing = typingAttributes
    if selectedRange().length > 0 {
      super.setSelectedRanges([NSValue(range: NSRange(location: range.location, length: 0))],
        affinity: .downstream, stillSelecting: true)
      defer {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: true)
        typingAttributes = typing
      }
      cacheDisplay(in: rect, to: bitmap)
    } else {
      cacheDisplay(in: rect, to: bitmap)
    }
    let image = NSImage(size: rect.size)
    image.addRepresentation(bitmap)
    return (image, rect)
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
    if let scope, scope.location >= 0, NSMaxRange(scope) <= storage.length {
      guard scope.length > 0 else { return }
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
      guard range.length == 1,
        range.location < ns.length,
        ns.character(at: range.location) == 0xFFFC,
        storage.attribute(headerKey, at: range.location, effectiveRange: nil) != nil,
        let table = HaruTablePayload.table(in: value)
      else { return }
      inspected += 1

      if let existing = storage.attribute(.attachment, at: range.location, effectiveRange: nil) as? HaruTableAttachment {
        tableAttachments.add(existing)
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
      tableAttachments.add(attachment)
      wireTableAttachment(attachment)
      storage.addAttribute(.attachment, value: attachment, range: range)
      changedAttachment = true
      changedRanges.append(range)
    }
    storage.endEditing()
    HaruEditorTrace.count("syncTables.inspected", UInt64(inspected))

    if changedAttachment {
      projection.bindOccurrences(in: storage)
      HaruEditorTrace.count("syncTables.mutated", UInt64(changedRanges.count))
      // The storage mutation has already batched the attachment changes.
      // Notify TextKit once for the same span, especially on initial load.
      if let first = changedRanges.first, let last = changedRanges.last {
        invalidateLayout(for: NSUnionRange(first, last))
      }
      bumpLayoutRevision()
      onMediaLayout?()
    }
  }

  private func tableOffset(for attachment: HaruTableAttachment) -> Int? {
    guard let storage = textStorage else { return nil }
    return projection.uniqueOffset(of: attachment, in: storage)
  }

  private func wireTableAttachment(_ attachment: HaruTableAttachment) {
    attachment.onCommit = { [weak self, weak attachment] updated in
      guard let self, let attachment else { return }
      self.applyTablePayload(updated, to: attachment, undoable: true)
    }
    attachment.onDeleteTable = { [weak self, weak attachment] in
      guard let self, self.isEditable, let attachment, attachment.isEditable,
        let offset = self.tableOffset(for: attachment) else { return }
      self.replaceRich(NSRange(location: offset, length: 1), with: NSAttributedString(string: ""))
      self.window?.makeFirstResponder(self)
    }
    attachment.onHandoff = { [weak self, weak attachment] destination in
      guard let self, let attachment, let offset = self.tableOffset(for: attachment),
        let storage = self.textStorage, !self.hasMarkedText(),
        self.window?.makeFirstResponder(self) == true
      else { return }
      switch destination {
      case .undo: self.performSemanticUndo(); return
      case .redo: self.performSemanticRedo(); return
      case .above:
        self.setSelectedRange(NSRange(location: offset, length: 0))
      case .below, .escape:
        let after = offset + 1
        if after >= storage.length {
          if destination == .below && self.isEditable && attachment.isEditable {
            self.replaceRich(NSRange(location: storage.length, length: 0), with: NSAttributedString(string: "\n"))
          }
          self.setSelectedRange(NSRange(location: storage.length, length: 0))
        } else {
          let ns = storage.string as NSString
          let next = ns.character(at: after) == 10 ? min(storage.length, after + 1) : after
          self.setSelectedRange(NSRange(location: next, length: 0))
        }
      }
      self.sanitizeTypingAttributes()
    }
    attachment.onReflow = { [weak self, weak attachment] in
      guard let attachment else { return }
      self?.requestAttachmentLayout(attachment)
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
  /// Records semantic `TableHistoryChange` (identity + immutable payloads), never
  /// a closure capturing a live `HaruTableAttachment` instance.
  private func applyTablePayload(
    _ updated: HaruTableBlock,
    to attachment: HaruTableAttachment,
    undoable: Bool
  ) {
    guard isEditable, !hasMarkedText(), !applying, attachment.isEditable, projection.canResolveOccurrences,
      let storage = textStorage, updated != attachment.table else { return }
    projection.bindOccurrences(in: storage)
    guard let offset = tableOffset(for: attachment),
      storage.attribute(RichRun.key("tableHeader"), at: offset, effectiveRange: nil) != nil,
      HaruTablePayload.table(in: storage.attribute(RichRun.key("payload"), at: offset, effectiveRange: nil)) == attachment.table
    else { return }
    let previous = attachment.table
    let savedSelection = historyBookmark()
    let binding = projection.bindingID
    guard projection.publishCommand({ writeTablePayload(updated, to: attachment) }) else {
      if binding == projection.bindingID, attachment.table == updated, tableOffset(for: attachment) == offset {
        writeTablePayloadInternal(previous, to: attachment, at: offset, in: storage)
      }
      return
    }
    if undoable && allowsUndo && previous != updated {
      editorHistory.record(
        origin: .userKeyboard,
        intent: .editTable,
        policy: .isolate,
        operation: .updateTable(TableHistoryChange(
          occurrence: projection.occurrence(of: attachment),
          offset: offset,
          before: previous,
          after: updated
        )),
        selectionBefore: savedSelection,
        selectionAfter: historyBookmark()
      )
    }
  }

  private func writeTablePayloadInternal(_ table: HaruTableBlock, to attachment: HaruTableAttachment, at offset: Int, in storage: NSTextStorage) {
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
    projection.recordAttributes(in: range)
    recordLayoutEdit(old: range, new: range, repainted: true)
    repaintedReplaySteps &+= 1
    attachment.hostView?.refreshLayout()
    requestAttachmentLayout(attachment)
  }

  private func writeTablePayload(_ table: HaruTableBlock, to attachment: HaruTableAttachment) {
    guard let storage = textStorage, let offset = tableOffset(for: attachment),
      offset < storage.length
    else { return }
    let range = NSRange(location: offset, length: 1)
    let attrs = table.attributedPayload().attributes(at: 0, effectiveRange: nil)
    beginCommand(origin: .userKeyboard, intent: .editTable, policy: .isolate)
    defer { endCommand() }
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
    projection.recordAttributes(in: range)
    recordLayoutEdit(old: range, new: range)
    attachment.hostView?.refreshLayout()
    editedSpan = range
    requestAttachmentLayout(attachment)
    didChangeText()
  }

  private func syncEmbedsIfMetadataChanged(_ embeds: [(Int, String)]) {
    guard !embeds.isEmpty, let storage = textStorage, !hasMarkedText(),
      projection.needsAttachmentRefresh(embeds, in: storage, describe: describeAttachment) else { return }
    syncEmbeds(embeds)
    reconcileSelection()
  }

  func syncEmbeds(_ embeds: [(Int, String)]) {
    guard let storage = textStorage, !hasMarkedText() else { return }
    let changedRanges = projection.syncAttachments(embeds, in: storage, describe: describeAttachment,
      make: makeAttachment, configure: wireMedia)
    guard !changedRanges.isEmpty else { return }
    for range in changedRanges { invalidateLayout(for: range) }
    bumpLayoutRevision()
  }

  func insertEmbed(_ attachment: HaruEmbedAttachment) {
    _ = insertEmbeds([attachment])
  }

  func insertEmbeds(_ attachments: [HaruEmbedAttachment]) -> Bool {
    guard isEditable, !hasMarkedText(), let storage = textStorage else { return false }
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    guard let patch = EditorReplacement.embeds(attachments, in: storage, selection: selectedRange(),
      attributes: HaruDocumentTypography.defaultTypingAttributes(base: base)) else { return false }
    attachments.forEach { wireMedia($0) }
    let generation = documentRevision
    applyReplacement(patch)
    guard generation != documentRevision else { return false }
    sanitizeTypingAttributes()
    // Settle the inserted fragment, then reveal its attachment sentinel through
    // the outer-scroll policy. Passing a nonempty range would use NSTextView's
    // nested-scroll behavior and can move the wrong clip view.
    if let layout = textLayoutManager, let content = layout.textContentManager,
      let start = content.location(content.documentRange.location, offsetBy: patch.inserted.location),
      let end = content.location(content.documentRange.location, offsetBy: NSMaxRange(patch.inserted)),
      let inserted = NSTextRange(location: start, end: end) {
      layout.ensureLayout(for: inserted)
    }
    scrollRangeToVisible(NSRange(location: patch.inserted.location, length: 0))
    window?.makeFirstResponder(self)
    return true
  }

  // Remote projections bypass typing rules and retain offsets in unchanged text.
  var richEditing = false
  private var loadedInput: (String, [RichRun]?, [DocumentEmbed])?
  private var loadedDocument: RichDocument?
  private var publishedBody: String?
  private var publishedRuns: [RichRun]?
  private var publishedEmbeds: [DocumentEmbed]?
  private var publishedGeneration: UInt64?
  private var publishedRevision: Int?
  private(set) var acceptedRevision: Int?
  private(set) var knownDurableRevision: Int?

  /// The hosting model echoes the editor's own published document back through
  /// SwiftUI. Retain it to reject older writes sharing an optimistic revision.
  func notePublishedDocument(
    body: String, runs: [RichRun], embeds: [DocumentEmbed]? = nil,
    generation: UInt64? = nil
  ) {
    publishedBody = body
    publishedRuns = runs
    publishedEmbeds = embeds
    publishedGeneration = generation ?? documentRevision
  }

  /// Records the model revision assigned to the most recently published local edit
  /// so stale projections (including older coalesced snapshots sharing the same
  /// revision number) are rejected without overwriting newer local text.
  func notePublishedRevision(_ revision: Int, durableRevision: Int? = nil) {
    publishedRevision = revision
    acceptedRevision = max(acceptedRevision ?? revision, revision)
    if let durableRevision {
      knownDurableRevision = max(knownDurableRevision ?? durableRevision, durableRevision)
    }
  }

  /// Aligns tracked revision state down to the durable SQLite revision after a
  /// failed background write without rolling back live editor content.
  func realignAfterWriteFailure(attemptedRevision: Int, durableRevision: Int) {
    // A delayed failure cannot invalidate a later edit or a durable acknowledgement.
    guard durableRevision < attemptedRevision,
      (acceptedRevision ?? attemptedRevision) <= attemptedRevision,
      (knownDurableRevision ?? durableRevision) <= durableRevision else { return }
    acceptedRevision = durableRevision
    publishedRevision = durableRevision
    knownDurableRevision = durableRevision
  }

  /// Clears per-record revision tracking when this view is rebound to a different record.
  func resetDocumentRevisionTracking(documentID: UUID? = nil) {
    unfold()
    lastCopy = nil
    acceptedRevision = nil
    knownDurableRevision = nil
    publishedRevision = nil
    publishedGeneration = nil
    publishedBody = nil
    publishedRuns = nil
    publishedEmbeds = nil
    loadedInput = nil
    loadedDocument = nil
    let targetID = documentID ?? UUID()
    editorHistory.reset(documentID: targetID)
    transactions.reset(documentID: targetID)
    (enclosingScrollView as? WritingScrollView)?.dismissPalette(reason: "recordChange")
  }

  // MARK: - Incremental semantic runs

  let projection = EditorProjection()

  /// Character-edit sequence used by fits-content hosts to lay out only the
  /// paragraphs touched since their previous height measurement.
  private(set) var layoutEditSerial: UInt64 = 0
  private(set) var lastLayoutEditRange: NSRange?
  private(set) var lastLayoutEditOldRange: NSRange?
  private(set) var lastLayoutEditTouchedNewline = false

  private func observeSemanticEdits() {
    guard let storage = textStorage else { return }
    if projection.onCharacters == nil {
      projection.onStorageEdit = { [weak self] in
        // didProcessEditing still runs inside TextKit's edit transaction.
        // Invalidate the old hit target now and query fragments after it closes.
        if let self, self.unifiedGutterEnabled, !self.trackingMove {
          self.hoveredMoveTarget = nil
          if self.moveHandleView?.mode == .move { self.hideUnifiedGutter(animated: false) }
          if !self.gutterRefreshPending {
            self.gutterRefreshPending = true
            DispatchQueue.main.async { [weak self] in
              self?.gutterRefreshPending = false
              self?.refreshUnifiedGutter()
            }
          }
        }
        self?.decorationSpans.removeAll(keepingCapacity: true)
        self?.pillGeometry.removeAll(keepingCapacity: true)
        self?.gutterLines = nil
        self?.decorationWindow = nil
        self?.preparedCopy = nil
        self?.lastCopy = nil
      }
      projection.onCharacters = { [weak self] old, new in self?.recordLayoutEdit(old: old, new: new) }
      projection.onCombinedCharacters = { [weak self] old, new, stepOld, stepNew in
        guard let self else { return }
        if self.replay != nil {
          // Replay already tracks each constituent change in pre-step
          // coordinates. The combined projection would count it twice.
          self.recordLayoutEdit(old: stepOld, new: stepNew)
          return
        }
        // No intermediate height is published for marked text. Describe the
        // committed replacement relative to the last measured document.
        self.lastLayoutEditOldRange = old
        self.lastLayoutEditRange = new
        self.lastLayoutEditTouchedNewline = true
      }
    }
    projection.observe(storage)
  }

  // SwiftUI can request a single height for a burst of replacements. Keep
  // nearby edits in their own coordinates so a skipped intermediate frame
  // doesn't require remeasuring every table and moving the viewport.
  private var precedingEdits: [(serial: UInt64, old: NSRange, new: NSRange)] = []

  func layoutChange(since serial: UInt64) -> (old: NSRange, new: NSRange)? {
    guard serial < layoutEditSerial, var old = lastLayoutEditOldRange,
      var new = lastLayoutEditRange else { return nil }
    var cursor = layoutEditSerial - 1
    for prior in precedingEdits.reversed() where cursor > serial {
      guard prior.serial == cursor, prior.old.location == prior.new.location,
        old.location == new.location
      else { return nil }
      let lastLength = old.length
      // Formatting a selection and then pasting after a suffix leaves a
      // gap. Include the unchanged suffix in both coordinates. Bound the
      // extra work so unrelated edits cannot pull in a whole document.
      let span = NSUnionRange(prior.new, old)
      guard span.length <= 4096 || (old.location <= NSMaxRange(prior.new)
        && prior.new.location <= NSMaxRange(old)) else { return nil }
      old = NSRange(location: span.location, length: span.length - prior.new.length + prior.old.length)
      new = NSRange(location: span.location, length: span.length - lastLength + new.length)
      cursor -= 1
    }
    return cursor == serial ? (old, new) : nil
  }

  private func recordLayoutEdit(old: NSRange, new: NSRange, repainted: Bool = false) {
    if let previous = lastLayoutEditOldRange, let replacement = lastLayoutEditRange {
      if precedingEdits.count == 8 { precedingEdits.removeFirst() }
      precedingEdits.append((layoutEditSerial, previous, replacement))
    } else {
      precedingEdits.removeAll(keepingCapacity: true)
    }
    layoutEditSerial &+= 1
    guard new.location != NSNotFound else {
      lastLayoutEditRange = nil
      lastLayoutEditOldRange = nil
      lastLayoutEditTouchedNewline = true
      return
    }
    if replay != nil {
      // Each replay step is expressed in the preceding step’s coordinates.
      // Carry the dirty interval forward before unioning the next edit.
      let map = EditorPositionMap(removed: old, insertedLength: new.length)
      func includingStep(_ previous: NSRange?) -> NSRange {
        previous.map { NSUnionRange(map.map($0, followInsertion: false), new) } ?? new
      }
      replaySpan = includingStep(replaySpan)
      // Restored emphasis already has its final fonts. A distant, native
      // deletion in the same undo group should repaint only its own lines.
      if !repainted { replayPaintSpan = includingStep(replayPaintSpan) }
    }
    lastLayoutEditRange = new
    lastLayoutEditOldRange = old
    if let storage = textStorage, NSMaxRange(new) <= storage.length {
      lastLayoutEditTouchedNewline = old.length > 0 || storage.mutableString.rangeOfCharacter(
        from: .newlines, options: [], range: new).location != NSNotFound
    } else {
      lastLayoutEditTouchedNewline = true
    }
  }

  func invalidateSemanticRuns() { projection.invalidate() }

  func currentSemanticRuns() -> [RichRun] {
    guard let storage = textStorage else { return [] }
    observeSemanticEdits()
    return projection.runs(in: storage)
  }

  @discardableResult
  func loadRich(
    _ source: String, runs: [RichRun]?, embeds: [DocumentEmbed],
    revision: Int? = nil, durableRevision: Int? = nil
  ) -> Bool {
    guard projection.session.composition.shouldPublishNativeEdit, !hasMarkedText(), let storage = textStorage else { return false }
    // A fitted view can receive the same snapshot on every height update.
    // Compare native UTF-16 storage directly, avoiding Swift normalization
    // of the entire bridged document (including every Hangul syllable).
    let matchesSource = matchesLogicalBody(source, in: storage)
    let refresh = projection.conflictRefresh
    if projection.compositionConflicted {
      guard let refresh, refresh.revision == revision, Writing.sameText(refresh.body, source),
        refresh.runs == runs, refresh.embeds == embeds else { return false }
    }
    if let revision {
      if let accepted = acceptedRevision {
        if revision < accepted {
          HaruEditorTrace.count("loadRich.staleRevisionRejected")
          return false
        }
        // Coalesced background writes can share the same optimistic revision across
        // multiple keystrokes. Reject any snapshot carrying stale content for the
        // editor's already-published revision.
        if refresh == nil, revision == accepted, publishedRevision == revision {
          let bodyMismatch = !matchesSource || publishedBody.map { !Writing.sameText($0, source) } == true
          let runsMismatch = runs != nil && publishedRuns != runs
          let embedsMismatch = publishedEmbeds != nil && publishedEmbeds != embeds
          let editedSincePublication = publishedGeneration != documentRevision
            && (runs != projection.runs(in: storage) || embeds != projection.embeds(in: storage))
          if bodyMismatch || runsMismatch || embedsMismatch || editedSincePublication {
            HaruEditorTrace.count("loadRich.staleRevisionRejected")
            return false
          }
        }
      }
      acceptedRevision = max(acceptedRevision ?? revision, revision)
    }
    if let durableRevision {
      knownDurableRevision = max(knownDurableRevision ?? durableRevision, durableRevision)
    }
    observeSemanticEdits()
    richEditing = true
    caretMarkers = nil
    defer {
      if !embeds.isEmpty || runs?.contains(where: { $0.kind == "tableHeader" }) == true {
        projection.bindOccurrences(in: storage)
      }
    }
    defer {
      if let refresh {
        publishedRevision = nil
        projection.didInstallConflictRefresh(refresh)
      }
    }
    // The decoded input and the last publication can both outlive the
    // installed marks. Only acknowledge snapshots matching the live projection.
    if matchesSource, let runs, projection.runs(in: storage) == runs {
      let placements = embeds.map { ($0.offset, $0.id) }
      if projection.embeds(in: storage) == embeds {
        syncEmbedsIfMetadataChanged(placements)
      } else {
        loadProjection(source, embeds: placements)
      }
      return true
    }
    if loadedInput.map({ Writing.sameText($0.0, source) }) != true || loadedInput?.1 != runs || loadedInput?.2 != embeds {
      loadedInput = (source, runs, embeds)
      loadedDocument = RichDocument(body: source, runs: runs, embeds: embeds)
    }
    guard let doc = loadedDocument else { return false }
    let placements = doc.embeds.map { ($0.offset, $0.id) }
    let installed = projection.install(doc, in: storage, selection: selectedRange(), prepare: {
      self.removeTrailingSentinel()
      self.breakUndoCoalescing()
      self.editorHistory.projectHistory(from: HaruBlockSentinel.logicalString(of: storage), to: doc.body)
    }, restore: { [self] selection in
      refreshFolds()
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
      reconcileTrailingSentinel()
    })
    if installed {
      layoutEditSerial &+= 1
      lastLayoutEditRange = nil
      lastLayoutEditOldRange = nil
      bumpDocumentRevision()
    } else {
      loadProjection(doc.body, embeds: placements)
    }
    return true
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
    if action.command == "wrap" {
      applyReplacement(EditorReplacement(triggerRange, NSAttributedString(string: ""),
        selection: NSRange(location: triggerRange.location, length: 0)),
        origin: .slashCommand, intent: .slashCommand, policy: .isolate)
      let map: [String: (String, Any)] = [
        "**": ("bold", "1"), "*": ("italic", "1"), "~~": ("strike", "1"),
        "++": ("underline", "1"), "==": ("highlight", "yellow"), "`": ("code", "1"),
      ]
      if let (name, value) = map[action.marker] {
        var next = typingAttributes
        next[RichRun.key(name)] = value
        typingAttributes = next
      }
      return
    }
    guard let (patch, attributes) = Formatting.slashStyle(action, in: storage, trigger: triggerRange, base: base, projection: projection)
    else { return }
    applyReplacement(patch, origin: .slashCommand, intent: .slashCommand, policy: .isolate)
    if let attributes { typingAttributes = attributes }
    if action.command == "table", patch.inserted.length > 0 {
      let index = patch.inserted.location + (patch.content.string.hasPrefix("\n") ? 1 : 0)
      guard let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? HaruTableAttachment else { return }
      let selection = selectedRange()
      scrollRangeToVisible(NSRange(location: index, length: 1))
      DispatchQueue.main.async { [weak self, weak attachment] in
        guard let self, let attachment, self.window?.firstResponder === self, self.selectedRange() == selection,
          index < storage.length, storage.attribute(.attachment, at: index, effectiveRange: nil) as? HaruTableAttachment === attachment else { return }
        attachment.hostView?.beginEditing(cell: HaruTableCellPos(row: 0, col: 0))
      }
    }
  }

  func executeSlashCommand(_ command: String, replacing triggerRange: NSRange) {
    removeTrailingSentinelIfTouchingEOF(triggerRange)
    if command == "collapse", richEditing, isEditable, !hasMarkedText(),
      let storage = textStorage, NSMaxRange(triggerRange) <= storage.length {
      let ns = string as NSString
      let prefix = triggerRange.location > 0 && ns.character(at: triggerRange.location - 1) != 10
      let base = triggerRange.location > 0
        ? storage.attributes(at: triggerRange.location - 1, effectiveRange: nil)
        : (storage.length > 0 ? storage.attributes(at: 0, effectiveRange: nil) : typingAttributes)
      let template = SectionEditing.template(prefix: prefix, attributes: base)
      applyReplacement(EditorReplacement(triggerRange, template.content,
        selection: NSRange(location: triggerRange.location + template.selection.location, length: 0)),
        origin: .slashCommand, intent: .slashCommand, policy: .isolate)
      typingAttributes = SectionEditing.sectionAttributes(
        SectionEditing.clearSectionAttribute(in: base), ref: template.titleRef)
      return
    }
    guard isEditable, !hasMarkedText(), let storage = textStorage,
      let patch = Formatting.slashInsertion(command, in: storage, trigger: triggerRange)
    else { NSSound.beep(); return }
    applyReplacement(patch, origin: .slashCommand, intent: .slashCommand, policy: .isolate)
  }

  /// Mutates inline semantic attributes (`bold`, `italic`, `strike`, `underline`, `highlight`, `code`)
  /// in place without replacing characters, avoiding unnecessary layout/selection invalidation.
  func applyInlineAttributes(_ action: WritingAction, in range: NSRange) -> Bool {
    guard isEditable, !hasMarkedText(), richEditing, let storage = textStorage,
      range.length > 0, NSMaxRange(range) <= storage.length
    else { return false }
    guard let key = action.inlineKey, selectedRanges.count == 1, !selectionCoordinator.tracking else { return false }
    let capabilities = SelectionCapabilities(range, in: storage)
    guard !capabilities.eligible.isEmpty else { return false }
    let remove = action.command == "highlight"
      ? action.marker == "remove"
      : action.state(in: storage, capabilities: capabilities) == .on
    let newValue: Any? = remove
      ? nil
      : (key == RichRun.key("highlight") ? (action.marker == "==" ? "yellow" : action.marker) : "1")

    // Snapshot previous semantic attribute values for lossless in-place undo.
    var previousRuns: [AttributeChangeOp.Span] = []
    storage.enumerateAttribute(key, in: range) { value, subrange, _ in
      previousRuns.append(AttributeChangeOp.Span(range: subrange, value: value))
    }
    let savedSelection = selectedRange()
    let selectionBefore = historyBookmark()
    pendingNativeEdit = nil
    beginCommand(origin: .userToolbar, intent: .formatting, policy: .isolate)
    defer { endCommand() }
    storage.beginEditing()
    for span in capabilities.eligible.reversed() {
      if let baseFont, key == RichRun.key("bold") || key == RichRun.key("italic") {
        Formatting.repaintEmphasis(storage, in: span, key: key, base: baseFont, adding: newValue)
        preformattedChange = true
      } else if let newValue {
        storage.addAttribute(key, value: newValue, range: span)
      } else {
        storage.removeAttribute(key, range: span)
      }
    }
    storage.endEditing()
    projection.recordAttributes(in: range)
    recordLayoutEdit(old: range, new: range)
    let lineSpan = storage.mutableString.lineRange(for: range)
    editedSpan = lineSpan
    if NSMaxRange(savedSelection) <= storage.length, selectedRange() != savedSelection {
      setSelectedRange(savedSelection)
    }
    if allowsUndo, !editorHistory.isReplaying {
      var afterRuns: [AttributeChangeOp.Span] = []
      storage.enumerateAttribute(key, in: range) { value, subrange, _ in
        afterRuns.append(AttributeChangeOp.Span(range: subrange, value: value))
      }
      editorHistory.record(
        origin: .userToolbar,
        intent: .formatting,
        policy: .isolate,
        operation: .setAttributes(AttributeChangeOp(
          range: range,
          key: key,
          before: previousRuns,
          after: afterRuns
        )),
        selectionBefore: selectionBefore,
        selectionAfter: historyBookmark(), awaitingPublication: true
      )
    }
    didChangeText()
    return true
  }

  func replaceRich(
    _ range: NSRange,
    with part: NSAttributedString,
    select: Bool = false,
    selection: NSRange? = nil,
    origin: EditOrigin = .userKeyboard,
    intent: EditIntent = .structural,
    policy: HistoryPolicy = .isolate
  ) {
    // AppKit may coalesce a replacement whose characters are unchanged. Capture
    // the attributed fragment explicitly so formatting-only undo is lossless.
    applyReplacement(
      EditorReplacement(range, part, select: select, selection: selection),
      origin: origin, intent: intent, policy: policy)
  }

  struct CaretJumpEvent: Equatable {
    enum Kind: String, Equatable {
      case logicalSelection
      case layout
      case scroll
    }
    let kind: Kind
    let phase: String
    let beforeSelection: NSRange
    let afterSelection: NSRange
    let beforeCaretRect: NSRect
    let afterCaretRect: NSRect
    let beforeScrollOrigin: NSPoint
    let afterScrollOrigin: NSPoint
  }

  struct CaretMetricsSnapshot {
    let selection: NSRange
    let indicatorRect: NSRect?
    let caretSelectionRect: NSRect?
    let effectiveFont: NSFont
    let fontMetricsHeight: CGFloat
    let scrollOrigin: NSPoint
  }

  /// Optional instrumentation observer distinguishing logical-selection, layout,
  /// and scroll jumps during editor transactions and reveals.
  var caretJumpObserver: ((CaretJumpEvent) -> Void)?

  private func currentScrollOrigin() -> NSPoint {
    if let clip = outerDocumentScrollView?.contentView {
      return clip.bounds.origin
    }
    if let clip = enclosingScrollView?.contentView {
      return clip.bounds.origin
    }
    return visibleRect.origin
  }

  private static func activeInsertionIndicator(in view: NSView) -> NSTextInsertionIndicator? {
    if let caret = view as? NSTextInsertionIndicator,
      !caret.isHiddenOrHasHiddenAncestor,
      caret.displayMode != .hidden,
      caret.alphaValue > 0
    {
      return caret
    }
    for child in view.subviews {
      if let found = activeInsertionIndicator(in: child) { return found }
    }
    return nil
  }

  /// Captures runtime native caret geometry, TextKit 2 selection segment geometry,
  /// effective font metrics, and viewport scroll origin for diagnostics and tests.
  func captureCaretMetrics() -> CaretMetricsSnapshot {
    let sel = selectedRange()
    let indicator = Self.activeInsertionIndicator(in: self).map { convert($0.bounds, from: $0) }
    let segment = caretSelectionRect(for: sel)
    let effective = (typingAttributes[.font] as? NSFont)
      ?? baseFont
      ?? font
      ?? HaruDocumentTypography.bodyFont()
    let metricsHeight = effective.ascender - effective.descender + effective.leading
    return CaretMetricsSnapshot(
      selection: sel,
      indicatorRect: indicator,
      caretSelectionRect: segment,
      effectiveFont: effective,
      fontMetricsHeight: metricsHeight,
      scrollOrigin: currentScrollOrigin()
    )
  }

  private func applyReplacement(
    _ patch: EditorReplacement,
    removedSnapshot: NSAttributedString? = nil,
    origin: EditOrigin = .userKeyboard,
    intent: EditIntent = .structural,
    policy: HistoryPolicy = .isolate
  ) {
    guard isEditable, !hasMarkedText(), let storage = textStorage else { return }
    let observer = caretJumpObserver
    let beforeScroll = observer != nil ? currentScrollOrigin() : .zero
    let selectionBefore = historyBookmark()
    pendingNativeEdit = nil
    removeTrailingSentinelIfTouchingEOF(patch.range)
    guard patch.valid(in: storage) else {
      reconcileTrailingSentinel()
      return
    }
    let removed = removedSnapshot ?? storage.attributedSubstring(from: patch.range)
    beginCommand(origin: origin, intent: intent, policy: policy)
    defer { endCommand() }
    // 1-2. Apply one native replacement. History is recorded below; the
    // platform undo manager never owns a competing inverse for this edit.
    projection.stageIdentity(patch.identityChange, at: patch.range.location, in: storage)
    storage.replaceCharacters(in: patch.range, with: patch.content)
    editedSpan = patch.inserted
    let priorLayoutRevision = layoutRevision
    // 3. Reconcile affected paragraph attributes BEFORE finalizing selection so
    //    AppKit positions the native insertion indicator once on settled geometry.
    if richEditing {
      if storage.length > 0 {
        let clampedLoc = min(patch.inserted.location, storage.length - 1)
        let clampedLen = min(patch.inserted.length, storage.length - clampedLoc)
        let dirty = (storage.mutableString as NSString).lineRange(
          for: NSRange(location: clampedLoc, length: clampedLen))
        refreshFormatting(dirty)
        // TextKit can estimate the preceding fragment without its paragraph
        // spacing when asked only for a collapsed selection at the end of a list.
        // Include the first composed character after this paragraph so a
        // neighboring attachment fragment settles before exposing the caret.
        if let layout = textLayoutManager, let manager = layout.textContentManager {
          let preceding = storage.mutableString.lineRange(for: NSRange(location: max(0, dirty.location - 1), length: 0))
          let dirtyEnd = NSMaxRange(dirty)
          let settledEnd: Int
          if dirtyEnd < storage.length {
            let adjacent = (storage.mutableString as NSString)
              .rangeOfComposedCharacterSequence(at: dirtyEnd)
            settledEnd = NSMaxRange(adjacent)
          } else {
            settledEnd = dirtyEnd
          }
          if let start = manager.location(manager.documentRange.location, offsetBy: preceding.location),
            let end = manager.location(manager.documentRange.location, offsetBy: settledEnd),
            let affected = NSTextRange(location: start, end: end) {
            layout.ensureLayout(for: affected)
          }
        }
      } else {
        refreshFormatting()
      }
      preformattedChange = true
    }
    // 4. Finalize semantic selection and typing attributes on reconciled storage.
    setSelectedRange(patch.selection)
    // 4b. Record the atomic semantic operation with exact before/after selection.
    if allowsUndo, !editorHistory.isReplaying {
      editorHistory.record(
        origin: origin,
        intent: intent,
        policy: policy,
        operation: .replaceText(TextReplacementOp(
          range: patch.range,
          removed: removed,
          inserted: patch.content, identityChange: patch.identityChange
        )),
        selectionBefore: selectionBefore,
        selectionAfter: historyBookmark(), awaitingPublication: true
      )
    }
    let preDidChangeRect = observer != nil ? (caretSelectionRect(for: patch.selection) ?? .zero) : .zero
    // Formatting already invalidated this edit. Advancing twice would
    // make the host discard its incremental fragment-height measurement.
    finishTextChange(layoutAlreadyInvalidated: layoutRevision != priorLayoutRevision)
    if let observer {
      let afterSelection = selectedRange()
      let afterRect = caretSelectionRect(for: afterSelection) ?? .zero
      let afterScroll = currentScrollOrigin()
      if afterSelection != patch.selection {
        observer(CaretJumpEvent(
          kind: .logicalSelection,
          phase: "applyReplacement",
          beforeSelection: patch.selection,
          afterSelection: afterSelection,
          beforeCaretRect: preDidChangeRect,
          afterCaretRect: afterRect,
          beforeScrollOrigin: beforeScroll,
          afterScrollOrigin: afterScroll
        ))
      } else if preDidChangeRect != .zero && afterRect != .zero
        && (abs(afterRect.minY - preDidChangeRect.minY) > 1.0
          || abs(afterRect.height - preDidChangeRect.height) > 1.5)
      {
        observer(CaretJumpEvent(
          kind: .layout,
          phase: "applyReplacement",
          beforeSelection: patch.selection,
          afterSelection: afterSelection,
          beforeCaretRect: preDidChangeRect,
          afterCaretRect: afterRect,
          beforeScrollOrigin: beforeScroll,
          afterScrollOrigin: afterScroll
        ))
      } else if abs(afterScroll.y - beforeScroll.y) > 0.5 {
        observer(CaretJumpEvent(
          kind: .scroll,
          phase: "applyReplacement",
          beforeSelection: patch.selection,
          afterSelection: afterSelection,
          beforeCaretRect: preDidChangeRect,
          afterCaretRect: afterRect,
          beforeScrollOrigin: beforeScroll,
          afterScrollOrigin: afterScroll
        ))
      }
    }
  }

  private func beginCommand(
    origin: EditOrigin = .userKeyboard,
    intent: EditIntent = .structural,
    policy: HistoryPolicy = .isolate
  ) {
    if replay == nil {
      transactions.begin(selectedRange(), owner: .command, origin: origin, intent: intent, policy: policy)
    }
    applying = true
  }

  private func endCommand() {
    applying = false
  }

  private func richInput(_ value: String, range: NSRange) -> Bool {
    guard let storage = textStorage else { return false }
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    if value == " ", singleCaret, !insideCode(selectedRange().location) {
      let ns = string as NSString
      let start = ns.lineRange(for: selectedRange()).location
      let prefix = NSRange(location: start, length: selectedRange().location - start)
      if prefix.length == 3 {
        let token = ns.substring(with: prefix)
        if token == ">>>" {
          executeSlashCommand("collapse", replacing: prefix)
          return true
        } else if token == "---" {
          executeSlashCommand("hr", replacing: prefix)
          return true
        } else if token == "|--" {
          executeSlashCommand("table", replacing: prefix)
          return true
        }
      }
    }
    let target = range.location == NSNotFound ? selectedRange() : range
    if value == "`", target.length > 0, !insideCode(target.location),
      let inlineCode = WritingAction.inline.first(where: { $0.marker == "`" }),
      applyInlineAttributes(inlineCode, in: target)
    {
      return true
    }
    if target.length == 0, target.location < storage.length,
      storage.mutableString.character(at: target.location) == 10,
      storage.attribute(RichRun.key("heading"), at: target.location, effectiveRange: nil) != nil {
      // The empty heading's terminator carries its style. Return must leave
      // a body paragraph, even if the user has already filled the heading.
      if value == "\n" {
        let body = HaruDocumentTypography.defaultTypingAttributes(base: base)
        let terminator = NSRange(location: target.location, length: 1)
        let next = NSRange(location: target.location + 1, length: 0)
        applyReplacement(EditorReplacement(terminator, NSAttributedString(string: "\n\n", attributes: body), selection: next))
        return true
      }
      // Let native typing apply the heading font to composed input too.
      if !value.contains(where: \.isNewline) { return false }
    }
    if value == "\n", let patch = ListProjection.returnKey(in: storage, selection: target, projection: projection) {
      applyReplacement(patch)
      sanitizeTypingAttributes()
      return true
    }
    let multiCharacter = value.utf16.count > 1
    let previous = documentRevision
    return Formatting.input(value, in: storage, target: target, projection: projection,
      typingAttributes: typingAttributes,
      rememberInlineRule: { transactions.rememberInlineRule($0, after: previous) },
      replaceRich: { range, replacement in
        if multiCharacter {
          replaceRich(range, with: replacement, origin: .paste, intent: .paste, policy: .isolate)
        } else {
          replaceRich(range, with: replacement, origin: .inputRule, intent: .inputRule, policy: .isolate)
        }
      },
      setMark: { key, value in
        var next: [NSAttributedString.Key: Any]
        if key == RichRun.key("fence") {
          // An opening fence establishes the complete code insertion context:
          // font, paragraph geometry and semantic membership together.
          next = HaruDocumentTypography.codeTypingAttributes(
            language: value, base: base, lineCount: 1, firstLine: true)
        } else if key == RichRun.key("heading"), let level = Int(value), (1...6).contains(level) {
          next = HaruDocumentTypography.defaultTypingAttributes(base: base)
          next[key] = value
          next[.font] = HaruDocumentTypography.headingFont(level: level, base: base)
        } else if key == RichRun.key("quote") {
          next = HaruDocumentTypography.defaultTypingAttributes(base: base)
          next[key] = value
          if !["NOTE", "TIP", "IMPORTANT", "WARNING", "CAUTION"].contains(value) {
            next[.foregroundColor] = NSColor.secondaryLabelColor
          }
        } else {
          next = typingAttributes
          next[key] = value
        }
        typingAttributes = next
        let pos = selectedRange().location
        let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
        if pos < logicalLen, storage.mutableString.character(at: pos) == 10 {
          storage.beginEditing()
          storage.addAttribute(key, value: value, range: NSRange(location: pos, length: 1))
          storage.endEditing()
        } else if pos == logicalLen {
          replaceRich(
            NSRange(location: pos, length: 0),
            with: NSAttributedString(string: "\n", attributes: next),
            selection: NSRange(location: pos, length: 0),
            origin: .inputRule, intent: .inputRule, policy: .coalesce
          )
        }
        let lineRange = (storage.string as NSString).lineRange(
          for: NSRange(location: min(pos, storage.length), length: 0))
        refreshFormatting(lineRange)
        reconcileTrailingSentinel()
        needsDisplay = true
      })
  }

  func loadProjection(_ body: String, embeds: [(Int, String)] = []) {
    guard !hasMarkedText() else { return }
    guard let storage = textStorage else { return }
    let textChanged = !matchesLogicalBody(body, in: storage)
    let embedsChanged = !embeds.elementsEqual(currentEmbeds(), by: { $0.0 == $1.0 && $0.1 == $1.1 })
    guard textChanged || embedsChanged
      || projection.needsAttachmentRefresh(embeds, in: storage, describe: describeAttachment) else { return }
    if textChanged {
      removeTrailingSentinel()
      let range = Writing.project(selectedRange(), from: string, to: body)
      breakUndoCoalescing()
      editorHistory.projectHistory(from: string, to: body)
      string = body
      refreshFolds()
      bumpDocumentRevision()
      invalidateSemanticRuns()
      layoutEditSerial &+= 1
      lastLayoutEditRange = nil
      lastLayoutEditOldRange = nil
      syncEmbeds(embeds)
      refreshFormatting()
      setSelectedRange(range)
    } else {
      syncEmbeds(embeds)
      reconcileSelection()
    }
  }

  func navigate(_ query: String, backward: Bool = false, first: Bool = false) {
    guard !hasMarkedText() else { return }
    let selection = selectedRange()
    let cursor = first ? 0 : (backward ? selection.location : NSMaxRange(selection))
    if let hit = Writing.occurrence(query, in: string, from: cursor, backward: backward) {
      revealFold(containing: hit)
      setSelectedRange(hit)
      scrollRangeToVisible(hit)
      if !first { window?.makeFirstResponder(self) }
    }
  }
  var sourceMode = false {
    didSet {
      unfold()
      reconcileSelection()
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
      if action == "footnote" {
        removeTrailingSentinel()
      } else {
        removeTrailingSentinelIfTouchingEOF(selectedRange())
      }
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
    if action == "table", !richEditing {
      // Keep the inserted table and initial cell selection in one undo record.
      let range = selectedRange()
      let length = (result.body as NSString).length - (string as NSString).length + range.length
      if length >= 0, NSMaxRange(range) <= (string as NSString).length {
        let text = (result.body as NSString).substring(with: NSRange(location: range.location, length: length))
        if (string as NSString).replacingCharacters(in: range, with: text) == result.body {
          applyReplacement(EditorReplacement(range,
            NSAttributedString(string: text, attributes: typingAttributes), selection: result.selection))
          return string == result.body
        }
      }
    }
    return applyEdit(result, copied: copied)
  }
  @discardableResult func applyEdit(_ result: Writing.Edit, copied: ((String) -> Void)? = nil) -> Bool {
    apply(result.body, selection: result.selection)
    guard Writing.sameText(string, result.body) else { return false }
    if let anchor = result.anchor { copied?(anchor) }
    setSelectedRange(result.selection)
    scrollRangeToVisible(result.selection)
    window?.makeFirstResponder(self)
    return true
  }
  var baseFont: NSFont?

  /// Synchronizes `baseFont`, AppKit's default `font`, and `defaultParagraphStyle`
  /// from a single authoritative font so rendered text, empty paragraphs, and the
  /// native TextKit 2 insertion indicator never drift after scale changes.
  func syncTypography(base: NSFont) {
    let bodyStyle = HaruDocumentTypography.defaultBodyStyle(base: base)
    baseFont = base
    if font != base { font = base }
    if defaultParagraphStyle != bodyStyle { defaultParagraphStyle = bodyStyle }
  }

  func refreshFormatting(_ range: NSRange? = nil) {
    guard let baseFont, let storage = textStorage, !hasMarkedText() else { return }
    let authoritativeBodyStyle = HaruDocumentTypography.defaultBodyStyle(base: baseFont)
    // NSTextView.font reflects the first run and setting it rewrites every
    // run. A heading at the start must survive edits to distant paragraphs.
    if (!richEditing || storage.length == 0), font != baseFont { font = baseFont }
    if defaultParagraphStyle != authoritativeBodyStyle {
      defaultParagraphStyle = authoritativeBodyStyle
    }
    bumpLayoutRevision()
    if richEditing {
      let width = bounds.width > 64 ? bounds.width : 680
      let storageID = ObjectIdentifier(storage)
      let bindingID = projection.bindingID
      Formatting.paint(
        storage, base: baseFont, changed: range, containerWidth: width, extensions: projection.session.extensions,
        tokenProvider: { [weak self, weak storage] language, source, blockRange, slot in
          guard let self, let storage, self.textStorage === storage else { return [] }
          return HaruCodeHighlightCache.requestTokens(
            language: language, source: source, storage: storageID,
            slot: slot
          ) { [weak self, weak storage] in
            guard let self, let storage, self.textStorage === storage,
              self.projection.bindingID == bindingID, self.projection.session.extensions.codeRenderer == .treeSitter,
              !self.hasMarkedText(), blockRange.length > 0, NSMaxRange(blockRange) <= storage.length,
              storage.attribute(RichRun.key("fence"), at: blockRange.location, effectiveRange: nil) as? String == language,
              storage.attribute(Formatting.codeBlockSlot, at: blockRange.location, effectiveRange: nil) as? Int == slot,
              (storage.string as NSString).substring(with: blockRange) == source,
              let tokens = HaruCodeHighlightCache.cachedTokens(language: language, source: source)
            else { return }
            // A parse completion changes colors only. Avoid rebuilding all
            // paragraph styles, table attachments and line metrics.
            let previous = storage.attribute(Formatting.codeTokenRecord, at: blockRange.location,
              effectiveRange: nil) as? HaruCodeTokenRecord
            storage.beginEditing()
            Formatting.applyTokenChanges(old: previous?.tokens ?? [], new: tokens,
              blockStart: blockRange.location, blockEnd: NSMaxRange(blockRange),
              repaintRange: blockRange, storage: storage)
            storage.addAttribute(Formatting.codeTokenRecord, value: HaruCodeTokenRecord(tokens: tokens), range: blockRange)
            storage.endEditing()
            self.needsDisplay = true
          }
        })
      syncTables(in: range)
      sanitizeTypingAttributes()
      reconcileTrailingSentinel(invalidatedThroughEOF: range.map {
        NSMaxRange($0) >= HaruBlockSentinel.logicalLength(of: storage)
      } ?? false)
      needsDisplay = true
      installRenderObjects(in: storage, baseFont: baseFont, range: range)
      return
    }
    removeTrailingSentinel()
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

  private func installRenderObjects(in storage: NSTextStorage, baseFont: NSFont, range: NSRange?) {
    InlineObjects.install(storage, session: renders, previews: projection.session.extensions.previews, visible: { [weak self] i in
      guard let self, window != nil else { return false }
      let rect = visibleRect
      return i >= characterIndexForInsertion(at: NSPoint(x:rect.minX,y:rect.minY)) - 1 &&
        i <= characterIndexForInsertion(at: NSPoint(x:rect.maxX,y:rect.maxY))
    }, dark: effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, font: baseFont, width: bounds.width > 32 ? bounds.width : 520,
                          local: inlineFile, scope: range, repaint: { [weak self] in self?.needsDisplay = true }) { [weak self] changed in
      guard let self else { return }
      self.invalidateLayout(for: changed)
      self.bumpLayoutRevision()
      self.onMediaLayout?()
    }
  }

  private var preformattedChange = false
  private var editedSpan: NSRange?
  private var requestedSelection: NSRange?

  func beginNativeBatch() {
    if replay == nil { transactions.begin(selectedRange(), owner: .native) }
    editedSpan = nil
  }

  /// Ensures TextKit 2 has valid layout (including the extra line fragment when at
  /// EOF after a newline) for the current insertion point.
  private func ensureInsertionLineLayout() {
    guard let layout = textLayoutManager, let content = layout.textContentManager else { return }
    let sel = selectedRange()
    guard sel.length == 0 else { return }
    let length = textStorage?.length ?? 0
    let clamped = min(max(0, sel.location), length)
    guard let loc = content.location(content.documentRange.location, offsetBy: clamped) else { return }
    let trailingBreak = clamped == length && length > 0 &&
      textStorage?.mutableString.character(at: length - 1) == 10
    // A collapsed range at EOF need not produce a fragment. Start on the
    // terminator and continue through the extra line, including consecutive LFs.
    let start = trailingBreak ? content.location(loc, offsetBy: -1) ?? loc : loc
    if let range = NSTextRange(location: start, end: loc) { layout.ensureLayout(for: range) }
    if trailingBreak {
      layout.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout, .ensuresExtraLineFragment]) { _ in true }
    }
  }

  // Return at the end of ordinary prose splits the existing terminator
  // onto a blank line. Both paragraphs already have body metrics. Repainting
  // their neighbors would also invalidate the following media attachment.
  private func splitsBodyTerminator(_ span: NSRange, in storage: NSTextStorage) -> Bool {
    let index = span.location
    guard span.length == 1, index > 0, index + 1 < storage.length,
      storage.mutableString.character(at: index) == 10,
      storage.mutableString.character(at: index + 1) == 10,
      let baseFont else { return false }
    let style = HaruDocumentTypography.defaultBodyStyle(base: baseFont)
    let start = storage.mutableString.lineRange(for: span).location
    guard start < index, index - start < 4096 else { return false }
    var plain = true
    storage.enumerateAttributes(in: NSRange(location: start, length: index + 2 - start),
      options: .longestEffectiveRangeNotRequired) { attrs, _, stop in
      if (attrs[.paragraphStyle] as? NSParagraphStyle) != style ||
        (attrs[.font] as? NSFont) != baseFont || attrs[.attachment] != nil ||
        attrs[.link] != nil || attrs.keys.contains(where: { $0.rawValue.hasPrefix("Haru") }) {
        plain = false
        stop.pointee = true
      }
    }
    return plain
  }

  override func didChangeText() {
    finishTextChange(layoutAlreadyInvalidated: false)
  }

  private func finishTextChange(layoutAlreadyInvalidated: Bool) {
    hideCodeBlockOverlay()
    if replay != nil { return }
    if projection.session.composition.isComposing {
      settleComposition()
      return
    }
    let span = editedSpan
    let alreadyPainted = preformattedChange
    preformattedChange = false
    editedSpan = nil
    guard !hasMarkedText() else {
      pendingNativeEdit = nil
      super.didChangeText()
      return
    }
    if let selection = requestedSelection, NSMaxRange(selection) <= (textStorage?.length ?? 0) {
      requestedSelection = nil
      setSelectedRange(selection)
    }
    refreshFolds()
    commitPendingNativeHistory()
    let transaction = transactions.commit(selection: selectedRange(), changed: span, history: undoManager)
    unpublished = transaction
    defer { reconcileSelection() }
    // AppKit delivers the delegate notification synchronously. Consume this
    // generation once, even if another delegate notification follows.
    super.didChangeText()
    unpublished = nil
    guard documentRevision == transaction.generation else { return }
    if let span, NSMaxRange(span) <= (textStorage?.length ?? 0) {
      if richEditing, let storage = textStorage,
        alreadyPainted || (transaction.owner == .native && (splitsBodyTerminator(span, in: storage)
          || Formatting.isOrdinaryBodyProseEdit(span, in: storage)))
      {
        if !layoutAlreadyInvalidated { bumpLayoutRevision() }
        sanitizeTypingAttributes()
        reconcileTrailingSentinel(invalidatedThroughEOF: NSMaxRange(span) >= HaruBlockSentinel.logicalLength(of: storage))
      } else {
        let dirty = replayPaintSpan ?? span
        refreshFormatting((string as NSString).lineRange(for: dirty))
      }
    } else {
      refreshFormatting()
    }
    // A long, non-terminated paste can end in a single enormous paragraph.
    // Let TextKit lay out its viewport normally. Only trailing line breaks
    // require explicit creation of the extra line fragment.
    if (span?.length ?? 0) < 32_768 || string.hasSuffix("\n") {
      ensureInsertionLineLayout()
    }
    if window?.firstResponder === self, selectedRange().length == 0, !hasMarkedText() {
      updateInsertionPointStateAndRestartTimer(true)
      if outerDocumentScrollView != nil {
        pendingReveal = (transaction.generation, selectedRange())
        queueCaretReveal()
      }
    }
  }

  /// Returns the TextKit 2 selection/caret rectangle in view coordinates, ensuring
  /// layout (including the extra line fragment at EOF) before querying.
  func caretSelectionRect(for range: NSRange) -> NSRect? {
    geometry.caretSelectionRect(for: range)
  }

  private var lastOutOfBoundsSeek: (revision: UInt64, width: CGFloat, location: Int)?

  override func scrollRangeToVisible(_ range: NSRange) {
    guard let parent = outerDocumentScrollView, let document = parent.documentView,
      range.length == 0 else {
      super.scrollRangeToVisible(range)
      return
    }
    // Only the outer clip owns vertical movement in a fits-content host.
    // Scrolling the nested clip as well makes the caret jump back on layout.
    let clip = parent.contentView
    guard document.bounds.height > clip.bounds.height,
      let caret = caretSelectionRect(for: range), caret.height > 0 else { return }
    var rect = document.convert(caret, from: self)
    let visible = clip.documentVisibleRect
    // In a measured, table-heavy document TextKit can estimate a cold
    // interior caret beyond the outer document's end. A constrained scroll
    // can never reach it. Resolve this seek once, outside the layout loop.
    if pendingReveal == nil, usesViewportSizing, !estimatesDocumentHeight,
      rect.minY > document.bounds.maxY + visible.height,
      range.location < (textStorage.map { HaruBlockSentinel.logicalLength(of: $0) } ?? 0),
      lastOutOfBoundsSeek?.revision != layoutRevision ||
        lastOutOfBoundsSeek?.width != bounds.width || lastOutOfBoundsSeek?.location != range.location,
      let layout = textLayoutManager, let manager = layout.textContentManager,
      let end = manager.location(manager.documentRange.location, offsetBy: range.location),
      let prefix = NSTextRange(location: manager.documentRange.location, end: end) {
      lastOutOfBoundsSeek = (layoutRevision, bounds.width, range.location)
      layout.ensureLayout(for: prefix)
      if let resolved = caretSelectionRect(for: range) {
        rect = document.convert(resolved, from: self)
      }
    }
    let padding = min(12, max(0, (visible.height - rect.height) / 2))
    var target = visible
    if rect.maxY > visible.maxY {
      target.origin.y = rect.maxY + padding - visible.height
    } else if rect.minY < visible.minY {
      target.origin.y = rect.minY - padding
    } else { return }
    let constrained = clip.constrainBoundsRect(target)
    guard abs(constrained.minY - clip.bounds.minY) >= 0.5 else { return }
    // The outer clip moves independently of TextKit. Anchor long seeks
    // before redraw so an estimated paragraph origin cannot move the caret.
    if usesViewportSizing, !estimatesDocumentHeight, let storage = textStorage,
      range.location == HaruBlockSentinel.logicalLength(of: storage),
      abs(constrained.minY - visible.minY) > visible.height,
      let layout = textLayoutManager, let content = layout.textContentManager,
      let location = content.location(content.documentRange.location, offsetBy: range.location) {
      let controller = layout.textViewportLayoutController
      let anchor = controller.relocateViewport(to: location)
      if caret.minY > bounds.maxY + visible.height {
        // A cold line can lie far beyond the measured document. Center its
        // viewport anchor within the final screen before AppKit redraws.
        let target = bounds.maxY - textContainerInset.height - caret.height
        controller.adjustViewport(byVerticalOffset: target - controller.viewportBounds.height / 2 - anchor)
      }
    }
    clip.scroll(to: constrained.origin)
    parent.reflectScrolledClipView(clip)
  }
  #if HARU_BENCH
  lazy var editorBoard = NSPasteboard.withUniqueName()
  #else
  private var editorBoard: NSPasteboard { .general }
  #endif

  private static weak var promisedCopy: EditorClipboardProvider?
  private static var copyBoard: NSPasteboard.Name?
  private static var copyGeneration = -1
  private static var copyFont: NSFont?
  private static var copyWidth: CGFloat = 0
  private weak var lastCopy: EditorClipboardProvider?
  private var preparedCopy: EditorClipboardProvider?
  private var preparingCopy = false

  // Start expensive external representations during the idle interval after
  // Select All. A synchronous copy still works before this block gets to run.
  private func prepareSelectedDocument() {
    guard richEditing, usesViewportSizing, let storage = textStorage,
      selectedRange().length == HaruBlockSentinel.logicalLength(of: storage)
    else {
      preparedCopy = nil
      return
    }
    guard !preparingCopy, preparedCopy == nil else { return }
    preparingCopy = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.preparingCopy = false
      guard let storage = self.textStorage, self.richEditing, self.usesViewportSizing, self.projection.canExportSelection,
        self.selectedRange().length == HaruBlockSentinel.logicalLength(of: storage), !self.hasMarkedText(),
        self.lastCopy == nil || self.copyLayout != self.layoutRevision else { return }
      let range = HaruBlockSentinel.clampRange(self.selectedRange(), in: storage)
      self.preparedCopy = EditorClipboardProvider(snapshot: HaruBlockSentinel.strip(from: storage.attributedSubstring(from: range)),
        codec: self.projection.session.extensions.export)
    }
  }
  private var copyRevision: UInt64?
  private var copyLayout: UInt64?

  private func localCopy(on board: NSPasteboard) -> EditorClipboardProvider? {
    guard Self.copyBoard == board.name, Self.copyGeneration == board.changeCount,
      Self.copyFont == baseFont, Self.copyWidth == bounds.width else { return nil }
    return Self.promisedCopy
  }

  private func writeSelection(_ storage: NSTextStorage, range: NSRange) -> Bool {
    let board = editorBoard
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    let clampedRange = HaruBlockSentinel.clampRange(range, in: storage)
    guard clampedRange.length > 0, projection.canExportSelection,
      let resources = EditorPaste.exportResources(in: storage, range: clampedRange, describe: describeAttachment)
    else { return false }
    let fullDoc = clampedRange.length == logicalLen
    // Copy followed immediately by Cut should not enqueue a second export.
    if richEditing, fullDoc, let lastCopy,
      localCopy(on: board) === lastCopy, copyRevision == documentRevision,
      copyLayout == layoutRevision, lastCopy.snapshot.string == HaruBlockSentinel.logicalString(of: storage) { return true }
    let ready = richEditing && fullDoc ? preparedCopy : nil
    preparedCopy = nil
    let snapshot = HaruBlockSentinel.strip(from: ready?.snapshot ?? storage.attributedSubstring(from: clampedRange))
    // Large partial selections can promise external formats too.
    let provider = richEditing ? ready ?? EditorClipboardProvider(snapshot: snapshot, codec: projection.session.extensions.export) : nil
    let item = provider?.item() ?? Formatting.clipboardItem(snapshot, codec: projection.session.extensions.export)
    if richEditing, !sourceMode, let data = projection.copySlice(in: storage, range: clampedRange, authorized: resources) {
      item.setData(data, forType: .init(HaruClipboardTypes.sliceID))
    }
    board.clearContents()
    guard board.writeObjects([item]) else { return false }
    lastCopy = fullDoc ? provider : nil
    copyRevision = documentRevision
    copyLayout = layoutRevision
    Self.promisedCopy = lastCopy
    Self.copyBoard = board.name
    Self.copyGeneration = board.changeCount
    Self.copyFont = baseFont
    Self.copyWidth = bounds.width
    return true
  }

  override func copy(_ sender: Any?) {
    guard selectedRange().length > 0, let storage = textStorage else { return }
    _ = writeSelection(storage, range: selectedRange())
  }
  override func cut(_ sender: Any?) {
    guard isEditable, !hasMarkedText(), selectedRange().length > 0, let storage = textStorage else {
      return
    }
    let logicalLen = HaruBlockSentinel.logicalLength(of: storage)
    let range = HaruBlockSentinel.clampRange(selectedRange(), in: storage)
    guard range.length > 0, writeSelection(storage, range: range) else { return }
    if richEditing && range.length == logicalLen {
      applyReplacement(EditorReplacement(range, NSAttributedString(string: ""), select: false),
        removedSnapshot: lastCopy?.snapshot, origin: .cut, intent: .cut, policy: .isolate)
    } else if richEditing, !sourceMode,
      let patch = ListProjection.deletion(in: storage, selection: range, projection: projection) {
      applyReplacement(patch, origin: .cut, intent: .cut, policy: .isolate)
      sanitizeTypingAttributes()
    } else {
      replaceListText("", in: range, origin: .cut, intent: .cut, policy: .isolate)
    }
  }

  var attach: ((Data, String) -> Void)?
  var attachBatch: (([(Data, String)]) -> Bool)?
  @discardableResult func attachFiles(_ files: [(Data, String)]) -> Bool {
    if let attachBatch { return attachBatch(files) }
    guard let attach else { return false }
    for (data, name) in files { attach(data, name) }
    return !files.isEmpty
  }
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
    if attach != nil, sender.draggingPasteboard.availableType(from: [.fileURL]) != nil {
      guard isEditable, !hasMarkedText(),
        let urls = sender.draggingPasteboard.readObjects(
          forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
        !urls.isEmpty, let files = try? HaruClipboard.readFiles(urls) else { return false }
      let offset = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
      guard offset <= string.utf16.count else { return false }
      let previous = selectedRange()
      setSelectedRange(NSRange(location: offset, length: 0))
      if attachFiles(files) { return true }
      setSelectedRange(previous)
      return false
    }
    return super.performDragOperation(sender)
  }
  static let mediaPasteboardTypes: [NSPasteboard.PasteboardType] = [
    .fileURL,
    HaruClipboardTypes.svg,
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
      .init(HaruClipboardTypes.sliceID),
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
    if item.action == #selector(undo(_:)) {
      return allowsUndo && editorHistory.canUndo
    }
    if item.action == #selector(redo(_:)) {
      return allowsUndo && editorHistory.canRedo
    }
    if item.action == #selector(paste(_:)) {
      return canPasteFromPasteboard(editorBoard)
    }
    if item.action == #selector(pasteAsPlainText(_:)) {
      guard isEditable, !hasMarkedText() else { return false }
      return editorBoard.availableType(from: [.string]) != nil
    }
    return super.validateUserInterfaceItem(item)
  }

  override func pasteAsPlainText(_ sender: Any?) {
    guard isEditable, !hasMarkedText() else { return }
    let board = editorBoard
    guard let plain = board.string(forType: .string) else { return }
    if richEditing, !sourceMode, let storage = textStorage {
      let range = selectedRange()
      replaceRich(range, with: EditorPaste.literal(plain, in: storage, selection: range),
        origin: .paste, intent: .paste, policy: .isolate)
      sanitizeTypingAttributes()
    } else {
      replaceListText(plain, in: selectedRange(), origin: .paste, intent: .paste, policy: .isolate)
    }
  }
  override func paste(_ sender: Any?) {
    guard isEditable, !hasMarkedText(), let storage = textStorage else { return }
    let board = editorBoard
    guard let item = board.pasteboardItems?.first else {
      activePasteIntent = true
      defer { activePasteIntent = false }
      return super.paste(sender)
    }
    let range = selectedRange()
    if richEditing, !sourceMode, let data = item.data(forType: .init(HaruClipboardTypes.sliceID)),
      range.length == 0 || HaruClipboardPlanner.safePasteURL(item.string(forType: .URL) ?? item.string(forType: .string) ?? "") == nil,
      let patch = projection.pasteSlice(data, in: storage, range: range, resolve: makeAttachment, configure: wireMedia) {
      applyReplacement(patch, origin: .paste, intent: .paste)
      sanitizeTypingAttributes()
      return
    }
    let result = EditorPaste.route(
      extensions: projection.session.extensions,
      storage: storage, selection: range, rich: richEditing,
      plain: item.string(forType: .string), uri: item.string(forType: .URL),
      markdown: item.string(forType: Formatting.source) ?? item.string(forType: Formatting.standardMarkdown),
      native: item.data(forType: Formatting.nativeFragmentType),
      resolve: resolveClipboardAttachment,
      copiedEmbeds: Formatting.readEmbeds(item).map { DocumentEmbed(offset: $0.0, id: $0.1) },
      local: makeAttachment, configure: wireMedia,
      attachments: { attach == nil ? [] : HaruClipboard.readMacAttachments(from: board) },
      readText: { Formatting.read(item, selectedText: $0) })
    switch result {
    case .rich(let part):
      replaceRich(range, with: part, origin: .paste, intent: .paste, policy: .isolate)
      sanitizeTypingAttributes()
    case .text(let value):
      if !richEditing, EditorPaste.insideFence(string, at: range.location) {
        replaceListText(value, in: range, origin: .paste, intent: .paste, policy: .isolate)
      } else {
        pasteText(value, from: item)
      }
    case .attachments(let files):
      attachFiles(files)
    case .handled: break
    case .fallback:
      activePasteIntent = true
      defer { activePasteIntent = false }
      super.paste(sender)
    }
  }

  private func resolveClipboardAttachment(_ embed: HaruClipboardEmbed) -> HaruEmbedAttachment? {
    let attachment = EditorPaste.resolve(embed, local: makeAttachment, importEmbed: importEmbed)
    if let attachment { wireMedia(attachment) }
    return attachment
  }

  func pasteNativeFragment(_ fragment: HaruRichClipboardFragment) {
    guard isEditable, !hasMarkedText(), richEditing,
      fragment.embeds.allSatisfy({ EditorPaste.canReference($0.embedID) }) else { return }
    let part = fragment.attributed(resolve: resolveClipboardAttachment)
    replaceRich(selectedRange(), with: part, origin: .paste, intent: .paste, policy: .isolate)
    sanitizeTypingAttributes()
  }

  func pasteText(_ value: String, from item: NSPasteboardItem) {
    guard isEditable, !hasMarkedText() else { return }
    let copiedEmbeds = Formatting.readEmbeds(item)
    if richEditing {
      if let storage = textStorage, case .code(let language) = RichDocument.insertionContext(in: storage, at: selectedRange().location) {
        replaceRich(selectedRange(), with: NSAttributedString(string: value, attributes: [RichRun.key("fence"): language]),
          origin: .paste, intent: .paste, policy: .isolate)
        return
      }
      if let fragment = Formatting.readNativeFragment(item),
        item.string(forType: .string) == value || item.string(forType: Formatting.source) == value
      {
        pasteNativeFragment(fragment)
        return
      }
      let part = EditorPaste.richText(value, extensions: projection.session.extensions,
        embeds: copiedEmbeds.map { DocumentEmbed(offset: $0.0, id: $0.1) },
        local: makeAttachment, configure: wireMedia)
      replaceRich(selectedRange(), with: part, origin: .paste, intent: .paste, policy: .isolate)
      sanitizeTypingAttributes()
      return
    }
    if !EditorPaste.insideFence(string, at: selectedRange().location),
      let fragment = Formatting.readNativeFragment(item), !fragment.embeds.isEmpty, fragment.runs.isEmpty,
      item.string(forType: Formatting.source) == value,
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
          built.addAttribute(.attachment, value: attachment, range: NSRange(location: embed.offset, length: 1))
        }
      }
      forcedNativeIntent = (.paste, .paste, .isolate)
      if shouldChangeText(in: range, replacementString: fragment.text) {
        storage.replaceCharacters(in: range, with: built)
        setSelectedRange(NSRange(location: range.location + built.length, length: 0))
        didChangeText()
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
          EditorPaste.canReference(id), let attachment = makeAttachment?(id), !attachment.isUnavailable
        {
          built.addAttribute(.attachment, value: attachment, range: NSRange(location: offset, length: 1))
        }
      }
      forcedNativeIntent = (.paste, .paste, .isolate)
      if shouldChangeText(in: range, replacementString: value) {
        storage.replaceCharacters(in: range, with: built)
        setSelectedRange(NSRange(location: range.location + built.length, length: 0))
        didChangeText()
      }
      return
    }
    replaceListText(value, in: selectedRange(), origin: .paste, intent: .paste, policy: .isolate)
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
    let range = NSRange(location: offset, length: 0)
    revealFold(containing: range)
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
  private var singleCaret: Bool {
    isEditable && !hasMarkedText() && selectedRanges.count == 1 && selectedRange().length == 0
  }

  // Only committed single-space input triggers a shortcut. Pasting or loading
  // a document never runs the rules over its contents.
  override func insertText(_ input: Any, replacementRange range: NSRange) {
    if projection.session.composition.isComposing {
      let nested = changingMarkedText
      changingMarkedText = true
      super.insertText(input, replacementRange: range)
      changingMarkedText = nested
      settleComposition()
      return
    }
    let value = (input as? NSAttributedString)?.string ?? input as? String
    if !applying, input is String, value == "\t", range.location == NSNotFound || range == selectedRange(),
      handleTab(backwards: false) { return }
    if !sourceMode, !hasMarkedText(), let block = selectedBlock(),
      range.location == NSNotFound || range == selectedRange()
    {
      let textValue = value ?? ""
      let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
      let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
      let replacement = NSAttributedString(string: textValue, attributes: bodyAttrs)
      suppressEmbedSnap = true
      defer { suppressEmbedSnap = false }
      replaceRich(block, with: replacement)
      setSelectedRange(NSRange(location: block.location + textValue.utf16.count, length: 0))
      sanitizeTypingAttributes()
      return
    }
    if richEditing, !applying, !hasMarkedText(), let value, input is String {
      if richInput(value, range: range) { return }
      let preservedTyping = typingAttributes
      removeTrailingSentinelIfTouchingEOF(range)
      if preservedTyping[RichRun.key("heading")] != nil
        || preservedTyping[RichRun.key("quote")] != nil
        || preservedTyping[RichRun.key("fence")] != nil
      {
        setTypingAttributesIfNeeded(preservedTyping)
      }
      return super.insertText(input, replacementRange: range)
    }
    if !sourceMode, value == " ", singleCaret, !insideCode(selectedRange().location),
      range.location == NSNotFound || range == selectedRange(),
      selectedRange().location > 0
    {
      let s = string as NSString
      let previous = s.character(at: selectedRange().location - 1)
      guard let scalar = Unicode.Scalar(previous), "-*+.)]".unicodeScalars.contains(scalar) else {
        removeTrailingSentinelIfTouchingEOF(range)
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
    removeTrailingSentinelIfTouchingEOF(range)
    super.insertText(input, replacementRange: range)
  }

  private var applying = false
  // Use one native replacement so undo restores both the edit and every
  // derived sibling number. Exclude unaffected paragraphs from the undo record.
  private func apply(
    _ result: String,
    selection: NSRange,
    origin: EditOrigin = .userKeyboard,
    intent: EditIntent = .structural,
    policy: HistoryPolicy = .isolate
  ) {
    guard let change = Writing.commandChange(from: string, to: result), let storage = textStorage else { return }
    let selectionBefore = historyBookmark()
    let removed = storage.attributedSubstring(from: change.range)
    pendingNativeEdit = nil
    beginCommand(origin: origin, intent: intent, policy: policy)
    requestedSelection = selection
    defer { endCommand(); requestedSelection = nil }
    breakUndoCoalescing()
    super.insertText(change.replacement, replacementRange: change.range)
    if allowsUndo, !editorHistory.isReplaying {
      let insertedRange = NSRange(location: change.range.location, length: change.replacement.utf16.count)
      let inserted = NSMaxRange(insertedRange) <= storage.length
        ? storage.attributedSubstring(from: insertedRange)
        : NSAttributedString(string: change.replacement)
      editorHistory.record(
        origin: origin,
        intent: intent,
        policy: policy,
        operation: .replaceText(TextReplacementOp(
          range: change.range, removed: removed, inserted: inserted)),
        selectionBefore: selectionBefore,
        selectionAfter: SelectionBookmark(range: selection)
      )
    }
    if selectedRange() != selection, Writing.sameText(string, result) { setSelectedRange(selection) }
    breakUndoCoalescing()
  }

  private func replaceListText(
    _ text: String,
    in range: NSRange,
    origin: EditOrigin = .userKeyboard,
    intent: EditIntent = .structural,
    policy: HistoryPolicy = .isolate
  ) {
    if richEditing {
      replaceRich(range, with: NSAttributedString(string: text), origin: origin, intent: intent, policy: policy)
      return
    }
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
    apply(normalized, selection: NSRange(location: max(0, min(caret, (normalized as NSString).length)), length: 0),
      origin: origin, intent: intent, policy: policy)
  }

  override func shouldChangeText(in range: NSRange, replacementString value: String?) -> Bool {
    if !projection.session.composition.shouldTriggerInputRules {
      return super.shouldChangeText(in: range, replacementString: value)
    }
    if richEditing, !sourceMode, !applying, !hasMarkedText(), replay == nil,
      !editorHistory.isReplaying, value != nil, let storage = textStorage,
      !ListProjection.permitsNativeEdit(range, in: storage) { return false }
    if !folds.isEmpty, revealFold(containing: range) { return false }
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
    guard super.shouldChangeText(in: range, replacementString: value) else { return false }
    if replay == nil, !applying, !hasMarkedText(), !editorHistory.isReplaying,
      range.location != NSNotFound, NSMaxRange(range) <= (textStorage?.length ?? 0)
    {
      if richEditing, !sourceMode, isEditable, value == "", range.length > 0,
        selectedRanges.count == 1, range == selectedRange(), let storage = textStorage,
        let patch = ListProjection.deletion(in: storage, selection: range, projection: projection) {
        applyReplacement(patch)
        sanitizeTypingAttributes()
        return false
      }
      removeTrailingSentinelIfTouchingEOF(range)
      let style = resolveNativeEditStyle(range: range, replacement: value)
      transactions.begin(
        selectedRange(), owner: .native,
        origin: style.origin, intent: style.intent, policy: style.policy
      )
      pendingNativeEdit = PendingNativeEdit(
        range: range,
        removed: textStorage?.attributedSubstring(from: range) ?? NSAttributedString(),
        selectionBefore: historyBookmark(),
        origin: style.origin,
        intent: style.intent,
        policy: style.policy,
        storageLengthBefore: textStorage?.length ?? 0
      )
    }
    if let value, !applying, replay == nil, !hasMarkedText(),
      undoManager?.isUndoing != true, undoManager?.isRedoing != true {
      suggestionEdit?(range, value)
    }
    if let value { editedSpan = NSRange(location: range.location, length: value.utf16.count) }
    return true
  }

  /// Classifies one platform-delivered text change into semantic history terms.
  private func resolveNativeEditStyle(
    range: NSRange,
    replacement value: String?
  ) -> (origin: EditOrigin, intent: EditIntent, policy: HistoryPolicy) {
    if let forced = forcedNativeIntent {
      forcedNativeIntent = nil
      return forced
    }
    if activePasteIntent {
      activePasteIntent = false
      return (.paste, .paste, .isolate)
    }
    if activeCutIntent {
      activeCutIntent = false
      return (.cut, .cut, .isolate)
    }
    let replacement = value ?? ""
    if replacement.isEmpty, range.length > 0 {
      let removed = textStorage?.attributedSubstring(from: range).string ?? ""
      // Paragraph joins, whole-block deletions and multi-character
      // selections are atomic structural edits; repeated single-character
      // Backspace/Delete coalesce into one contiguous event.
      if removed.contains("\n") || range.length > 1 {
        return (.userKeyboard, .structural, .isolate)
      }
      return (.userKeyboard, activeNativeDeleteIntent ?? .deleteBackward, .coalesce)
    }
    if replacement == "\n" { return (.userKeyboard, .structural, .isolate) }
    // A single typed character can span multiple UTF-16 units.
    if range.length > 0 || !replacement.dropFirst().isEmpty {
      return (.userKeyboard, .replaceSelection, .isolate)
    }
    return (.userKeyboard, .typing, .coalesce)
  }

  /// Records the committed native change once its storage mutation is complete.
  private func commitPendingNativeHistory() {
    guard let pending = pendingNativeEdit else { return }
    pendingNativeEdit = nil
    guard allowsUndo, !projection.compositionConflicted, !applying, !editorHistory.isReplaying, let storage = textStorage else { return }
    let insertedLength = max(0, storage.length - (pending.storageLengthBefore - pending.removed.length))
    let location = min(pending.range.location, storage.length)
    let length = min(insertedLength, storage.length - location)
    guard pending.removed.length > 0 || insertedLength > 0 else { return }
    let inserted = storage.attributedSubstring(from: NSRange(location: location, length: length))
    let after = selectedRange()
    lastEditSelectionAfter = after
    editorHistory.record(
      origin: pending.origin,
      intent: pending.intent,
      policy: pending.policy,
      operation: .replaceText(TextReplacementOp(
        range: pending.range,
        removed: pending.removed,
        inserted: inserted
      )),
      selectionBefore: pending.selectionBefore,
      selectionAfter: SelectionBookmark(range: after), awaitingPublication: true
    )
  }

  @discardableResult func toggleCheck(at position: Int) -> Bool {
    let s = string as NSString
    guard isEditable, !hasMarkedText(), position >= 0, position < s.length else { return false }
    if richEditing {
      guard [0x2610,0x2611].contains(s.character(at: position)), !insideCode(position) else { return false }
      guard let storage = textStorage, let patch = ListProjection.toggle(at: position, in: storage,
        selection: selectedRange(), projection: projection) else { return false }
      applyReplacement(patch)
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
    geometry.inlineIconRect(at: index, font: font)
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

  func blockBounds(for range: NSRange, ensureLayout: Bool = true) -> NSRect? {
    geometry.blockBounds(for: range, ensureLayout: ensureLayout)
  }

  // Background decorations and foreground links share one range for this
  // draw pass. Never retain it across edits or viewport changes.
  private var drawingRange: (rect: NSRect, range: NSRange?)?

  /// Cover the intersecting paragraphs and one neighboring line per edge.
  func visibleTextRange(for rect: NSRect) -> NSRange {
    guard let storage = textStorage, storage.length > 0 else {
      return NSRange(location: 0, length: 0)
    }
    if let cached = drawingRange, cached.rect == rect, let range = cached.range { return range }
    let ns = storage.mutableString
    // Insertion hit testing resolves glyph positions, bidi affinity and
    // selections. Drawing only needs the paragraph edges in container space.
    let origin = textContainerOrigin
    // Walk only already laid-out fragments for drawing. Point hit testing
    // can trigger synchronous layout all the way across a scroll jump.
    if drawingRange != nil, usesViewportSizing, let layout = textLayoutManager,
      let manager = layout.textContentManager,
      let viewport = layout.textViewportLayoutController.viewportRange {
      let top = rect.minY - origin.y
      let bottom = rect.maxY - origin.y
      var first: (any NSTextLocation)?
      var last: (any NSTextLocation)?
      layout.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
        guard fragment.rangeInElement.location.compare(viewport.endLocation) == .orderedAscending else { return false }
        let frame = fragment.layoutFragmentFrame
        if frame.minY > bottom { return false }
        if frame.maxY >= top {
          first = first ?? fragment.rangeInElement.location
          last = fragment.rangeInElement.endLocation
        }
        return true
      }
      if let first, let last {
        let start = manager.offset(from: manager.documentRange.location, to: first)
        let end = manager.offset(from: manager.documentRange.location, to: last)
        if start >= 0, start < end, end <= ns.length {
          let result = ns.lineRange(for: NSRange(location: max(0, start - 1),
            length: min(ns.length, end + 1) - max(0, start - 1)))
          drawingRange?.range = result
          return result
        }
      }
    }
    func edge(_ y: CGFloat, bottom: Bool) -> Int {
      let point = CGPoint(x: max(1, bounds.midX - origin.x), y: y - origin.y)
      if point.y <= 0 { return 0 }
      if let layout = textLayoutManager, let manager = layout.textContentManager,
        let fragment = layout.textLayoutFragment(for: point),
        point.y >= fragment.layoutFragmentFrame.minY, point.y <= fragment.layoutFragmentFrame.maxY
      {
        let range = fragment.rangeInElement
        let location = bottom ? range.endLocation : range.location
        return manager.offset(from: manager.documentRange.location, to: location)
      }
      // Hit testing a gap between paragraphs can typeset every intervening
      // offscreen paragraph. Use the current TextKit viewport as a bound.
      if usesViewportSizing, let layout = textLayoutManager, let manager = layout.textContentManager,
        let viewport = layout.textViewportLayoutController.viewportRange,
        layout.textViewportLayoutController.viewportBounds.contains(point) {
        return manager.offset(from: manager.documentRange.location,
          to: bottom ? viewport.endLocation : viewport.location)
      }
      return characterIndexForInsertion(at: NSPoint(x: bottom ? bounds.maxX - 2 : bounds.minX + 2, y: y))
    }
    let top = edge(rect.minY, bottom: false)
    let bottom = edge(rect.maxY, bottom: true)
    let clampedTop = max(0, min(top, storage.length - 1))
    let clampedBottom = max(clampedTop, min(bottom, storage.length - 1))
    var start = ns.lineRange(for: NSRange(location: clampedTop, length: 0)).location
    if start > 0 { start = ns.lineRange(for: NSRange(location: start - 1, length: 0)).location }
    var end = NSMaxRange(ns.lineRange(for: NSRange(location: clampedBottom, length: 0)))
    if end < storage.length {
      end = NSMaxRange(ns.lineRange(for: NSRange(location: end, length: 0)))
    }
    end = min(storage.length, end)
    let result = NSRange(location: start, length: max(0, end - start))
    if drawingRange?.rect == rect { drawingRange?.range = result }
    return result
  }

  /// Unified outer card geometry for code, Mermaid source, and LaTeX source blocks.
  /// Derives cleanly from `HaruBlockLayoutMetrics` without language-specific padding hacks.
  func codeBlockCardRect(
    for range: NSRange,
    storage: NSTextStorage,
    ensureLayout: Bool = false
  ) -> NSRect? {
    guard range.length > 0, NSMaxRange(range) <= storage.length,
      var box = blockBounds(for: range, ensureLayout: ensureLayout)
    else { return nil }
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    let metrics = HaruBlockLayoutMetrics.forScale(HaruDocumentTypography.scale(for: base))
    let origin = textContainerOrigin
    let containerWidth = textContainer?.size.width ?? bounds.width
    box.origin.x = origin.x
    box.size.width = max(box.size.width, containerWidth)
    if let pStyle = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle {
      let extraTop = max(0, pStyle.paragraphSpacingBefore - metrics.codeTopPadding)
      box.origin.y += extraTop
      box.size.height -= extraTop
    }
    if let endStyle = storage.attribute(.paragraphStyle, at: NSMaxRange(range) - 1, effectiveRange: nil) as? NSParagraphStyle {
      let extraBottom = max(0, endStyle.paragraphSpacing - metrics.codeBottomPadding)
      box.size.height -= extraBottom
      if endStyle.paragraphSpacing < metrics.codeBottomPadding {
        box.size.height += metrics.codeBottomPadding - endStyle.paragraphSpacing
      }
    }
    if box.size.height < metrics.emptySourceMinHeight {
      box.size.height = metrics.emptySourceMinHeight
    }
    return box.height > 4 ? box : nil
  }

  /// Unified outer card geometry for rendered Mermaid and LaTeX block previews.
  func previewBlockCardRect(
    for range: NSRange,
    storage: NSTextStorage,
    ensureLayout: Bool = false
  ) -> NSRect? {
    guard range.length > 0, NSMaxRange(range) <= storage.length,
      var box = blockBounds(for: range, ensureLayout: ensureLayout)
    else { return nil }
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    let metrics = HaruBlockLayoutMetrics.forScale(HaruDocumentTypography.scale(for: base))
    let origin = textContainerOrigin
    let containerWidth = textContainer?.size.width ?? bounds.width
    box.origin.x = origin.x
    box.size.width = max(box.size.width, containerWidth)
    if let pStyle = storage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle {
      let extraTop = max(0, pStyle.paragraphSpacingBefore - metrics.topPadding)
      box.origin.y += extraTop
      box.size.height -= extraTop
    }
    if let endStyle = storage.attribute(.paragraphStyle, at: NSMaxRange(range) - 1, effectiveRange: nil) as? NSParagraphStyle {
      let extraBottom = max(0, endStyle.paragraphSpacing - metrics.bottomPadding)
      box.size.height -= extraBottom
    }
    if box.size.height < metrics.emptySourceMinHeight {
      box.size.height = metrics.emptySourceMinHeight
    }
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
    let point = convert(event.locationInWindow, from: nil)
    if window?.interaction.permits(.hover, self) == true {
      updateCodeBlockHover(at: point)
    } else {
      hideCodeBlockOverlay()
    }
    updateMoveHandle(at: point)
  }

  override func mouseExited(with event: NSEvent) {
    super.mouseExited(with: event)
    hideCodeBlockOverlay()
    hideMoveHandle()
  }

  override func scrollWheel(with event: NSEvent) {
    super.scrollWheel(with: event)
    moveHandleView?.layer?.removeAnimation(forKey: GutterMotion.key)
    hideMoveHandle()
  }

  // A single decorated block can contain thousands of syntax attribute
  // changes. Cache one span per decoration until storage changes, never
  // geometry (which depends on the current width and viewport).
  // Cache only a single visual line, relative to its paragraph. Never
  // retain TextKit fragments or reuse geometry after a reflow.
  private struct PillGeometry {
    weak var line: NSTextLineFragment?
    let rect: NSRect
  }
  private var pillGeometry: [NSRange: PillGeometry] = [:]
  #if HARU_BENCH
    func clearPillGeometryForBenchmark() { pillGeometry.removeAll(keepingCapacity: true) }
  #endif

  private var decorationSpans: [NSAttributedString.Key: NSRange] = [:]
  private var gutterLines: (block: NSRange, starts: [Int])?

  private func decorationSpan(_ key: NSAttributedString.Key, at offset: Int, in storage: NSTextStorage) -> NSRange {
    if let span = decorationSpans[key], NSLocationInRange(offset, span) { return span }
    var span = NSRange()
    _ = storage.attribute(key, at: offset, longestEffectiveRange: &span,
      in: NSRange(location: 0, length: storage.length))
    if projection.onStorageEdit != nil { decorationSpans[key] = span }
    return span
  }

  private var gutterLabels = [Int: (line: CTLine, width: CGFloat)]()
  private var gutterFont: NSFont?

  private func gutterLabel(_ number: Int, font: NSFont) -> (line: CTLine, width: CGFloat) {
    if gutterFont != font {
      gutterLabels.removeAll(keepingCapacity: true)
      gutterFont = font
    }
    if let cached = gutterLabels[number] { return cached }
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(number)", attributes: [
      .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
    ]))
    let label = (line, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
    if gutterLabels.count >= 256 { gutterLabels.removeAll(keepingCapacity: true) }
    gutterLabels[number] = label
    return label
  }

  private func gutterNumber(at position: Int, block: NSRange, text: NSString) -> Int {
    guard position > block.location else { return 1 }
    if gutterLines?.block != block { gutterLines = (block, [block.location]) }
    // Extend the index only up to the first visible line. Reverse scrolling
    // then needs just a binary search, even near the end of a long fence.
    while let cursor = gutterLines?.starts.last, cursor < position {
      let next = NSMaxRange(text.lineRange(for: NSRange(location: cursor, length: 0)))
      guard next > cursor else { break }
      gutterLines?.starts.append(next)
    }
    guard let starts = gutterLines?.starts else { return 1 }
    var low = 0, high = starts.count
    while low < high {
      let mid = (low + high) / 2
      if starts[mid] <= position { low = mid + 1 } else { high = mid }
    }
    if projection.onStorageEdit == nil { gutterLines = nil }
    return low
  }

  func updateCodeBlockHover(at point: NSPoint) {
    guard window?.interaction.permits(.hover, self) == true else { hideCodeBlockOverlay(); return }
    guard !codeDropdown.isShown else { return }
    let trace = HaruEditorTrace.begin("updateCodeBlockHover")
    defer { trace.end() }
    HaruEditorTrace.count("updateCodeBlockHover.events")
    guard richEditing, !sourceMode, let storage = textStorage, storage.length > 0 else {
      hideCodeBlockOverlay()
      return
    }
    // Hit-test the visible fragment first; mouse movement never scans the document.
    let local = NSPoint(x: bounds.midX - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
    let probe: Int
    if let layout = textLayoutManager, let manager = layout.textContentManager,
      let fragment = layout.textLayoutFragment(for: local),
      local.y >= fragment.layoutFragmentFrame.minY, local.y < fragment.layoutFragmentFrame.maxY {
      probe = min(storage.length - 1, max(0, manager.offset(from: manager.documentRange.location,
        to: fragment.rangeInElement.location)))
    } else {
      probe = min(max(0, characterIndexForInsertion(at: point)), storage.length - 1)
    }
    HaruEditorTrace.count("updateCodeBlockHover.blocksScanned")
    var block = NSRange()
    let text = storage.string as NSString
    let start = text.lineRange(for: NSRange(location: probe, length: 0)).location
    let control: BlockControl
    if text.character(at: start) == 0xfffc,
      let (object, range) = WritingObject.read(storage, at: start), !object.isDate, object.value != "1",
      start + 1 == storage.length || text.character(at: start + 1) == 10 {
      block = range
      control = .preview(object)
    } else if storage.attribute(Formatting.codeBlockLine, at: probe, effectiveRange: nil) != nil,
      let fence = storage.attribute(RichRun.key("fence"), at: probe, effectiveRange: nil) as? String {
      block = decorationSpan(RichRun.key("fence"), at: probe, in: storage)
      control = ["latex-source", "mermaid-source"].contains(fence) ? .source(fence) : .code(fence)
    } else if storage.attribute(RichRun.key("tableHeader"), at: start, effectiveRange: nil) == nil,
      storage.attribute(RichRun.key("tableRow"), at: start, effectiveRange: nil) == nil,
      let quote = storage.attribute(RichRun.key("quote"), at: start, effectiveRange: nil) as? String {
      block = decorationSpan(RichRun.key("quote"), at: start, in: storage)
      control = .quote(quote)
    } else {
      hideCodeBlockOverlay()
      return
    }
    let visible = visibleTextRange(for: visibleRect)
    let part = NSIntersectionRange(block, visible)
    let box: NSRect
    if case .preview = control, let frame = previewBlockCardRect(for: block, storage: storage, ensureLayout: true) {
      box = frame
    } else if part.length > 0, let visibleBox = codeBlockCardRect(for: part, storage: storage) {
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
    if hoveredCodeBlockRange == block, codeOverlayBar?.isHidden == false { return }
    hoveredCodeBlockRange = block
    hoveredControl = control
    showCodeBlockOverlay(in: box, control: control)
  }

  private func showCodeBlockOverlay(in cardRect: NSRect, control: BlockControl) {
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
    codeMoreButton?.isHidden = true
    langBtn.action = #selector(renderHoveredBlock(_:))
    switch control {
    case .preview(let object): langBtn.title = object.diagram ? "Edit Mermaid" : "Edit LaTeX"
    case .quote(let value):
      langBtn.title = value == "1" ? "Quote ▾" : "Callout ▾"
      langBtn.action = #selector(openQuoteMenu(_:))
    case .source(let language): langBtn.title = language == "latex-source" ? "Render formula" : "Render diagram"
    case .code(let language):
      codeMoreButton?.isHidden = false
      langBtn.title = HaruSyntaxTheme.displayLabel(for: language)
      langBtn.action = #selector(openCodeLanguageMenu(_:))
    }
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
    guard !codeDropdown.isShown else { return }
    hoveredCodeBlockRange = nil
    hoveredControl = nil
    codeOverlayBar?.isHidden = true
  }

  @objc private func openQuoteMenu(_ sender: NSButton) {
    guard case .quote(let current) = hoveredControl else { return }
    let menu = NSMenu()
    for (title, value) in [("Text", ""), ("Quote", "1"), ("Callout", "NOTE")] {
      let item = NSMenuItem(title: title, action: #selector(convertQuote(_:)), keyEquivalent: "")
      item.representedObject = value
      item.target = self
      if current == value { item.state = .on }
      menu.addItem(item)
    }
    codeDropdown.show(menu, from: sender) { [weak self] in
      DispatchQueue.main.async { self?.hideCodeBlockOverlay() }
    }
  }

  @objc private func convertQuote(_ sender: NSMenuItem) {
    guard isEditable, !hasMarkedText(), case .quote(let current) = hoveredControl,
      let value = sender.representedObject as? String, value != current,
      let range = hoveredCodeBlockRange, let storage = textStorage, NSMaxRange(range) <= storage.length,
      storage.attribute(RichRun.key("quote"), at: range.location, effectiveRange: nil) as? String == current else { return }
    let part = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
    let all = NSRange(location: 0, length: part.length)
    if value.isEmpty { part.removeAttribute(RichRun.key("quote"), range: all) }
    else { part.addAttribute(RichRun.key("quote"), value: value, range: all) }
    applyReplacement(EditorReplacement(range, part, selection: selectedRange()))
    sanitizeTypingAttributes()
  }

  @objc private func renderHoveredBlock(_ sender: Any?) {
    guard isEditable, !hasMarkedText(), let range = hoveredCodeBlockRange,
      let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
    let control = hoveredControl
    hideCodeBlockOverlay()
    window?.makeFirstResponder(self)
    switch control {
    case .preview(let object) where WritingObject.read(storage, at: range.location)?.0 == object:
      editSource(object, replacing: range)
    case .source(let language) where storage.attribute(RichRun.key("fence"), at: range.location, effectiveRange: nil) as? String == language:
      setSelectedRange(NSRange(location: range.location, length: 0))
      _ = exitEditingBlock(repeatKey: false, newParagraph: false)
    default: break
    }
  }

  @objc private func copyHoveredCodeBlock(_ sender: Any?) {
    guard let range = hoveredCodeBlockRange, let storage = textStorage,
      NSMaxRange(range) <= storage.length
    else { return }
    let raw = WritingObject.read(storage, at: range.location)?.0.source
      ?? (storage.string as NSString).substring(with: range)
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
    codeDropdown.show(menu, from: sender) { [weak self] in
      DispatchQueue.main.async { self?.hideCodeBlockOverlay() }
    }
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
    applyReplacement(EditorReplacement(range, updated, selection: selectedRange()))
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
    codeDropdown.show(menu, from: sender) { [weak self] in
      DispatchQueue.main.async { self?.hideCodeBlockOverlay() }
    }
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

  // Keep a small buffer of semantic spans around the viewport. TextKit
  // geometry is still read from the current fragments after each reflow.
  @MainActor private struct DecorationWindow {
    let range: NSRange
    var runs: [NSAttributedString.Key: [(Any, NSRange)]] = [:]

    init(storage: NSTextStorage, visible: NSRange) {
      let start = max(0, visible.location - 768)
      range = NSRange(location: start, length: min(storage.length, NSMaxRange(visible) + 768) - start)
      for key in [Formatting.codeBlockLine, Formatting.quoteBlockLine, Formatting.calloutKind,
        Formatting.tableColumnStops, Formatting.inlineCodePill, RichRun.key("rule")] {
        storage.enumerateAttribute(key, in: range) { value, span, _ in
          if let value { runs[key, default: []].append((value, span)) }
        }
      }
    }

    func draw(_ key: NSAttributedString.Key, in visible: NSRange, _ block: (Any, NSRange) -> Void) {
      guard let spans = runs[key] else { return }
      for (value, span) in spans {
        if span.location >= NSMaxRange(visible) { break }
        let part = NSIntersectionRange(span, visible)
        if part.length > 0 { block(value, part) }
      }
    }
  }
  private var decorationWindow: DecorationWindow?

  override func drawBackground(in rect: NSRect) {
    let trace = HaruEditorTrace.begin("drawBackground")
    var paintedBlockTotal: UInt64 = 0
    defer {
      HaruEditorTrace.count("drawBackground.paintedBlocks", paintedBlockTotal)
      trace.end()
    }
    super.drawBackground(in: rect)
    defer {
      drawSearchHighlights(in: rect)
      if richEditing, !sourceMode, !hasMarkedText(), !selectionCoordinator.previewing {
        geometry.selection(in: visibleRect.intersection(rect)).paint(active: window?.firstResponder === self && window?.isKeyWindow == true)
      }
    }
    guard !sourceMode, let storage = textStorage, storage.length > 0,
      let layout = textLayoutManager, let manager = layout.textContentManager
    else { return }
    let visibleRange = visibleTextRange(for: rect)
    let decorations: DecorationWindow
    if let cached = decorationWindow, NSIntersectionRange(cached.range, visibleRange) == visibleRange {
      decorations = cached
    } else {
      decorations = DecorationWindow(storage: storage, visible: visibleRange)
      if projection.onStorageEdit != nil { decorationWindow = decorations }
    }
    guard !decorations.runs.isEmpty else { return }
    let full = NSRange(location: 0, length: storage.length)
    let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let origin = textContainerOrigin
    let containerWidth = textContainer?.size.width ?? bounds.width
    let pixel = 1.0 / max(1.0, window?.backingScaleFactor ?? 2.0)
    let ns = storage.mutableString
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
    if decorations.runs[RichRun.key("rule")] != nil {
      Formatting.dividerRects(in: storage, visible: visibleRange, layout: layout, origin: origin, width: containerWidth) { rect, range in
        NSColor.separatorColor.setFill()
        rect.fill()
        if !self.selectionCoordinator.previewing, self.selectedRanges.contains(where: { NSIntersectionRange($0.rangeValue, range).length > 0 }) {
          NSColor.controlAccentColor.setStroke()
          let path = NSBezierPath(roundedRect: rect.insetBy(dx: -2, dy: -6), xRadius: 5, yRadius: 5)
          NSColor.controlAccentColor.withAlphaComponent(0.09).setFill()
          path.fill()
          path.lineWidth = 1.5
          path.stroke()
        }
      }
    }
    // Push rounded corners outside the dirty rectangle for continuing blocks.
    func continued(_ box: NSRect, _ block: NSRange) -> NSRect {
      var result = box
      if block.location < visibleRange.location {
        let top = min(box.minY, rect.minY - 32)
        result.origin.y = top
        result.size.height = box.maxY - top
      }
      if NSMaxRange(block) > NSMaxRange(visibleRange) {
        result.size.height = max(result.height, rect.maxY + 32 - result.minY)
      }
      return result
    }

    let logicalLimit = HaruBlockSentinel.logicalLength(of: storage)
    let hasTrailingSentinel = HaruBlockSentinel.hasSentinel(in: storage)

    var paintedBlocks = Set<Int>()
    decorations.draw(Formatting.codeBlockLine, in: visibleRange) { value, range in
      guard value as? Bool == true else { return }
      let rawBlock = self.decorationSpan(Formatting.codeBlockLine, at: range.location, in: storage)
      // Enforce the source-card invariant: every logical source line has exactly one
      // gutter number and belongs to exactly one card; a trailing sentinel never creates
      // an additional logical source line for an initially empty code block.
      let logicalBlock = NSIntersectionRange(rawBlock, NSRange(location: 0, length: logicalLimit))
      guard logicalBlock.length > 0 else { return }
      let endsWithLogicalNL = NSMaxRange(logicalBlock) == logicalLimit
        && logicalLimit > 0
        && ns.character(at: logicalLimit - 1) == 10
      let isEmptySingleLineEOFCard = endsWithLogicalNL && logicalBlock.length == 1
      let includeTrailingSentinel = hasTrailingSentinel
        && endsWithLogicalNL
        && !isEmptySingleLineEOFCard
        && storage.attribute(RichRun.key("fence"), at: logicalLimit, effectiveRange: nil) != nil
      let block = includeTrailingSentinel
        ? NSRange(location: logicalBlock.location, length: storage.length - logicalBlock.location)
        : logicalBlock

      guard paintedBlocks.insert(block.location).inserted else { return }
      paintedBlockTotal += 1
      let visiblePart = NSIntersectionRange(block, visibleRange)
      let blockID = (storage.attribute(RichRun.key("blockId"), at: block.location, effectiveRange: nil) as? String)
        ?? "code-\(block.location)"
      guard visiblePart.length > 0,
        let descriptor = self.geometry.blockLayoutDescriptor(for: visiblePart, nodeID: blockID, ensureLayout: false),
        descriptor.outerBounds.intersects(rect)
      else { return }
      var box = descriptor.outerBounds
      box = continued(box, block)
      let blockMetrics = HaruBlockLayoutMetrics.forScale(scale)
      let path = NSBezierPath(roundedRect: box, xRadius: blockMetrics.cornerRadius, yRadius: blockMetrics.cornerRadius)
      codeFill.setFill()
      path.fill()
      codeBorder.setStroke()
      path.lineWidth = pixel
      path.stroke()

      // Draw logical line numbers from the unified `BlockLayoutDescriptor` so card
      // bounds and gutter numbers always agree on the exact same logical lines.
      guard HaruCodePresentation.showLineNumbers else { return }
      if let language = storage.attribute(RichRun.key("fence"), at: block.location, effectiveRange: nil) as? String,
        language == "latex-source" || language == "mermaid-source" { return }
      let digits = storage.attribute(Formatting.codeBlockDigits, at: visiblePart.location,
        effectiveRange: nil) as? Int ?? 2
      let gutterWidth = HaruDocumentTypography.codeGutterWidth(digits: digits, scale: scale)
      let firstPos = ns.lineRange(for: NSRange(location: visiblePart.location, length: 0)).location
      let startingLineNumber = self.gutterNumber(at: firstPos, block: block, text: ns)
      guard let context = NSGraphicsContext.current?.cgContext else { return }
      context.saveGState()
      let oldMatrix = context.textMatrix
      defer {
        context.restoreGState()
        context.textMatrix = oldMatrix
      }
      context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
      NSColor.tertiaryLabelColor.setFill()
      for logicalLine in descriptor.logicalLines {
        let lineNumber = startingLineNumber + (logicalLine.lineNumber - 1)
        let y = logicalLine.baseline
        if y - gutterNumFont.ascender <= rect.maxY && y - gutterNumFont.descender >= rect.minY {
          let label = self.gutterLabel(lineNumber, font: gutterNumFont)
          context.textPosition = CGPoint(x: origin.x + 12 + gutterWidth - label.width, y: y)
          CTLineDraw(label.line, context)
        }
      }
    }

    // 2. Blockquote leading accent bar & GFM Callout cards
    let blockMetrics = HaruBlockLayoutMetrics.forScale(scale)
    let quoteBarColor = isDark ? NSColor.white.withAlphaComponent(0.22) : NSColor.black.withAlphaComponent(0.18)
    var paintedQuotes = Set<Int>()
    decorations.draw(Formatting.quoteBlockLine, in: visibleRange) { value, range in
      guard value as? Bool == true else { return }
      let block = self.decorationSpan(Formatting.quoteBlockLine, at: range.location, in: storage)
      guard paintedQuotes.insert(block.location).inserted else { return }
      paintedBlockTotal += 1
      let visiblePart = NSIntersectionRange(block, visibleRange)
      guard visiblePart.length > 0 else { return }
      guard var box = blockBounds(for: visiblePart, ensureLayout: false) else { return }
      box = continued(box, block)
      let quotePad = blockMetrics.quotePadding
      if let pStyle = storage.attribute(.paragraphStyle, at: block.location, effectiveRange: nil) as? NSParagraphStyle {
        let trim = max(0, pStyle.paragraphSpacingBefore - quotePad)
        box.origin.y += trim
        box.size.height -= trim
      }
      if let endStyle = storage.attribute(.paragraphStyle, at: NSMaxRange(block) - 1, effectiveRange: nil) as? NSParagraphStyle {
        let trim = max(0, endStyle.paragraphSpacing - quotePad)
        box.size.height -= trim
      }
      let bar = NSRect(x: origin.x + 2, y: box.minY, width: 2.5, height: max(4, box.height))
      guard bar.intersects(rect) else { return }
      quoteBarColor.setFill()
      NSBezierPath(roundedRect: bar, xRadius: 1.25, yRadius: 1.25).fill()
    }

    // 1b. Rendered Mermaid & LaTeX preview cards (unified outer card geometry + compact error state)
    storage.enumerateAttribute(RichRun.key("payload"), in: visibleRange, options: []) { value, range, _ in
      guard value != nil else { return }
      for i in range.location..<NSMaxRange(range) where ns.character(at: i) == 0xfffc {
        guard InlineObjects.isBlockPreview(in: storage, at: i),
          let box = previewBlockCardRect(for: NSRange(location: i, length: 1), storage: storage),
          box.intersects(rect)
        else { continue }
        let isError = InlineObjects.isErrorPreview(in: storage, at: i)
        let card = NSBezierPath(roundedRect: box, xRadius: blockMetrics.cornerRadius, yRadius: blockMetrics.cornerRadius)
        if isError {
          NSColor.systemRed.withAlphaComponent(isDark ? 0.11 : 0.06).setFill()
          card.fill()
          NSColor.systemRed.withAlphaComponent(isDark ? 0.35 : 0.25).setStroke()
        } else {
          codeFill.setFill()
          card.fill()
          codeBorder.setStroke()
        }
        card.lineWidth = pixel
        card.stroke()
      }
    }

    var paintedCallouts = Set<Int>()
    decorations.draw(Formatting.calloutKind, in: visibleRange) { value, range in
      guard let rawIdentity = value as? String else { return }
      let kind = rawIdentity.split(separator: "#", maxSplits: 1).first.map(String.init) ?? rawIdentity
      let block = self.decorationSpan(Formatting.calloutKind, at: range.location, in: storage)
      guard paintedCallouts.insert(block.location).inserted else { return }
      paintedBlockTotal += 1
      let visiblePart = NSIntersectionRange(block, visibleRange)
      guard visiblePart.length > 0,
        var box = blockBounds(for: visiblePart, ensureLayout: false)
      else { return }
      box = continued(box, block)
      box.origin.x = origin.x
      box.size.width = max(box.size.width, containerWidth)
      if let pStyle = storage.attribute(.paragraphStyle, at: block.location, effectiveRange: nil) as? NSParagraphStyle {
        let trim = max(0, pStyle.paragraphSpacingBefore - blockMetrics.topPadding)
        box.origin.y += trim
        box.size.height -= trim
      }
      if let endStyle = storage.attribute(.paragraphStyle, at: NSMaxRange(block) - 1, effectiveRange: nil) as? NSParagraphStyle {
        let trim = max(0, endStyle.paragraphSpacing - blockMetrics.bottomPadding)
        box.size.height -= trim
      }
      guard box.height > 4, box.intersects(rect) else { return }
      let accent: NSColor
      let symbolName: String
      switch kind {
      case "TIP":
        accent = .systemGreen
        symbolName = "lightbulb.fill"
      case "IMPORTANT":
        accent = .systemPurple
        symbolName = "exclamationmark.bubble.fill"
      case "WARNING":
        accent = .systemOrange
        symbolName = "exclamationmark.triangle.fill"
      case "CAUTION":
        accent = .systemRed
        symbolName = "flame.fill"
      default:
        accent = .systemBlue
        symbolName = "info.circle.fill"
      }
      let bg = accent.withAlphaComponent(isDark ? 0.11 : 0.065)
      let border = accent.withAlphaComponent(isDark ? 0.24 : 0.18)
      let card = NSBezierPath(roundedRect: box, xRadius: blockMetrics.cornerRadius, yRadius: blockMetrics.cornerRadius)
      bg.setFill()
      card.fill()
      border.setStroke()
      card.lineWidth = pixel
      card.stroke()

      // One leading SF Symbol icon per callout container, aligned to the first line.
      if block.location >= visibleRange.location,
        let firstLine = self.geometry.visualLine(at: block.location),
        let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: kind)?
          .withSymbolConfiguration(.init(pointSize: blockMetrics.calloutIconSize, weight: .medium))
      {
        let iconSize = blockMetrics.calloutIconSize
        let iconRect = NSRect(
          x: box.minX + blockMetrics.calloutIconLeading,
          y: firstLine.capCenter - iconSize / 2,
          width: iconSize,
          height: iconSize
        )
        let tinted = symbol.copy() as! NSImage
        tinted.lockFocus()
        accent.withAlphaComponent(0.9).set()
        NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
        tinted.unlockFocus()
        tinted.draw(in: iconRect)
      }
    }

    // 3. Tables (outer rounded border, header tint, horizontal row dividers, vertical column dividers)
    let tableBorder = isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.11)
    let tableHeaderFill = isDark ? NSColor.white.withAlphaComponent(0.05) : NSColor.black.withAlphaComponent(0.035)
    var paintedTables = Set<Int>()
    decorations.draw(Formatting.tableColumnStops, in: visibleRange) { value, range in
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
      outer = continued(outer, tableRange)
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
    decorations.draw(Formatting.inlineCodePill, in: visibleRange) { value, range in
      guard value as? Bool == true,
        let startLoc = manager.location(manager.documentRange.location, offsetBy: range.location),
        let endLoc = manager.location(startLoc, offsetBy: range.length),
        let textRange = NSTextRange(location: startLoc, end: endLoc)
      else { return }
      func drawPill(_ pill: NSRect) {
        if pill.intersects(rect) {
          let path = NSBezierPath(roundedRect: pill, xRadius: 4, yRadius: 4)
          pillFill.setFill()
          path.fill()
          pillBorder.setStroke()
          path.lineWidth = 0.75
          path.stroke()
        }
      }
      // A paragraph may wrap even when the entire pill fits on one
      // visual line. Cache only that line, relative to its current origin.
      var singleLine: NSTextLineFragment?
      var lineOrigin = CGPoint.zero
      if let fragment = layout.textLayoutFragment(for: startLoc), fragment.state == .layoutAvailable,
        fragment.rangeInElement.endLocation.compare(endLoc) != .orderedAscending {
        let offset = manager.offset(from: fragment.rangeInElement.location, to: startLoc)
        // Bound the search for paragraphs containing many inline marks.
        if let line = fragment.textLineFragments.prefix(16).first(where: {
          $0.characterRange.location <= offset && offset + range.length <= NSMaxRange($0.characterRange)
        }) {
          singleLine = line
          let frame = fragment.layoutFragmentFrame
          lineOrigin = CGPoint(x: frame.minX + line.typographicBounds.minX,
            y: frame.minY + line.typographicBounds.minY)
          if let cached = self.pillGeometry[range], cached.line === line {
            drawPill(cached.rect.offsetBy(dx: origin.x + lineOrigin.x, dy: origin.y + lineOrigin.y))
            return
          }
        }
      }
      let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: 14)
      var segments = 0
      var first: NSRect?
      layout.enumerateTextSegments(in: textRange, type: .standard, options: .rangeNotRequired) { _, frame, baseline, _ in
        guard frame.width > 0.5 else { return true }
        let pill = NSRect(
          x: origin.x + frame.minX - 2,
          y: origin.y + frame.minY + baseline - font.ascender - 1,
          width: frame.width + 4,
          height: ceil(font.ascender - font.descender + 2)
        )
        segments += 1
        first = pill
        drawPill(pill)
        return true
      }
      if let singleLine, segments == 1, let first {
        if self.pillGeometry.count >= 128 { self.pillGeometry.removeAll(keepingCapacity: true) }
        self.pillGeometry[range] = PillGeometry(line: singleLine,
          rect: first.offsetBy(dx: -origin.x - lineOrigin.x, dy: -origin.y - lineOrigin.y))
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

  func emptyBlock(_ kind: String, at start: Int) -> String? {
    guard let storage = textStorage, start < storage.length else { return nil }
    // Asking for the longest *absent* attribute walks every intervening
    // style run. Most blank lines are plain paragraphs.
    let key = RichRun.key(kind)
    guard let value = storage.attribute(key, at: start, effectiveRange: nil) as? String else { return nil }
    let block = decorationSpan(key, at: start, in: storage)
    guard block.location == start,
      (storage.string as NSString).rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted,
        options: [], range: block).location == NSNotFound else { return nil }
    return value
  }

  override func draw(_ dirtyRect: NSRect) {
    let trace = HaruEditorTrace.begin("draw")
    defer { trace.end() }
    let previous = drawingRange
    drawingRange = (dirtyRect, nil)
    defer { drawingRange = previous }
    super.draw(dirtyRect)
    if !sourceMode, let placeholder, !placeholder.isEmpty, textStorage?.length == 0 {
      drawPlaceholder(placeholder)
    }
    guard !sourceMode, let storage = textStorage, storage.length > 0 else { return }
    let font = baseFont ?? self.font ?? .systemFont(ofSize: 16)
    let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let visible = visibleTextRange(for: dirtyRect)
    let ns = storage.mutableString
    func hint(_ text: String, at index: Int, font: NSFont) {
      guard let row = geometry.visualLine(at: index), let context = NSGraphicsContext.current?.cgContext else { return }
      let x = row.insertionX(at: index)
      let label = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
        .font: font, .foregroundColor: NSColor.placeholderTextColor
      ]))
      let oldMatrix = context.textMatrix
      context.saveGState()
      context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
      context.textPosition = CGPoint(x: x, y: row.baseline)
      CTLineDraw(label, context)
      context.restoreGState()
      context.textMatrix = oldMatrix
    }
    var line = visible.location
    while line < NSMaxRange(visible) {
      let span = ns.lineRange(for: NSRange(location: line, length: 0))
      line = NSMaxRange(span)
      let start = span.location
      if span.length == 1, ns.character(at: start) == 10 {
        if let language = emptyBlock("fence", at: start) {
          let prompt = language == "latex-source" ? "Type LaTeX to insert a formula" :
            language == "mermaid-source" ? "Describe your diagram…" : "Type code…"
          hint(prompt, at: start, font: HaruDocumentTypography.codeBlockFont(base: font))
        } else if let quote = emptyBlock("quote", at: start) {
          hint(quote == "1" ? "Add a quote…" : "Add a callout…", at: start, font: font)
        }
      }
      let hasNewline = span.length > 0 && ns.character(at: NSMaxRange(span) - 1) == 10
      let contentLength = max(0, span.length - (hasNewline ? 1 : 0))
      if let ref = SectionEditing.lineRef(in: storage, line: span) {
        if !ref.id.isEmpty {
          if let row = geometry.visualLine(at: start) {
            let collapsed = projection.session.visibility.isDisclosureCollapsed(ref.id)
            let iconSize = NSSize(width: 12, height: 12)
            let x = max(2, row.insertionX(at: start) - SectionEditing.titleTextOffset)
            let y = row.baseline - iconSize.height + 1
            iconImage(symbol: collapsed ? "chevron.right" : "chevron.down",
              pointSize: 11, tint: .secondaryLabelColor, size: iconSize, dark: isDark)?
              .draw(in: NSRect(x: x, y: y, width: iconSize.width, height: iconSize.height))
          }
          if contentLength == 0 { hint("Add section title…", at: start, font: font) }
        } else if ref.depth > 0, contentLength == 0, start > 0 {
          let previous = ns.lineRange(for: NSRange(location: start - 1, length: 0))
          if let previousRef = SectionEditing.lineRef(in: storage, line: previous),
            !previousRef.id.isEmpty, previousRef.depth == ref.depth - 1
          {
            hint("Add section content…", at: start, font: font)
          }
        }
      }
    }
    storage.enumerateAttribute(Formatting.linkIcon, in: visible) { value, range, _ in
      guard let symbol = value as? String,
        let kern = storage.attribute(.kern, at: range.location, effectiveRange: nil) as? CGFloat,
        kern > 0,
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
    if !sourceMode, let storage = textStorage, let layout = textLayoutManager, !hasMarkedText() {
      var hit: NSRange?
      Formatting.dividerRects(in: storage, visible: visibleTextRange(for: visibleRect), layout: layout,
        origin: textContainerOrigin, width: textContainer?.size.width ?? bounds.width) { rect, range in
        if rect.insetBy(dx: 0, dy: -6).contains(point) { hit = range }
      }
      if let hit {
        window?.makeFirstResponder(self)
        setSelectedRange(atomicBlock(at: hit.location) ?? hit)
        needsDisplay = true
        return
      }
      if storage.length > 0 {
        let ns = storage.string as NSString
        let hitIndex = characterIndexForInsertion(at: point)
        let line = SectionEditing.lineRange(in: ns, at: hitIndex)
        if let ref = SectionEditing.lineRef(in: storage, line: line), !ref.id.isEmpty,
          let row = geometry.visualLine(at: line.location)
        {
          let iconX = row.insertionX(at: line.location) - SectionEditing.titleTextOffset
          if point.x >= iconX - 6, point.x <= iconX + 20,
            toggleDisclosure(at: line.location) { return }
        }
      }
    }
    if !sourceMode, isEditable, !hasMarkedText(), presentWritingObject(at: point, clicks: event.clickCount) { return }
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
          let iconRect = linkIconRect(at: candidate, kern: kern, font: font),
          iconRect.insetBy(dx: -2, dy: -2).contains(point)
        else { continue }
        if storage.attribute(Formatting.checkMarker, at: candidate, effectiveRange: nil) != nil {
          hitCheck = candidate
        }
        if candidate + 1 < storage.length { hitURL = storage.attribute(.link, at: candidate + 1, effectiveRange: nil) as? URL }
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
    if !sourceMode && richEditing && isEditable && !hasMarkedText(),
      event.clickCount == 1,
      clickBelowTrailingBlock(at: point)
    {
      return
    }
    selectionCoordinator.gestureAnchor = event.clickCount != 1 ? nil :
      (event.modifierFlags.contains(.shift) ? selectionCoordinator.extensionAnchor(in: self) : i)
    selectionCoordinator.trackingMouse = true
    reconcileSelection()
    super.mouseDown(with: event)
    selectionCoordinator.trackingMouse = false
    selectionCoordinator.trackingNative = false
    reconcileSelection()
    selectionCoordinator.gestureAnchor = nil
    if !hasMarkedText() {
      prepareSelectedDocument()
      if richEditing { sanitizeTypingAttributes() }
    }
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

  private func routeSemanticCommand(_ command: EditorCommandRouter.KeyCommand) -> Bool {
    guard richEditing, let storage = textStorage else { return false }
    let sel = selectedRange()
    let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
    let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
    var usedInlineReversal = false
    let result = EditorCommandRouter.route(
      command,
      in: storage,
      selection: sel,
      isEditable: isEditable,
      hasMarkedText: hasMarkedText(),
      sourceMode: sourceMode,
      projection: projection,
      bodyAttributes: bodyAttrs,
      codeAttributes: { [weak self] lang in
        guard let self else { return bodyAttrs }
        return self.codeTypingAttributes(language: lang, in: storage, at: sel.location, base: base)
      },
      acceptSuggestion: { [weak self] in
        guard let self, let suggestionKey = self.suggestionKey else { return false }
        return suggestionKey(.accept)
      },
      takeInlineReversal: { [weak self] in
        guard let self, let patch = self.transactions.takeInlineReversal(at: sel) else { return nil }
        usedInlineReversal = true
        return patch
      }
    )
    switch result.outcome {
    case .nativeFallback:
      return false
    case .rejected:
      return true
    case .handled:
      guard let action = result.action else { return true }
      switch action {
      case .replace(let patch):
        if usedInlineReversal {
          applyReplacement(patch, origin: .inputRule, intent: .inputRule)
        } else {
          applyReplacement(patch)
        }
        sanitizeTypingAttributes()
        reconcileTrailingSentinel()
        return true
      case .exitSource(let block, let language, let trimmedSource):
        return exitEditingBlock(
          repeatKey: false,
          newParagraph: true,
          overrideSource: trimmedSource,
          resolvedBlock: block,
          resolvedLanguage: language
        )
      case .selectBlock(let range):
        suppressEmbedSnap = true
        defer { suppressEmbedSnap = false }
        setSelectedRange(range)
        return true
      }
    }
  }

  override func deleteBackward(_ sender: Any?) {
    if routeSemanticCommand(.backspace) { return }
    if !deleteBlock(backwards: true) {
      removeTrailingSentinelIfTouchingEOF(selectedRange())
      activeNativeDeleteIntent = .deleteBackward
      defer { activeNativeDeleteIntent = nil }
      super.deleteBackward(sender)
    }
  }

  override func deleteForward(_ sender: Any?) {
    if routeSemanticCommand(.forwardDelete) { return }
    if !deleteBlock(backwards: false) {
      removeTrailingSentinelIfTouchingEOF(selectedRange())
      activeNativeDeleteIntent = .deleteForward
      defer { activeNativeDeleteIntent = nil }
      super.deleteForward(sender)
    }
  }

  private func sectionCaretLine() -> (line: NSRange, ref: SemanticBlocks.SectionRef)? {
    guard let storage = textStorage, storage.length > 0 else { return nil }
    let ns = string as NSString
    let caret = min(max(0, selectedRange().location), ns.length)
    let line = caret >= ns.length ? NSRange(location: ns.length, length: 0)
      : ns.lineRange(for: NSRange(location: caret, length: 0))
    guard line.length > 0, let ref = SectionEditing.lineRef(in: storage, line: line) else {
      return nil
    }
    return (line, ref)
  }

  private func handleSectionReturn() -> Bool {
    guard let storage = textStorage, selectedRange().length == 0 else { return false }
    guard let (line, ref) = sectionCaretLine() else { return false }
    if !ref.id.isEmpty {
      switch SectionEditing.returnOnTitle(in: storage, line: line, ref: ref) {
      case .focus(let target, _):
        setSelectedRange(target)
        return true
      case .patch(let patch):
        replaceRich(patch.range, with: patch.content, selection: patch.selection,
          origin: .userKeyboard, intent: .structural, policy: .isolate)
        if let typing = patch.typing { typingAttributes = typing }
        return true
      }
    }
    if ref.id.isEmpty, ref.depth > 0,
      SectionEditing.isTrailingEmptyBodyLine(in: storage, line: line, ref: ref)
    {
      let copy = storage.attributedSubstring(from: line).mutableCopy() as! NSMutableAttributedString
      let range = NSRange(location: 0, length: copy.length)
      let depth = ref.depth - 1
      if depth == 0 {
        copy.removeAttribute(SectionEditing.attributeKey, range: range)
      } else {
        copy.addAttribute(SectionEditing.attributeKey,
          value: SectionEditing.body(depth: depth).runValue, range: range)
      }
      replaceRich(line, with: copy, selection: NSRange(location: line.location, length: 0),
        origin: .userKeyboard, intent: .structural, policy: .isolate)
      return true
    }
    return false
  }

  private func handleSectionBackspace() -> Bool {
    guard let storage = textStorage, selectedRange().length == 0 else { return false }
    guard let (line, ref) = sectionCaretLine(), !ref.id.isEmpty,
      selectedRange().location == line.location else { return false }
    let bodyLines = SectionEditing.bodyLineRanges(in: storage, titleLine: line, depth: ref.depth)
    let end = bodyLines.last.map { NSMaxRange($0) } ?? NSMaxRange(line)
    let range = NSRange(location: line.location, length: end - line.location)
    let part = SectionEditing.reattributed(in: storage, range: range) { local, _, current in
      guard let current else { return nil }
      if local.location == 0, !current.id.isEmpty {
        return current.depth == 0 ? nil : SectionEditing.body(depth: current.depth)
      }
      if current.depth > ref.depth {
        let depth = current.depth - 1
        if depth == 0 { return nil }
        if current.id.isEmpty { return SectionEditing.body(depth: depth) }
        return SectionEditing.title(id: current.id, depth: depth)
      }
      return current
    }
    replaceRich(range, with: part, selection: NSRange(location: line.location, length: 0),
      origin: .userKeyboard, intent: .structural, policy: .isolate)
    return true
  }

  private func handleSectionTab(backwards: Bool) -> Bool {
    guard let storage = textStorage, selectedRange().length == 0 else { return false }
    guard let (line, ref) = sectionCaretLine(), !ref.id.isEmpty else { return false }
    let ns = string as NSString
    if !backwards {
      var probe = line.location
      var eligible = false
      while probe > 0 {
        let prev = ns.lineRange(for: NSRange(location: probe - 1, length: 0))
        if let prevRef = SectionEditing.lineRef(in: storage, line: prev) {
          if prevRef.id.isEmpty {
            if prevRef.depth <= ref.depth { break }
          } else if prevRef.depth == ref.depth {
            eligible = true
            break
          } else if prevRef.depth < ref.depth {
            break
          }
        } else {
          break
        }
        if prev.location == 0 { break }
        probe = prev.location
      }
      guard eligible else { return true }
    } else {
      guard ref.depth > 0 else { return true }
    }
    let delta = backwards ? -1 : 1
    let bodyLines = SectionEditing.bodyLineRanges(in: storage, titleLine: line, depth: ref.depth)
    let end = bodyLines.last.map { NSMaxRange($0) } ?? NSMaxRange(line)
    let range = NSRange(location: line.location, length: end - line.location)
    let selection = selectedRange()
    let part = SectionEditing.reattributed(in: storage, range: range) { local, _, current in
      guard let current else { return nil }
      if local.location == 0 {
        return SectionEditing.title(id: current.id, depth: max(0, current.depth + delta))
      }
      guard current.depth > ref.depth else { return current }
      let depth = max(0, current.depth + delta)
      if current.id.isEmpty { return depth == 0 ? nil : SectionEditing.body(depth: depth) }
      return SectionEditing.title(id: current.id, depth: depth)
    }
    replaceRich(range, with: part, selection: selection,
      origin: .userKeyboard, intent: .structural, policy: .isolate)
    return true
  }

  private func handleTab(backwards: Bool) -> Bool {
    guard !sourceMode, isEditable, !hasMarkedText() else { return false }
    guard richEditing else { return !backwards && suggestionKey?(.accept) == true }
    if handleSectionTab(backwards: backwards) { return true }
    var acceptedSuggestion = false
    if let storage = textStorage, let patch = EditorKeyboard.tab(in: storage,
      selection: selectedRange(), backwards: backwards, projection: projection, acceptSuggestion: {
        acceptedSuggestion = suggestionKey?(.accept) == true
        return acceptedSuggestion
      }) {
      applyReplacement(patch)
      return true
    }
    if acceptedSuggestion { return true }
    guard let storage = textStorage,
      EditorKeyboard.shouldTraverseFocus(in: storage, selection: selectedRange(), backwards: backwards)
    else { return true }
    if backwards, focusPrevious?() == true { return true }
    if backwards { window?.selectPreviousKeyView(self) }
    else { window?.selectNextKeyView(self) }
    return true
  }

  /// Optional host-level focus destination for Shift-Tab from the document start.
  var focusPrevious: (() -> Bool)?

  override func insertTab(_ sender: Any?) {
    if !handleTab(backwards: false) { super.insertTab(sender) }
  }

  override func insertBacktab(_ sender: Any?) {
    if !handleTab(backwards: true) { super.insertBacktab(sender) }
  }

  override func doCommand(by command: Selector) {
    if command == #selector(NSResponder.insertTab(_:)), handleTab(backwards: false) { return }
    if command == #selector(NSResponder.insertBacktab(_:)), handleTab(backwards: true) { return }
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
      if command == #selector(NSResponder.deleteBackward(_:)), handleSectionBackspace() { return }
      if command == #selector(NSResponder.deleteBackward(_:)), routeSemanticCommand(.backspace) { return }
      if command == #selector(NSResponder.deleteForward(_:)), routeSemanticCommand(.forwardDelete) { return }
      if command == #selector(NSResponder.insertLineBreak(_:)) {
        // Shift-Return explicitly retains a newline inside a code/Mermaid/LaTeX block.
        if routeSemanticCommand(.lineBreak) { return }
      }
      if command == #selector(NSResponder.moveDown(_:)) {
        if handleCodeBlockBoundaryNavigation(down: true) { return }
      }
      if command == #selector(NSResponder.moveUp(_:)) {
        if handleCodeBlockBoundaryNavigation(down: false) { return }
      }
      if command == #selector(NSResponder.insertNewline(_:)) {
        if handleSectionReturn() { return }
        if routeSemanticCommand(.return) { return }
        if richInput("\n", range: selectedRange()) { return }
      }
    }
    if !sourceMode && !hasMarkedText() && isEditable {
      if command == #selector(NSResponder.deleteBackward(_:)), deleteBlock(backwards: true) { return }
      if command == #selector(NSResponder.deleteForward(_:)), deleteBlock(backwards: false) { return }
      if let block = selectedBlock() {
        let embedPos = block.location
        let ns = string as NSString
        switch command {
        case #selector(NSResponder.insertNewline(_:)):
          let after = NSMaxRange(block)
          suppressEmbedSnap = true
          defer { suppressEmbedSnap = false }
          setSelectedRange(NSRange(location: after, length: 0))
          super.insertText("\n", replacementRange: NSRange(location: after, length: 0))
          return
        case #selector(NSResponder.moveRight(_:)), #selector(NSResponder.moveDown(_:)):
          let after = NSMaxRange(block)
          suppressEmbedSnap = true
          defer { suppressEmbedSnap = false }
          if after < ns.length && ns.character(at: after) == 10 {
            setSelectedRange(NSRange(location: after + 1, length: 0))
          } else {
            // Non-mutating boundary selection immediately after the object.
            setSelectedRange(NSRange(location: after, length: 0))
          }
          return
        case #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveUp(_:)):
          suppressEmbedSnap = true
          defer { suppressEmbedSnap = false }
          if embedPos > 0 && ns.character(at: embedPos - 1) == 10 {
            setSelectedRange(NSRange(location: embedPos - 1, length: 0))
          } else {
            // Non-mutating boundary selection immediately before the object.
            setSelectedRange(NSRange(location: embedPos, length: 0))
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
    // AppKit reports sorted ranges. Retain the stationary end only for
    // native extension commands, including movement across a line boundary.
    let previousAnchor = selectionCoordinator.gestureAnchor
    if NSStringFromSelector(command).hasSuffix("AndModifySelection:") {
      selectionCoordinator.gestureAnchor = selectionCoordinator.extensionAnchor(in: self)
    }
    defer { selectionCoordinator.gestureAnchor = previousAnchor }
    super.doCommand(by: command)
  }

  /// Navigates cleanly across the top or bottom visual boundary of a fenced code,
  /// Mermaid, or LaTeX source block on Up/Down arrow presses.
  private func handleCodeBlockBoundaryNavigation(down: Bool) -> Bool {
    guard let storage = textStorage else { return false }
    let sel = selectedRange()
    guard sel.length == 0 else { return false }
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    guard limit > 0,
      case .code(let language) = RichDocument.insertionContext(in: storage, at: sel.location)
    else { return false }
    let probe = sel.location < limit ? sel.location : limit - 1
    guard let block = BlockDropResolver.cardRange(at: probe, in: storage, logicalLength: limit),
      storage.attribute(RichRun.key("payload"), at: probe, effectiveRange: nil) == nil
    else { return false }
    let ns = storage.mutableString
    let isSourcePreview = language == "mermaid-source" || language == "latex-source"

    if down {
      let blockEnd = NSMaxRange(block)
      let endsWithNL = blockEnd > block.location && ns.character(at: blockEnd - 1) == 10
      let isOnFinalLine: Bool
      if sel.location >= blockEnd {
        isOnFinalLine = true
      } else {
        let lastContentOffset = max(block.location, blockEnd - 1)
        let lastLogicalLine = ns.lineRange(for: NSRange(location: min(lastContentOffset, limit - 1), length: 0))
        if sel.location >= lastLogicalLine.location {
          let endAnchor = (blockEnd < limit && endsWithNL)
            ? max(block.location, blockEnd - 1)
            : blockEnd
          if let caretRect = caretSelectionRect(for: sel),
            let endRect = caretSelectionRect(for: NSRange(location: endAnchor, length: 0))
              ?? caretSelectionRect(for: NSRange(location: lastContentOffset, length: 0))
          {
            isOnFinalLine = abs(caretRect.maxY - endRect.maxY) <= 1.5 || caretRect.maxY >= endRect.maxY - 1.5
          } else {
            isOnFinalLine = true
          }
        } else {
          isOnFinalLine = false
        }
      }
      guard isOnFinalLine else { return false }
      if blockEnd < limit {
        if isSourcePreview {
          return exitEditingBlock(repeatKey: false, newParagraph: false)
        }
        let nextOffset: Int
        if endsWithNL {
          nextOffset = blockEnd
        } else if ns.character(at: blockEnd) == 10 {
          nextOffset = min(limit, blockEnd + 1)
        } else {
          nextOffset = blockEnd
        }
        setSelectedRange(NSRange(location: nextOffset, length: 0))
        return true
      }
      return exitEditingBlock(repeatKey: false, newParagraph: true)
    } else {
      let firstLogicalLine = ns.lineRange(for: NSRange(location: block.location, length: 0))
      guard sel.location <= NSMaxRange(firstLogicalLine) else { return false }
      let isOnFirstVisualLine: Bool
      if sel.location == block.location {
        isOnFirstVisualLine = true
      } else if let caretRect = caretSelectionRect(for: sel),
        let startRect = caretSelectionRect(for: NSRange(location: block.location, length: 0))
      {
        isOnFirstVisualLine = abs(caretRect.minY - startRect.minY) <= 1.5
      } else {
        isOnFirstVisualLine = sel.location < NSMaxRange(firstLogicalLine)
      }
      guard isOnFirstVisualLine else { return false }
      if block.location == 0 {
        let base = baseFont ?? font ?? HaruDocumentTypography.bodyFont()
        let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
        applyReplacement(EditorReplacement(
          NSRange(location: 0, length: 0),
          NSAttributedString(string: "\n", attributes: bodyAttrs),
          selection: NSRange(location: 0, length: 0)
        ))
        return true
      }
      return false
    }
  }

  /// When the document ends in a fenced code, Mermaid, or LaTeX source block and
  /// the user clicks below the visual card, exit into a plain body paragraph so
  /// the visual boundary and editing boundary always agree.
  private func clickBelowTrailingBlock(at point: NSPoint) -> Bool {
    guard let storage = textStorage else { return false }
    let limit = HaruBlockSentinel.logicalLength(of: storage)
    guard limit > 0 else { return false }
    var block = NSRange()
    guard storage.attribute(RichRun.key("fence"), at: limit - 1, longestEffectiveRange: &block,
      in: NSRange(location: 0, length: limit)) != nil,
      storage.attribute(RichRun.key("payload"), at: limit - 1, effectiveRange: nil) == nil,
      NSMaxRange(block) == limit
    else { return false }
    guard let box = blockBounds(for: block), point.y > box.maxY + 4 else { return false }
    window?.makeFirstResponder(self)
    setSelectedRange(NSRange(location: limit, length: 0))
    _ = exitEditingBlock(repeatKey: false, newParagraph: true)
    reconcileSelection()
    needsDisplay = true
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

extension ListTextView: AttachmentLayoutOwner {}
