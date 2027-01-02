import AppKit
import Combine
import QuartzCore

private extension WritingAction {
  func tooltip(placement: TooltipPlacement) -> HaruTooltipContent {
    if key == "b" || key == "i" {
      return .command(key == "b" ? .bold : .italic, titleOverride: title, preferredPlacement: placement)
    }
    let shortcut = key.isEmpty ? nil : HaruKeyboardShortcut(key.uppercased(),
      modifiers: [key == "k" ? "⌥" : "", shifted ? "⇧" : "", "⌘"])
    return HaruTooltipContent(title: title, shortcut: shortcut, preferredPlacement: placement)
  }
}

extension WritingAction {
  // AppKit includes invisible tokens and the newline in a paragraph selection.
  // Resolve the visible run from the existing attributed document before editing.
  @MainActor func inlineEdit(in storage: NSAttributedString, selection: NSRange) -> Writing.Edit? {
    guard selection.location != NSNotFound, NSMaxRange(selection) <= storage.length else { return nil }
    let text = storage.string as NSString
    var start = selection.location
    var end = NSMaxRange(selection)
    func boundary(_ index: Int) -> Bool {
      [9, 10, 13, 32].contains(text.character(at: index)) ||
        storage.attribute(Formatting.syntax, at: index, effectiveRange: nil) != nil ||
        storage.attribute(Formatting.checkMarker, at: index, effectiveRange: nil) != nil
    }
    let prefix = text.range(of: #"^[ \t]*(?:[-+*]|\d+[.)])[ \t]+(?=\[[ xX]\][ \t])"#,
                            options: .regularExpression, range: selection)
    if prefix.location != NSNotFound, NSMaxRange(prefix) < storage.length,
      storage.attribute(Formatting.checkMarker, at: NSMaxRange(prefix), effectiveRange: nil) != nil {
      start = NSMaxRange(prefix)
    }
    while start < end && boundary(start) { start += 1 }
    while end > start && boundary(end - 1) { end -= 1 }
    guard start < end else { return nil }
    let range = NSRange(location: start, length: end - start)
    let value = text.substring(with: range)
    guard value.rangeOfCharacter(from: .newlines) == nil, !value.contains("\u{fffc}") else { return nil }
    if command == "highlight" || marker == "==" {
      return highlightEdit(storage.string, selection: range)
    }
    guard let edit = Writing.edit("wrap", text: storage.string, selection: range, label: marker),
      let kind = ["**": "strong", "*": "emphasis", "++": "underline", "~~": "strike", "`": "inlineCode"][marker]
    else { return nil }
    // Reject ambiguous delimiter pairs instead of committing literal markup.
    let removing = edit.location < start
    let outer = NSRange(location: min(start, edit.location), length: range.length + 2 * marker.utf16.count)
    guard Writing.spans(removing ? storage.string : edit.body).contains(where: {
      $0.kind == kind && $0.range == outer
    }) else { return nil }
    return edit
  }
}

extension WritingAction {
  var inlineKey: NSAttributedString.Key? {
    if command == "highlight" { return RichRun.key("highlight") }
    guard command == "wrap", let name = ["**": "bold", "*": "italic", "~~": "strike",
      "++": "underline", "==": "highlight", "`": "code"][marker] else { return nil }
    return RichRun.key(name)
  }

  func state(in storage: NSAttributedString, capabilities: SelectionCapabilities) -> State {
    guard let key = inlineKey else { return .off }
    var marked = false, plain = false
    for range in capabilities.eligible {
      storage.enumerateAttribute(key, in: range) { value, _, stop in
        if value == nil { plain = true } else { marked = true }
        stop.pointee = ObjCBool(plain && marked)
      }
      if marked && plain { return .mixed }
    }
    return marked ? .on : .off
  }
}

extension ListTextView {
  func applyStyle(_ action: WritingAction) {
    guard isEditable, !hasMarkedText(), selectedRanges.count == 1 else { return }
    if richEditing, !sourceMode, selectedRange().length > 0 {
      guard !selectionCoordinator.tracking, let storage = textStorage else { return }
      if action.inlineKey != nil {
        _ = applyInlineAttributes(action, in: selectedRange())
        return
      }
      let capabilities = SelectionCapabilities(selectedRange(), in: storage)
      guard !capabilities.containsProtectedContent else { return }
    }
    if action.command == "createTask" {
      (enclosingScrollView as? WritingScrollView)?.suggestions?.createTask()
      return
    }
    if richEditing, action.command != "link", let storage = textStorage {
      let range = selectedRange()
      if action.command == "table" {
        executeSlashStyle(action, replacing: range)
        return
      }
      if range.length > 0, applyInlineAttributes(action, in: range) {
        return
      }
      if let (targetRange, part) = Formatting.styled(storage, selection: range, action: action, projection: projection) {
        // A list marker changes the line prefix. Keep the caret on the same
        // content instead of selecting the marker and the following newline.
        var caret: NSRange?
        if range.length == 0, action.command == "paragraph", ListProjection.styleCommand(for: action.marker) != nil {
          let prefix = ListProjection.at(0, in: part)?.preamble.length ?? 0
          caret = NSRange(location: max(targetRange.location + prefix, range.location + part.length - targetRange.length),
                          length: 0)
        }
        replaceRich(targetRange, with: part, select: true, selection: caret, origin: .userToolbar, intent: .formatting)
      }
      return
    }
    if !sourceMode, selectedRange().length > 0, action.command == "wrap" || action.command == "highlight" {
      guard let storage = textStorage,
        let result = action.inlineEdit(in: storage, selection: selectedRange()) else { NSSound.beep(); return }
      _ = applyEdit(result)
    } else if action.command == "highlight" {
      if let result = action.highlightEdit(string, selection: selectedRange()) { _ = applyEdit(result) }
      else { NSSound.beep() }
    } else if action.command == "link" {
      presentLinkPicker()
    } else if !performEdit(action.command, label: action.marker) {
      NSSound.beep()
    }
  }

  func insertBookmark(_ url: URL, label: String) {
    guard isEditable, richEditing, !sourceMode, !hasMarkedText(),
      let bytes = WebBookmark(url: url, label: label).data else { return }
    attach?(bytes, (url.host ?? "Link") + ".webloc")
  }

  func presentLinkControls(range: NSRange, urlString: String) {
    linkPopover?.close()
    guard window != nil, let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
    let label = (storage.string as NSString).substring(with: range)
    guard let anchor = geometry.popoverAnchor(for: range) else { return }
    let popover = NSPopover()
    popover.behavior = .transient
    let view = LinkControlsController(
      initialLabel: label,
      initialURL: urlString,
      isEditable: isEditable,
      onBookmark: richEditing && attach != nil && WebBookmark.url(urlString) != nil ? { [weak self, weak popover] in
        popover?.close()
        guard let self, let storage = self.textStorage, NSMaxRange(range) <= storage.length,
          (storage.string as NSString).substring(with: range) == label,
          storage.attribute(RichRun.key("url"), at: range.location, effectiveRange: nil) as? String == urlString,
          let url = WebBookmark.url(urlString) else { return }
        self.setSelectedRange(range)
        self.insertBookmark(url, label: label)
      } : nil,
      onOpen: { [weak popover] in
        popover?.close()
        if let url = URL(string: urlString) { NSWorkspace.shared.open(url) }
      },
      onCopy: { [weak popover] in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urlString, forType: .string)
        popover?.close()
      },
      onSave: { [weak self, weak popover] newLabel, newURL in
        popover?.close()
        guard let self, let storage = self.textStorage, NSMaxRange(range) <= storage.length else { return }
        let trimmedURL = newURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let display = newLabel.isEmpty ? trimmedURL : newLabel
        guard !trimmedURL.isEmpty, !display.isEmpty else { return }
        let part = NSMutableAttributedString(string: display)
        part.addAttribute(RichRun.key("url"), value: trimmedURL, range: NSRange(location: 0, length: part.length))
        self.replaceRich(range, with: part)
      },
      onRemove: { [weak self, weak popover] in
        popover?.close()
        guard let self, let storage = self.textStorage, NSMaxRange(range) <= storage.length else { return }
        let existing = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: range))
        let all = NSRange(location: 0, length: existing.length)
        existing.removeAttribute(RichRun.key("url"), range: all)
        existing.removeAttribute(.link, range: all)
        self.replaceRich(range, with: existing)
      }
    )
    popover.contentViewController = view
    popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
    linkPopover = popover
  }

  func presentLinkPicker() {
    linkPopover?.close()
    guard window != nil else { return }
    let snapshotBody = string
    let snapshotSelection = selectedRange()
    scrollRangeToVisible(snapshotSelection)
    guard let anchor = geometry.popoverAnchor(for: snapshotSelection) else { return }
    let popover = NSPopover()
    popover.behavior = .transient
    let targets = linkTargets?() ?? []
    let picker = EditorPicker(
      targets: targets,
      placeholder: linkPlaceholder,
      onInsert: { [weak self, weak popover] target, label in
        popover?.close()
        guard let self else { return }
        self.linkPopover = nil
        self.window?.makeFirstResponder(self)
        guard self.isEditable, !self.hasMarkedText(), self.string == snapshotBody else {
          NSSound.beep()
          return
        }
        self.setSelectedRange(snapshotSelection)
        if self.richEditing {
          let value = label.flatMap { $0.isEmpty ? nil : $0 } ?? target
          self.replaceRich(snapshotSelection, with: NSAttributedString(string: value,
            attributes: [RichRun.key("url"): target]))
        } else if !self.performEdit("link", target: target, label: label) {
          NSSound.beep()
        }
      },
      onCancel: { [weak self, weak popover] in
        popover?.close()
        guard let self else { return }
        self.linkPopover = nil
        self.window?.makeFirstResponder(self)
      }
    )
    popover.contentViewController = picker
    linkPopover = popover
    popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
  }

  func presentEmbedPicker(
    kind: Kind,
    source: EntityRef,
    replacing: NSRange? = nil,
    initialQuery: String = ""
  ) {
    linkPopover?.close()
    guard window != nil else { return }
    let snapshotBody = string
    let targetRange = replacing ?? selectedRange()
    scrollRangeToVisible(targetRange)
    guard let anchor = geometry.popoverAnchor(for: targetRange) else { return }
    let popover = NSPopover()
    popover.behavior = .transient
    let picker = EditorPicker(
      source: source,
      initialKind: kind,
      initialQuery: initialQuery,
      onEmbed: { [weak self, weak popover] ref in
        popover?.close()
        guard let self else { return }
        self.linkPopover = nil
        self.window?.makeFirstResponder(self)
        guard self.isEditable, !self.hasMarkedText(), self.string == snapshotBody else {
          NSSound.beep()
          return
        }
        self.setSelectedRange(targetRange)
        if let attachment = self.makeAttachment?(ref.embedID) {
          self.insertEmbed(attachment)
        } else {
          NSSound.beep()
        }
      },
      onCancel: { [weak self, weak popover] in
        popover?.close()
        guard let self else { return }
        self.linkPopover = nil
        self.window?.makeFirstResponder(self)
      }
    )
    popover.contentViewController = picker
    linkPopover = popover
    popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
  }
}

// Keep the palette outside the document so it never affects line layout or selection.
final class WritingScrollView: NSScrollView {
  weak var tooltipCoordinator: TooltipCoordinator?
  var toolbarTint: NSColor = .controlAccentColor
  weak var suggestions: EditorSuggestions?
  var reposition: (() -> Void)?
  private var palette: NSPanel?
  private var toolbar: FloatingEditorToolbar?
  private var pending: Task<Void, Never>?
  private var presentedRange: NSRange?
  private var presentedGeneration: UInt64?
  private var anchorOffset: Int?
  private var placedAbove: Bool?
  private var isHiddenByScroll = false
  private var isPerformingToolbarAction = false
  private var scrollObservers: [NSObjectProtocol] = []
  private let searchOverlay = SearchScrollbarOverlayView()

  deinit {
    let center = NotificationCenter.default
    for observer in scrollObservers { center.removeObserver(observer) }
  }

  func updateSearchMarkers(fractions: [CGFloat], activeFraction: CGFloat?) {
    if searchOverlay.superview == nil {
      addSubview(searchOverlay)
    }
    searchOverlay.update(fractions: fractions, activeFraction: activeFraction)
    layoutSearchOverlay()
  }

  private func layoutSearchOverlay() {
    guard searchOverlay.superview === self else { return }
    let width: CGFloat = 10
    searchOverlay.frame = CGRect(
      x: bounds.width - width - 2,
      y: 0,
      width: width,
      height: bounds.height
    )
  }

  // A fitted editor has no independent vertical scroll position. AppKit
  // can move the clip directly while compensating for changes in document
  // height, bypassing constrainBoundsRect. Correct that before presentation.
  private var resettingClip = false
  private func alignFittedDocument() {
    guard !hasVerticalScroller, !resettingClip, let documentView,
      documentView.isFlipped, abs(contentView.bounds.minY) > 0.5 else { return }
    resettingClip = true
    defer { resettingClip = false }
    contentView.setBoundsOrigin(NSPoint(x: contentView.bounds.minX, y: 0))
  }

  override func layout() {
    super.layout()
    alignFittedDocument()
    layoutSearchOverlay()
  }

  private enum ToolbarInteractionState: Equatable {
    case hidden
    case selecting
    case visible
    case performingCommand
  }
  private var toolbarState: ToolbarInteractionState = .hidden

  private func removeScrollObservers() {
    guard !scrollObservers.isEmpty else { return }
    let center = NotificationCenter.default
    for observer in scrollObservers { center.removeObserver(observer) }
    scrollObservers.removeAll(keepingCapacity: true)
  }

  private func installScrollObservers() {
    removeScrollObservers()
    guard let window else { return }
    let center = NotificationCenter.default

    contentView.postsBoundsChangedNotifications = true
    scrollObservers.append(center.addObserver(
      forName: NSView.boundsDidChangeNotification, object: contentView, queue: nil
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.alignFittedDocument() }
    })

    // Observe every enclosing scroll view's clip view so `fitsContent` editors
    // nested inside other scroll views keep the bar glued to the selected text.
    var cursor = superview
    while let current = cursor {
      if let scroll = current as? NSScrollView {
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        scrollObservers.append(
          center.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: nil
          ) { [weak self] _ in
            MainActor.assumeIsolated { self?.handleAncestorScroll() }
          }
        )
      }
      cursor = current.superview
    }

    postsFrameChangedNotifications = true
    scrollObservers.append(
      center.addObserver(
        forName: NSView.frameDidChangeNotification, object: self, queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.handleAncestorScroll() }
      }
    )

    for name in [NSWindow.didResizeNotification, NSWindow.didMoveNotification] {
      scrollObservers.append(
        center.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
          MainActor.assumeIsolated { self?.handleAncestorScroll() }
        }
      )
    }
  }

  private var positioningSuggestions = false

  // Inner and outer clips can both notify during the same layout pass.
  // Wait for final geometry before asking TextKit for the insertion segment.
  private func repositionSuggestions() {
    guard suggestions?.hasVisibleSuggestions == true, !positioningSuggestions else { return }
    positioningSuggestions = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.positioningSuggestions = false
      self.reposition?()
    }
  }

  private func handleAncestorScroll() {
    repositionSuggestions()
    guard palette != nil, !isPerformingToolbarAction, toolbarState != .performingCommand else {
      return
    }
    repositionForScroll()
  }

  func dismissPalette(reason: String = "unspecified") {
    if palette != nil || pending != nil {
      HaruEditorTrace.count("palette.dismissed.\(reason)")
    }
    pending?.cancel()
    pending = nil
    presentedRange = nil
    presentedGeneration = nil
    anchorOffset = nil
    placedAbove = nil
    isHiddenByScroll = false
    toolbarState = .hidden
    if let palette {
      palette.parent?.removeChildWindow(palette)
      palette.orderOut(nil)
      self.palette = nil
    }
    toolbar = nil
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    removeScrollObservers()
    dismissPalette(reason: "windowChange")
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { installScrollObservers() }
  }

  override func viewDidMoveToSuperview() {
    super.viewDidMoveToSuperview()
    if window != nil { installScrollObservers() }
  }

  override func scrollWheel(with event: NSEvent) {
    HaruDocumentScrollCoordinator.shared.observeDocumentScroll(event)
    if !hasVerticalScroller, let parent = HaruDocumentScrollCoordinator.parentDocumentScrollView(for: self) {
      parent.scrollWheel(with: event)
      return
    }
    super.scrollWheel(with: event)
  }

  override func reflectScrolledClipView(_ clipView: NSClipView) {
    super.reflectScrolledClipView(clipView)
    if palette != nil, !isPerformingToolbarAction, toolbarState != .performingCommand {
      repositionForScroll()
    }
    repositionSuggestions()
  }

  /// Called when a mouse drag selection finishes (`mouseUp`) so the bar appears
  /// immediately and cleanly on release, never mid-drag.
  func finishMouseSelection() {
    if isPerformingToolbarAction || toolbarState == .performingCommand { return }
    guard let editor = documentView as? ListTextView, let window,
      window.firstResponder === editor, editor.selectionCoordinator.snapshot?.state.focused == true,
      !editor.selectionCoordinator.tracking, !editor.hasMarkedText(),
      editor.selectedRange().length > 0
    else {
      dismissPalette(reason: "unfocused")
      return
    }
    pending?.cancel()
    pending = nil
    positionPalette(animated: true, lockPlacement: false)
  }

  func refreshSelection() {
    if isPerformingToolbarAction || toolbarState == .performingCommand { return }
    guard let editor = documentView as? ListTextView, let window,
      window.firstResponder === editor, editor.selectionCoordinator.snapshot?.state.focused == true,
      !editor.selectionCoordinator.tracking, !editor.hasMarkedText(),
      editor.selectedRange().length > 0 else {
      dismissPalette(reason: "unfocused")
      return
    }
    // Never show or jitter the toolbar while the user is actively dragging a mouse selection.
    if NSEvent.pressedMouseButtons & 1 != 0 {
      if palette != nil || pending != nil {
        dismissPalette(reason: "dragging")
      }
      return
    }
    let currentRange = editor.selectedRange()
    let generation = editor.selectionCoordinator.generation
    if presentedGeneration != generation { anchorOffset = nil }
    if palette != nil {
      if presentedRange != currentRange || presentedGeneration != generation {
        pending?.cancel()
        pending = nil
        positionPalette(animated: false, lockPlacement: false)
      }
      return
    }
    if presentedRange != currentRange {
      pending?.cancel()
      pending = nil
    }
    guard pending == nil else { return }
    toolbarState = .selecting
    pending = Task { @MainActor [weak self, weak editor] in
      try? await Task.sleep(for: .milliseconds(130))
      guard !Task.isCancelled, let self else { return }
      self.pending = nil
      guard let editor, editor === self.documentView, editor.selectionCoordinator.generation == generation,
        editor.projection.recordID == editor.selectionCoordinator.snapshot?.state.record,
        NSEvent.pressedMouseButtons & 1 == 0 else { return }
      self.positionPalette(animated: true, lockPlacement: false)
    }
  }

  /// Keep one logical anchor while scrolling, including through ancestor clips.
  private func selectionGeometry(in editor: ListTextView) -> (firstLine: NSRect, bounds: NSRect)? {
    guard let anchor = editor.geometry.selectionAnchor(at: anchorOffset, in: editor.visibleRect) else { return nil }
    anchorOffset = anchor.offset
    let first = editor.geometry.coordinates.convert(anchor.rect, to: self)
    return (first, first)
  }

  /// Returns the scroll viewport in `WritingScrollView` coordinates where the bar is allowed
  /// to appear without clipping into the titlebar or outside the enclosing scroll container.
  private func scrollViewport(in window: NSWindow) -> NSRect {
    let windowContent = convert(window.contentLayoutRect, from: nil).insetBy(dx: 4, dy: 4)
    if !hasVerticalScroller,
      let parent = HaruDocumentScrollCoordinator.parentDocumentScrollView(for: self)
    {
      let parentVisible = convert(parent.contentView.bounds, from: parent.contentView).insetBy(dx: 4, dy: 4)
      return parentVisible.intersection(windowContent)
    }
    return windowContent
  }

  /// Synchronously tracks the selected text during scrolling. Never flips placement or pins
  /// the bar to the viewport edge; hides the panel while scrolled out of view and restores it
  /// if the user scrolls the selected text back into view.
  private func repositionForScroll() {
    guard let palette, let editor = documentView as? ListTextView, let window,
      window.firstResponder === editor,
      !editor.hasMarkedText(), !editor.sourceMode, !editor.selectionCoordinator.tracking,
      editor.isEditable, editor.selectedRanges.count == 1, editor.selectedRange().length > 0,
      !isHiddenOrHasHiddenAncestor
    else {
      dismissPalette(reason: "scrollInvalid")
      return
    }
    guard let geom = selectionGeometry(in: editor) else {
      if !isHiddenByScroll {
        palette.parent?.removeChildWindow(palette)
        palette.orderOut(nil)
        isHiddenByScroll = true
      }
      return
    }
    let visible = contentView.frame.intersection(visibleRect).insetBy(dx: 4, dy: 0)
    let viewport = scrollViewport(in: window)
    let height = FloatingEditorToolbar.height
    let useAbove = placedAbove ?? true
    let y = useAbove ? (geom.bounds.minY - 6 - height) : (geom.bounds.maxY + 6)
    let barWidth = min(max(1, visible.width), FloatingEditorToolbar.naturalWidth)
    let x = max(visible.minX, min(geom.firstLine.midX - barWidth / 2, visible.maxX - barWidth))
    let frame = NSRect(x: x, y: y, width: barWidth, height: height)

    let anchorVisible = useAbove
      ? (geom.bounds.minY >= visible.minY - 2 && geom.bounds.minY <= visible.maxY + 2)
      : (geom.bounds.maxY >= visible.minY - 2 && geom.bounds.maxY <= visible.maxY + 2)
    let fitsInViewport = visible.width > 0
      && geom.bounds.intersects(visible)
      && anchorVisible
      && frame.minY >= viewport.minY
      && frame.maxY <= viewport.maxY

    guard fitsInViewport else {
      if !isHiddenByScroll {
        palette.parent?.removeChildWindow(palette)
        palette.orderOut(nil)
        isHiddenByScroll = true
      }
      return
    }

    let target = window.convertToScreen(convert(frame, to: nil))
    if palette.frame != target {
      palette.setFrame(target, display: true)
    }
    if isHiddenByScroll {
      isHiddenByScroll = false
      palette.alphaValue = 1
      window.addChildWindow(palette, ordered: .above)
      palette.orderFront(nil)
    }
  }

  private func positionPalette(animated: Bool = false, lockPlacement: Bool = false) {
    guard let editor = documentView as? ListTextView, let window,
      (window.firstResponder === editor || (palette != nil && isPerformingToolbarAction)),
      !editor.hasMarkedText(), !editor.sourceMode, !editor.selectionCoordinator.tracking,
      editor.isEditable, editor.selectedRanges.count == 1, editor.selectedRange().length > 0,
      let storage = editor.textStorage,
      editor.selectionCoordinator.snapshot?.state.record == editor.projection.recordID
    else {
      dismissPalette(reason: "invalidSelection")
      return
    }
    if scrollObservers.isEmpty { installScrollObservers() }
    let range = editor.selectedRange()
    guard !isHiddenOrHasHiddenAncestor else {
      dismissPalette(reason: "hidden")
      return
    }
    guard let geom = selectionGeometry(in: editor) else {
      dismissPalette(reason: "noGeometry")
      return
    }
    let first = geom.firstLine
    let selection = geom.bounds
    let visible = contentView.frame.intersection(visibleRect).insetBy(dx: 4, dy: 0)
    let viewport = scrollViewport(in: window)
    guard selection.intersects(visible), visible.width > 0 else {
      dismissPalette(reason: "offscreen")
      return
    }

    // Prefer staying right above the selected text. Only fall back below on initial
    // presentation if the top of the viewport would clip it; never flip mid-interaction.
    let height = FloatingEditorToolbar.height
    let above = selection.minY - 6 - height
    let below = selection.maxY + 6
    let fitsAbove = above >= viewport.minY && selection.minY >= visible.minY - 2
    let fitsBelow = below + height <= viewport.maxY && selection.maxY <= visible.maxY + 2
    let useAbove: Bool
    if lockPlacement, let existing = placedAbove {
      useAbove = existing
      if (useAbove && !fitsAbove) || (!useAbove && !fitsBelow) {
        dismissPalette(reason: "noFit")
        return
      }
    } else if fitsAbove {
      useAbove = true
    } else if fitsBelow {
      useAbove = false
    } else {
      dismissPalette(reason: "noFit")
      return
    }

    let capabilities = editor.selectionCoordinator.snapshot?.capabilities ?? SelectionCapabilities(range, in: storage)
    guard !capabilities.eligible.isEmpty else { dismissPalette(reason: "noEligibleText"); return }
    presentedGeneration = editor.selectionCoordinator.generation
    let states = WritingAction.bar.map { editor.richEditing ? $0.state(in: storage, capabilities: capabilities)
      : $0.state(in: storage, selection: range) }
    let barWidth = min(visible.width, FloatingEditorToolbar.naturalWidth)
    let frame = NSRect(
      x: max(visible.minX, min(first.midX - barWidth / 2, visible.maxX - barWidth)),
      y: useAbove ? above : below, width: barWidth, height: height)
    let target = window.convertToScreen(convert(frame, to: nil))
    placedAbove = useAbove
    isHiddenByScroll = false

    if let palette, let bar = toolbar {
      bar.marksOnly = capabilities.containsProtectedContent
      if bar.states != states { bar.states = states }
      bar.tooltipEdge = useAbove ? .top : .bottom
      presentedRange = range
      if palette.frame != target { palette.setFrame(target, display: true) }
      if palette.parent !== window {
        window.addChildWindow(palette, ordered: .above)
        palette.orderFront(nil)
      }
      return
    }
    let bar = FloatingEditorToolbar(tint: toolbarTint, tips: tooltipCoordinator, edge: useAbove ? .top : .bottom)
    bar.states = states
    bar.marksOnly = capabilities.containsProtectedContent
    bar.perform = { [weak self, weak editor] action in
      guard let self, self.palette?.isVisible == true, let editor else { return }
      let activeRange = editor.selectedRange()
      guard activeRange.length > 0, activeRange == self.presentedRange,
        self.presentedGeneration == editor.selectionCoordinator.generation,
        editor.projection.recordID == editor.selectionCoordinator.snapshot?.state.record else {
        self.dismissPalette(reason: "emptySelection")
        return
      }
      let isInlineToggle = action.command == "wrap" || action.command == "highlight"
      self.isPerformingToolbarAction = true
      self.toolbarState = .performingCommand
      defer {
        self.isPerformingToolbarAction = false
        self.toolbarState = self.palette != nil ? .visible : .hidden
      }
      editor.applyStyle(action)
      let postRange = editor.selectedRange()
      guard postRange.length > 0, let storage = editor.textStorage, let bar = self.toolbar else {
        self.dismissPalette(reason: "emptySelection")
        return
      }
      let after = SelectionCapabilities(postRange, in: storage)
      self.presentedGeneration = editor.selectionCoordinator.generation
      bar.marksOnly = after.containsProtectedContent
      let newStates = WritingAction.bar.map { editor.richEditing ? $0.state(in: storage, capabilities: after)
        : $0.state(in: storage, selection: postRange) }
      if bar.states != newStates { bar.states = newStates }
      self.presentedRange = postRange
      // Keep the toolbar rock-solid under the pointer for inline style toggles (Bold,
      // Italic, Underline, Strike, Code, Highlight) just like Linear — never shift or
      // query partially-invalidated TextKit 2 fragments mid-click.
      if isInlineToggle {
        return
      }
      self.positionPalette(animated: false, lockPlacement: true)
    }
    let panel = NSPanel(contentRect: target, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = true
    panel.contentView = bar
    panel.setFrame(target, display: true)
    presentedRange = range
    toolbar = bar
    palette = panel
    toolbarState = .visible

    let shouldFade = animated
      && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      && window.isVisible
    if shouldFade {
      panel.alphaValue = 0
      window.addChildWindow(panel, ordered: .above)
      panel.orderFront(nil)
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.10
        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().alphaValue = 1
      }
    } else {
      window.addChildWindow(panel, ordered: .above)
      panel.orderFront(nil)
    }
  }
}

private final class FormatButton: NSButton {
  var invoke: ((NSButton) -> Void)?
  weak var tips: TooltipCoordinator?
  var content: HaruTooltipContent?
  var mark: WritingAction.State = .off {
    didSet { needsDisplay = true; setAccessibilityValue(mark.rawValue) }
  }
  var tint: NSColor = .controlAccentColor
  private var hovering = false
  private var tracking: NSTrackingArea?

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways],
      owner: self, userInfo: nil)
    addTrackingArea(area)
    tracking = area
  }

  override func mouseEntered(with event: NSEvent) {
    hovering = true
    needsDisplay = true
    guard let content, let parent = window?.parent,
      let rect = HaruWindowTooltips.anchorRect(for: bounds, in: self, targetWindow: parent) else { return }
    tips?.request(id: ObjectIdentifier(self), content: content, anchorRect: rect, groupID: "editor-formatting")
  }

  override func mouseExited(with event: NSEvent) {
    hovering = false
    needsDisplay = true
    tips?.pointerExited(id: ObjectIdentifier(self))
  }

  override func viewWillMove(toWindow next: NSWindow?) {
    tips?.invalidateTrigger(id: ObjectIdentifier(self))
    super.viewWillMove(toWindow: next)
  }

  override func draw(_ dirtyRect: NSRect) {
    let shape = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
    if mark == .on { tint.withAlphaComponent(0.22).setFill(); shape.fill() }
    if hovering && isEnabled { NSColor.labelColor.withAlphaComponent(0.17).setFill(); shape.fill() }
    super.draw(dirtyRect)
    if mark == .mixed {
      tint.setFill()
      NSBezierPath(roundedRect: NSRect(x: bounds.midX - 5, y: isFlipped ? bounds.maxY - 2 : 0,
        width: 10, height: 2), xRadius: 1, yRadius: 1).fill()
    }
  }

  @objc func pressed() {
    tips?.invalidateTrigger(id: ObjectIdentifier(self))
    invoke?(self)
  }
}

private final class FloatingEditorToolbar: NSVisualEffectView {
  static let height: CGFloat = 34
  static var naturalWidth: CGFloat { CGFloat(WritingAction.bar.count * 30 + 12) }
  private let scroll = NSScrollView()
  private let strip = NSView()
  private var buttons: [FormatButton] = []
  private var colors = false
  private weak var tips: TooltipCoordinator?
  private let tint: NSColor
  var tooltipEdge: TooltipPlacement { didSet { refresh() } }
  var states: [WritingAction.State] = [] { didSet { refresh() } }
  var marksOnly = false { didSet { refresh() } }
  var perform: ((WritingAction) -> Void)?

  init(tint: NSColor, tips: TooltipCoordinator?, edge: TooltipPlacement) {
    self.tint = tint
    self.tips = tips
    tooltipEdge = edge
    super.init(frame: NSRect(x: 0, y: 0, width: Self.naturalWidth, height: Self.height))
    material = .popover
    state = .active
    wantsLayer = true
    layer?.cornerRadius = 10
    layer?.masksToBounds = true
    scroll.drawsBackground = false
    scroll.documentView = strip
    scroll.frame = bounds
    scroll.autoresizingMask = [.width, .height]
    addSubview(scroll)
    showColors(false)
  }

  required init?(coder: NSCoder) { fatalError() }

  private func showColors(_ showing: Bool) {
    colors = showing
    strip.subviews.forEach { $0.removeFromSuperview() }
    buttons.removeAll()
    var x: CGFloat = 4
    func add(_ title: String, _ symbol: String?, _ handler: @escaping (NSButton) -> Void) {
      let button = FormatButton(frame: NSRect(x: x, y: 4, width: 29, height: 26))
      button.title = symbol == nil ? "Aa" : ""
      if let symbol {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
        button.imagePosition = .imageOnly
      }
      button.isBordered = false
      button.refusesFirstResponder = true
      button.setAccessibilityLabel(title)
      button.tint = tint
      button.tips = tips
      button.content = HaruTooltipContent(title: title, preferredPlacement: tooltipEdge)
      button.target = button
      button.action = #selector(FormatButton.pressed)
      button.invoke = handler
      strip.addSubview(button)
      buttons.append(button)
      x += 30
    }
    if showing {
      add("Formatting", "chevron.left") { [weak self] _ in self?.showColors(false) }
      for color in WritingAction.colors {
        add(color.title, color.symbol) { [weak self] _ in
          self?.perform?(color)
          self?.showColors(false)
        }
        buttons.last?.contentTintColor = HighlightShade(rawValue: color.marker)?.color
      }
    } else {
      for action in WritingAction.bar {
        add(action.marker == "==" ? "Highlight color" : action.title,
          action.command == "textStyles" ? nil : action.symbol) { [weak self] button in
          if action.marker == "==" {
            self?.showColors(true)
          } else if let choices = action.choices {
            let menu = NSMenu()
            let items = WritingMenuItem.styles(choices) { [weak self] in self?.perform?($0) }
            items.forEach { menu.addItem($0) }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.isFlipped ? button.bounds.maxY : 0), in: button)
          } else {
            self?.perform?(action)
          }
        }
        if action.command == "link" {
          let line = NSBox(frame: NSRect(x: x + 2, y: 9, width: 1, height: 16))
          line.boxType = .separator
          strip.addSubview(line)
          x += 5
        }
      }
    }
    strip.frame = NSRect(x: 0, y: 0, width: x + 3, height: Self.height)
    strip.scroll(.zero)
    refresh()
  }

  private func refresh() {
    guard !colors else { return }
    for (index, button) in buttons.enumerated() {
      let action = WritingAction.bar[index]
      button.isEnabled = !marksOnly || action.inlineKey != nil
      button.mark = states.indices.contains(index) ? states[index] : .off
      button.content = action.tooltip(placement: tooltipEdge)
    }
  }
}

private final class LinkControlsController: NSViewController {
  private let label = NSTextField()
  private let url = NSTextField()
  private let controls = NSStackView()
  private let onSave: (String, String) -> Void

  init(initialLabel: String, initialURL: String, isEditable: Bool, onBookmark: (() -> Void)?,
    onOpen: @escaping () -> Void, onCopy: @escaping () -> Void,
    onSave: @escaping (String, String) -> Void, onRemove: @escaping () -> Void) {
    self.onSave = onSave
    super.init(nibName: nil, bundle: nil)
    label.stringValue = initialLabel
    label.placeholderString = "Label"
    url.stringValue = initialURL
    url.placeholderString = "URL"
    for field in [label, url] {
      field.target = self
      field.action = #selector(save)
      field.widthAnchor.constraint(equalToConstant: 260).isActive = true
    }
    controls.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
    controls.spacing = 6
    func add(_ hint: String, _ symbol: String, title: String = "", _ action: @escaping () -> Void) {
      let button = FormatButton(frame: .zero)
      button.title = title
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: hint)
      button.imagePosition = title.isEmpty ? .imageOnly : .imageLeading
      button.isBordered = false
      button.toolTip = hint
      button.setAccessibilityLabel(hint)
      button.cell?.lineBreakMode = .byTruncatingMiddle
      button.widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
      button.invoke = { _ in action() }
      button.target = button
      button.action = #selector(FormatButton.pressed)
      controls.addArrangedSubview(button)
    }
    add("Open link", "arrow.up.right.square", title: initialURL, onOpen)
    add("Copy link", "doc.on.doc", onCopy)
    if isEditable {
      if let onBookmark { add("Show as bookmark", "bookmark", onBookmark) }
      add("Edit link", "pencil") { [weak self] in self?.edit() }
      add("Remove link", "link.badge.minus", onRemove)
    }
    view = NSView()
    show(controls)
  }

  required init?(coder: NSCoder) { fatalError() }

  private func show(_ stack: NSStackView) {
    view.subviews.forEach { $0.removeFromSuperview() }
    view.addSubview(stack)
    stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
    view.setFrameSize(stack.frame.size)
    preferredContentSize = stack.frame.size
  }

  private func edit() {
    let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelEditing))
    cancel.keyEquivalent = "\u{1b}"
    let save = NSButton(title: "Save", target: self, action: #selector(save))
    save.keyEquivalent = "\r"
    let stack = NSStackView(views: [label, url, NSStackView(views: [cancel, save])])
    stack.orientation = .vertical
    stack.alignment = .trailing
    stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
    show(stack)
    view.window?.makeFirstResponder(label)
  }

  @objc private func cancelEditing() { show(controls) }
  @objc private func save() { onSave(label.stringValue, url.stringValue) }
}

private final class EditorPicker: NSViewController, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
  private struct Row {
    let title: String
    let subtitle: String
    let symbol: String
    var completed = false
    var identifiers: [String] = []
    let insert: () -> Void
  }

  private let search = NSSearchField()
  private let table = NSTableView()
  private let message = NSTextField(wrappingLabelWithString: "")
  private let domains: [Kind] = [.tasks, .notes, .journal]
  private var kind: Kind?
  private var source: EntityRef?
  private var insertLink: ((String, String?) -> Void)?
  private var embed: ((EntityRef) -> Void)?
  private var onCancel: () -> Void
  private var candidates: [Row] = []
  private var rows: [Row] = []
  private var observation: AnyCancellable?
  private lazy var unlock = NSButton(title: "Unlock Journal", target: self, action: #selector(authenticate))
  private var query: String { search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }

  init(targets: [LinkTarget], placeholder: String, onInsert: @escaping (String, String?) -> Void,
    onCancel: @escaping () -> Void) {
    self.onCancel = onCancel
    insertLink = onInsert
    super.init(nibName: nil, bundle: nil)
    search.placeholderString = placeholder
    candidates = targets.map { target in
      Row(title: target.name, subtitle: target.subtitle, symbol: target.symbol) { onInsert(target.id, target.name) }
    }
  }

  init(source: EntityRef, initialKind: Kind, initialQuery: String, onEmbed: @escaping (EntityRef) -> Void,
    onCancel: @escaping () -> Void) {
    self.onCancel = onCancel
    self.source = source
    kind = initialKind
    embed = onEmbed
    super.init(nibName: nil, bundle: nil)
    search.stringValue = initialQuery
  }

  required init?(coder: NSCoder) { fatalError() }

  override func loadView() {
    let width: CGFloat = kind == nil ? 320 : 340
    let height: CGFloat = kind == nil ? 280 : 310
    view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
    if let kind {
      let tabs = NSSegmentedControl(labels: domains.map(\.rawValue), trackingMode: .selectOne,
        target: self, action: #selector(switchKind))
      tabs.selectedSegment = domains.firstIndex(of: kind) ?? 0
      tabs.frame = NSRect(x: 10, y: height - 34, width: width - 54, height: 26)
      view.addSubview(tabs)
      let close = NSButton(title: "×", target: self, action: #selector(cancelPicker))
      close.setAccessibilityLabel("Close")
      close.isBordered = false
      close.frame = NSRect(x: width - 36, y: height - 34, width: 26, height: 26)
      view.addSubview(close)
      observation = EntityEmbedStore.shared.$revision.dropFirst().receive(on: RunLoop.main).sink { [weak self] _ in
        self?.loadCandidates()
      }
    }
    search.delegate = self
    search.frame = NSRect(x: 10, y: 246, width: width - 20, height: 24)
    view.addSubview(search)
    let scroll = NSScrollView(frame: NSRect(x: 6, y: 6, width: width - 12, height: 234))
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    table.headerView = nil
    table.backgroundColor = .clear
    table.rowHeight = 40
    let column = NSTableColumn(identifier: .init("choice"))
    column.width = scroll.contentSize.width
    table.addTableColumn(column)
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.delegate = self
    table.dataSource = self
    table.target = self
    table.action = #selector(clickRow)
    scroll.documentView = table
    view.addSubview(scroll)
    message.alignment = .center
    message.frame = NSRect(x: 16, y: 98, width: width - 32, height: 60)
    view.addSubview(message)
    unlock.frame = NSRect(x: width / 2 - 80, y: 64, width: 160, height: 30)
    view.addSubview(unlock)
    loadCandidates()
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    view.window?.makeFirstResponder(search)
  }

  @objc private func cancelPicker() { onCancel() }
  @objc private func authenticate() { Task { await EntityEmbedStore.shared.unlockJournal() } }
  @objc private func switchKind(_ tabs: NSSegmentedControl) {
    guard domains.indices.contains(tabs.selectedSegment) else { return }
    kind = domains[tabs.selectedSegment]
    loadCandidates()
    view.window?.makeFirstResponder(search)
  }

  private var unavailable: String?

  private func loadCandidates() {
    unlock.isHidden = true
    unavailable = nil
    if let kind, let source, let embed {
      search.placeholderString = kind == .tasks ? "Search or create a task…"
        : kind == .notes ? "Search notes…" : "Search journal entries…"
      let result = EntityEmbedStore.shared.candidates(for: kind, excluding: kind == source.domain ? source.id : nil)
      if result.locked {
        unavailable = "Journal is locked\nAuthenticate to browse and embed journal entries."
        unlock.isHidden = false
      } else if result.inaccessible {
        unavailable = "Haru \(kind.rawValue) library unavailable\nOpen Haru \(kind.rawValue) once to prepare its local library."
      }
      candidates = result.items.map { item in
        Row(title: item.title, subtitle: item.subtitle,
          symbol: kind == .tasks ? (item.completed ? "checkmark.circle.fill" : "circle") : kind.symbol,
          completed: item.completed, identifiers: item.identifiers) { embed(item.ref) }
      }
    }
    filter()
  }

  private func filter() {
    let text = query
    let tokens = text.split(whereSeparator: \.isWhitespace).map(String.init)
    var first: [Row] = [], other: [Row] = []
    for row in candidates where tokens.allSatisfy({ token in
      row.title.localizedCaseInsensitiveContains(token) || row.subtitle.localizedCaseInsensitiveContains(token)
        || row.identifiers.contains { $0.caseInsensitiveCompare(token) == .orderedSame }
    }) {
      if row.title.localizedCaseInsensitiveHasPrefix(text) { first.append(row) } else { other.append(row) }
    }
    rows = Array((first + other).prefix(kind == nil ? 50 : 40))
    if let unavailable {
      rows = []
      message.stringValue = unavailable
    } else if let kind {
      if kind == .tasks, !text.isEmpty, let source, let embed {
        rows.insert(Row(title: "Create “\(text)”", subtitle: "New linked task", symbol: "plus.circle.fill") {
          if let created = try? EntityEmbedStore.shared.createTask(title: text, linkedTo: source) { embed(created.ref) }
        }, at: 0)
      }
      message.stringValue = (text.isEmpty ? "No \(kind.rawValue.lowercased()) yet." : "No matching items.")
        + (kind == .tasks ? "\nType a title above to create and embed a new task." : "")
    } else {
      if let insertLink, !text.contains(where: \.isWhitespace),
        ["https://", "http://", "mailto:", "haru-notes://", "haru-tasks://", "haru-journal://", "haru-file:"]
          .contains(where: { text.lowercased().hasPrefix($0) }) {
        rows.insert(Row(title: "Insert URL", subtitle: text, symbol: "link") { insertLink(text, nil) }, at: 0)
      }
      message.stringValue = (text.isEmpty ? "No linkable items yet." : "No matching items.")
        + "\nEnter a full URL (https://…) to insert a web link."
    }
    message.isHidden = !rows.isEmpty
    table.reloadData()
    if !rows.isEmpty { select(0) }
  }

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
    let row = rows[index]
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: row.symbol, accessibilityDescription: nil)
    icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
    let title = NSTextField(labelWithString: row.title)
    if row.completed {
      title.attributedStringValue = NSAttributedString(string: row.title, attributes: [.strikethroughStyle: 1])
    }
    let subtitle = NSTextField(labelWithString: row.subtitle)
    subtitle.font = .systemFont(ofSize: 11)
    subtitle.textColor = .secondaryLabelColor
    for field in [title, subtitle] { field.lineBreakMode = .byTruncatingTail }
    let labels = NSStackView(views: [title, subtitle])
    labels.orientation = .vertical
    labels.spacing = 1
    labels.alignment = .leading
    let stack = NSStackView(views: [icon, labels])
    stack.toolTip = kind == nil ? "Insert link" : "Insert embed"
    return stack
  }

  private func select(_ row: Int) {
    table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    table.scrollRowToVisible(row)
  }

  @objc private func clickRow() {
    if rows.indices.contains(table.clickedRow) { rows[table.clickedRow].insert() }
  }

  func controlTextDidChange(_ obj: Notification) { filter() }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    switch selector {
    case #selector(NSResponder.moveUp(_:)), #selector(NSResponder.moveDown(_:)):
      let delta = selector == #selector(NSResponder.moveUp(_:)) ? -1 : 1
      if !rows.isEmpty { select((table.selectedRow + rows.count + delta) % rows.count) }
    case #selector(NSResponder.insertNewline(_:)):
      if rows.indices.contains(table.selectedRow) { rows[table.selectedRow].insert() }
      else if !query.isEmpty { insertLink?(query, nil) }
    case #selector(NSResponder.cancelOperation(_:)): onCancel()
    default: return false
    }
    return true
  }
}

private final class WritingObjectController: NSViewController, NSTextViewDelegate {
  private let object: WritingObject
  private let expand: (String) -> Void
  private let finish: (NSAttributedString?) -> Void
  private let day = NSDatePicker()
  private let source = NSTextView()
  private let scroll = NSScrollView()
  private let preview = NSImageView()
  private let status = NSTextField(labelWithString: "")
  private var render: Task<Void, Never>?
  private var vector: String?
  private lazy var save = NSButton(title: "Save", target: self, action: #selector(commit))
  private lazy var expandButton = NSButton(title: "Expand", target: self, action: #selector(openDiagram))

  init(_ object: WritingObject, expand: @escaping (String) -> Void, finish: @escaping (NSAttributedString?) -> Void) {
    self.object = object
    self.expand = expand
    self.finish = finish
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError() }

  override func loadView() {
    let width: CGFloat = object.isDate ? 320 : 460
    day.datePickerStyle = .clockAndCalendar
    day.datePickerElements = .yearMonthDay
    day.dateValue = object.day
    day.sizeToFit()
    view = NSView(frame: NSRect(x: 0, y: 0, width: width, height: object.isDate ? day.frame.height + 68 : 390))
    source.string = object.source
    source.delegate = self
    if object.isDate {
      day.setFrameOrigin(NSPoint(x: (width - day.frame.width) / 2, y: 54))
      view.addSubview(day)
      let today = NSButton(title: "Today", target: self, action: #selector(setToday))
      today.frame = NSRect(x: 10, y: 10, width: 80, height: 32)
      view.addSubview(today)
    } else {
      let title = NSTextField(labelWithString: object.diagram ? "Mermaid" : "LaTeX")
      title.font = .boldSystemFont(ofSize: 14)
      title.frame = NSRect(x: 16, y: 350, width: 120, height: 24)
      view.addSubview(title)
      let tabs = NSSegmentedControl(labels: ["Source", "Preview"], trackingMode: .selectOne,
        target: self, action: #selector(switchMode))
      tabs.selectedSegment = 0
      tabs.frame = NSRect(x: 260, y: 350, width: 184, height: 28)
      view.addSubview(tabs)
      scroll.frame = NSRect(x: 16, y: 54, width: 428, height: 286)
      scroll.hasVerticalScroller = true
      source.isRichText = false
      source.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
      source.isAutomaticSpellingCorrectionEnabled = false
      source.isAutomaticQuoteSubstitutionEnabled = false
      source.isAutomaticDashSubstitutionEnabled = false
      source.isVerticallyResizable = true
      source.autoresizingMask = .width
      source.frame = NSRect(origin: .zero, size: scroll.contentSize)
      source.textContainer?.widthTracksTextView = true
      scroll.documentView = source
      view.addSubview(scroll)
      preview.frame = scroll.frame
      preview.imageScaling = .scaleProportionallyUpOrDown
      preview.isHidden = true
      view.addSubview(preview)
      status.frame = NSRect(x: 16, y: 190, width: 428, height: 24)
      status.alignment = .center
      view.addSubview(status)
      expandButton.frame = NSRect(x: 10, y: 10, width: 90, height: 32)
      expandButton.isHidden = true
      view.addSubview(expandButton)
    }
    let cancel = NSButton(title: "Cancel", target: self, action: #selector(abortEditing))
    cancel.keyEquivalent = "\u{1b}"
    cancel.frame = NSRect(x: width - 170, y: 10, width: 80, height: 32)
    save.frame = NSRect(x: width - 90, y: 10, width: 80, height: 32)
    save.bezelColor = .controlAccentColor
    view.addSubview(cancel)
    view.addSubview(save)
    updateSave()
  }

  override func viewDidDisappear() {
    render?.cancel()
    super.viewDidDisappear()
  }

  private func updateSave() {
    save.isEnabled = !source.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !source.string.contains("\u{fffc}")
  }

  func textDidChange(_ notification: Notification) { updateSave() }
  @objc private func setToday() { day.dateValue = Date() }
  @objc private func abortEditing() { finish(nil) }
  @objc private func commit() { finish(object.replacement(source: source.string, day: day.dateValue)) }
  @objc private func openDiagram() { if let vector { expand(vector) } }

  @objc private func switchMode(_ tabs: NSSegmentedControl) {
    render?.cancel()
    scroll.isHidden = tabs.selectedSegment == 1
    preview.isHidden = !scroll.isHidden
    expandButton.isHidden = true
    preview.image = nil
    status.stringValue = ""
    guard scroll.isHidden else { view.window?.makeFirstResponder(source); return }
    status.stringValue = "Rendering…"
    let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    render = Task { [weak self, object, text = source.string] in
      let result = await InlineRenderer.shared.image(.init(source: text, diagram: object.diagram,
        display: object.value != "1", size: 22, dark: dark))
      guard !Task.isCancelled, let self else { return }
      guard let result else { self.status.stringValue = "Preview unavailable. Check the source or save it to edit later."; return }
      self.status.stringValue = ""
      self.preview.image = NSImage(cgImage: result.bitmap, size: .zero)
      self.vector = result.vector
      self.expandButton.isHidden = !object.diagram || self.vector?.isEmpty != false
    }
  }
}

extension ListTextView {
  func presentWritingObject(at point: NSPoint, clicks: Int) -> Bool {
    guard let storage = textStorage, window != nil, let insertion = geometry.insertionOffset(at: point) else { return false }
    for index in [insertion, insertion - 1] {
      guard let (object, range) = WritingObject.read(storage, at: index),
        !object.diagram || clicks == 1 else { continue }
      guard geometry.popoverAnchor(for: range)?.contains(point) == true else { continue }
      editWritingObject(object, replacing: range)
      return true
    }
    return false
  }

  func editWritingObject(_ object: WritingObject, replacing range: NSRange) {
    guard let window, let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
    if !object.isDate && object.value != "1" && richEditing { editSource(object, replacing: range); return }
    let original = string
    let previous = WritingObject.read(storage, at: range.location)?.0
    linkPopover?.close()
    guard let anchor = geometry.popoverAnchor(for: range) else { return }
    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = WritingObjectController(object, expand: { [weak window] vector in
      if let window { DiagramViewer.open(vector, from: window) }
    }) { [weak self, weak popover] part in
      popover?.close()
      guard let self else { return }
      self.window?.makeFirstResponder(self)
      guard let part, self.isEditable, !self.hasMarkedText(), self.string.utf8.elementsEqual(original.utf8),
        let storage = self.textStorage, WritingObject.read(storage, at: range.location)?.0 == previous else { return }
      self.replaceRich(range, with: part)
    }
    linkPopover = popover
    popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
  }
}
