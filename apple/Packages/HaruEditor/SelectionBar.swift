import SwiftUI

private struct WritingEditorKey: FocusedValueKey {
  typealias Value = ListTextView
}

extension FocusedValues {
  var writingEditor: ListTextView? {
    get { self[WritingEditorKey.self] }
    set { self[WritingEditorKey.self] = newValue }
  }
}

struct WritingCommands: Commands {
  @FocusedValue(\.writingEditor) private var editor

  var body: some Commands {
    CommandMenu("Format") {
      actions(WritingAction.inline)
      Menu("Highlight color") {
        HighlightChoices { editor?.applyStyle($0) }
      }.disabled(editor == nil)
      Divider()
      actions(WritingAction.paragraphs)
      Divider()
      actions(WritingAction.lists)
    }
  }

  private func actions(_ group: [WritingAction]) -> some View {
    ForEach(group) { action in
      HaruButton(verbatim: action.title, systemImage: action.symbol) { editor?.applyStyle(action) }
        .keyboardShortcut(action.editorShortcut)
        .disabled(editor == nil)
    }
  }
}

private extension WritingAction {
  var editorShortcut: KeyboardShortcut? {
    guard let character = key.first else { return nil }
    let modifiers: EventModifiers = character == "k" ? [.command, .option] : shifted ? [.command, .shift] : .command
    return KeyboardShortcut(KeyEquivalent(character), modifiers: modifiers)
  }

  func tooltip(placement: TooltipPlacement) -> HaruTooltipContent {
    if key == "b" || key == "i" {
      return .command(key == "b" ? .bold : .italic, titleOverride: title, preferredPlacement: placement)
    }
    let shortcut = editorShortcut.map { binding in
      HaruKeyboardShortcut(key.uppercased(), modifiers: [
        binding.modifiers.contains(.option) ? "⌥" : "",
        binding.modifiers.contains(.shift) ? "⇧" : "",
        "⌘"
      ])
    }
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
        replaceRich(targetRange, with: part, select: true, origin: .userToolbar, intent: .formatting)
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
    guard let window, let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
    let label = (storage.string as NSString).substring(with: range)
    let screenRect = firstRect(forCharacterRange: range, actualRange: nil)
    var anchor = convert(window.convertFromScreen(screenRect), from: nil)
    if anchor.width < 1 { anchor.size.width = 1 }
    if anchor.height < 1 { anchor.size.height = 16 }
    let popover = NSPopover()
    popover.behavior = .transient
    let view = LinkControlsView(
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
    popover.contentViewController = NSHostingController(rootView: view)
    popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
    linkPopover = popover
  }

  func presentLinkPicker() {
    linkPopover?.close()
    guard let window else { return }
    let snapshotBody = string
    let snapshotSelection = selectedRange()
    scrollRangeToVisible(snapshotSelection)
    let screenRect = firstRect(forCharacterRange: snapshotSelection, actualRange: nil)
    var anchor = convert(window.convertFromScreen(screenRect), from: nil)
    if anchor.width < 1 { anchor.size.width = 1 }
    if anchor.height < 1 { anchor.size.height = 16 }
    if !visibleRect.intersects(anchor) {
      anchor = NSRect(x: visibleRect.midX, y: visibleRect.midY, width: 1, height: 16)
    }

    let popover = NSPopover()
    popover.behavior = .transient
    let targets = linkTargets?() ?? []
    let picker = LinkPickerView(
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
    popover.contentViewController = NSHostingController(
      rootView: picker.background(HaruColors.surfacePopover).haruTooltipHost())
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
    guard let window else { return }
    let snapshotBody = string
    let targetRange = replacing ?? selectedRange()
    scrollRangeToVisible(targetRange)
    let screenRect = firstRect(forCharacterRange: targetRange, actualRange: nil)
    var anchor = convert(window.convertFromScreen(screenRect), from: nil)
    if anchor.width < 1 { anchor.size.width = 1 }
    if anchor.height < 1 { anchor.size.height = 16 }
    if !visibleRect.intersects(anchor) {
      anchor = NSRect(x: visibleRect.midX, y: visibleRect.midY, width: 1, height: 16)
    }

    let popover = NSPopover()
    popover.behavior = .transient
    let picker = EntityEmbedPicker(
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
    popover.contentViewController = NSHostingController(
      rootView: picker.background(HaruColors.surfacePopover).haruTooltipHost())
    linkPopover = popover
    popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
  }
}

/// Observable formatting state for one persistent toolbar panel.
@MainActor final class FloatingToolbarModel: ObservableObject {
  @Published var states: [WritingAction.State] = []
  @Published var marksOnly = false
  @Published var width: CGFloat = 0
  var tooltipEdge: TooltipPlacement = .top
  var tooltipCoordinator: TooltipCoordinator?
  var toolbarTint: Color = .accentColor
  var perform: ((WritingAction) -> Void)?
}

private struct FloatingToolbarHost: View {
  @ObservedObject var model: FloatingToolbarModel

  var body: some View {
    FloatingEditorToolbar(
      states: model.states, marksOnly: model.marksOnly,
      width: max(1, model.width),
      tooltipEdge: model.tooltipEdge,
      tooltipCoordinator: model.tooltipCoordinator,
      toolbarTint: model.toolbarTint
    ) { action in model.perform?(action) }
  }
}

// Keep the palette outside the document so it never affects line layout or selection.
final class WritingScrollView: NSScrollView {
  weak var tooltipCoordinator: TooltipCoordinator?
  var toolbarTint: Color = .accentColor
  weak var suggestions: EditorSuggestions?
  var reposition: (() -> Void)?
  private var palette: NSPanel?
  private var toolbarModel: FloatingToolbarModel?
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
    // nested inside SwiftUI ScrollViews keep the bar glued to the selected text.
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
    toolbarModel = nil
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
    let runs = editor.geometry.selection(in: editor.visibleRect).text
    guard let anchor = anchorOffset ?? runs.first?.range.location,
      let hit = runs.first(where: { NSLocationInRange(anchor, $0.range) }) else { return nil }
    anchorOffset = anchor
    let line = runs.filter { abs($0.rect.midY - hit.rect.midY) < 4 }
      .reduce(NSRect.null) { $0.union($1.rect) }
    let first = convert(line, from: editor)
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

    if let palette, let model = toolbarModel {
      model.marksOnly = capabilities.containsProtectedContent
      if model.states != states { model.states = states }
      if model.width != visible.width { model.width = visible.width }
      model.tooltipEdge = useAbove ? .top : .bottom
      presentedRange = range
      if palette.frame != target { palette.setFrame(target, display: true) }
      if palette.parent !== window {
        window.addChildWindow(palette, ordered: .above)
        palette.orderFront(nil)
      }
      return
    }
    let model = FloatingToolbarModel()
    model.states = states
    model.marksOnly = capabilities.containsProtectedContent
    model.width = visible.width
    model.tooltipEdge = useAbove ? .top : .bottom
    model.tooltipCoordinator = tooltipCoordinator
    model.toolbarTint = toolbarTint
    model.perform = { [weak self, weak editor] action in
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
      guard postRange.length > 0, let storage = editor.textStorage, let model = self.toolbarModel else {
        self.dismissPalette(reason: "emptySelection")
        return
      }
      let after = SelectionCapabilities(postRange, in: storage)
      self.presentedGeneration = editor.selectionCoordinator.generation
      model.marksOnly = after.containsProtectedContent
      let newStates = WritingAction.bar.map { editor.richEditing ? $0.state(in: storage, capabilities: after)
        : $0.state(in: storage, selection: postRange) }
      if model.states != newStates { model.states = newStates }
      self.presentedRange = postRange
      // Keep the toolbar rock-solid under the pointer for inline style toggles (Bold,
      // Italic, Underline, Strike, Code, Highlight) just like Linear — never shift or
      // query partially-invalidated TextKit 2 fragments mid-click.
      if isInlineToggle {
        return
      }
      self.positionPalette(animated: false, lockPlacement: true)
    }
    let bar = FloatingToolbarHost(model: model)

    // SwiftUI can paint over subviews added directly to its hosting view while
    // leaving their hit regions live. Keep drawing and hit testing together.
    let panel = NSPanel(contentRect: target, styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.isReleasedWhenClosed = false
    panel.hidesOnDeactivate = true
    let host = NSHostingView(rootView: AnyView(bar))
    host.sizingOptions = []
    if tooltipCoordinator != nil {
      let anchor = HaruTooltipAnchor { [weak host, weak window] rect in
        guard let host, let window,
          let converted = HaruWindowTooltips.anchorRect(
            for: rect, in: host, targetWindow: window)
        else { return rect }
        return converted
      }
      host.rootView = AnyView(bar.environment(\.haruTooltipAnchor, anchor))
    }
    panel.contentView = host
    panel.setFrame(target, display: true)
    presentedRange = range
    toolbarModel = model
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

/// Contextual floating formatting toolbar anchored near selected text in Notes, Journal, and Tasks.
struct FloatingEditorToolbar: View {
  static let height: CGFloat = 34
  static var naturalWidth: CGFloat {
    let count = WritingAction.bar.count
    // 29pt buttons + 1pt spacing + 5pt divider after link + 8pt horizontal padding
    return CGFloat(count * 29 + max(0, count - 1) + 5 + 8)
  }
  var barWidth: CGFloat { min(width, Self.naturalWidth) }
  let states: [WritingAction.State]
  var marksOnly = false
  let width: CGFloat
  let tooltipEdge: TooltipPlacement
  let tooltipCoordinator: TooltipCoordinator?
  let toolbarTint: Color
  let perform: (WritingAction) -> Void
  @SwiftUI.State private var hoveredIndex: Int?
  @SwiftUI.State private var choosingColor = false

  var body: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 1) {
        if choosingColor {
          NativeChoice(label: "Formatting", title: "", symbol: "chevron.left",
            action: { choosingColor = false }).frame(width: 26, height: 26)
          ForEach(WritingAction.colors) { color in
            let shade = HighlightShade(rawValue: color.marker)
            NativeChoice(label: color.title, title: "", symbol: shade == nil ? "eraser" : "circle.fill",
              tint: shade.map { Color($0.color) }, action: { perform(color); choosingColor = false })
              .frame(width: 28, height: 26).haruTooltip(color.title)
          }
        } else {
          ForEach(WritingAction.bar.indices, id: \.self) { index in
            let action = WritingAction.bar[index]
            let state = states[index]
            if let choices = action.choices, action.marker != "==" {
              NativeChoice(label: action.title, title: action.command == "textStyles" ? "Aa" : "",
                symbol: action.command == "textStyles" ? nil : action.symbol, items: choices.map { item in
                  .init(title: item.title, symbol: item.symbol) { perform(item) }
                })
                .disabled(marksOnly).frame(width: 29, height: 26).haruTooltip(action.title)
            } else {
              let highlight = action.marker == "=="
              NativeChoice(label: highlight ? "Highlight color" : action.title, title: "",
                symbol: highlight ? "highlighter" : action.symbol, action: {
                  if highlight { choosingColor = true } else { perform(action) }
                })
                .frame(width: 29, height: 26)
                .disabled(marksOnly && action.inlineKey == nil)
                .background(.primary.opacity(hoveredIndex == index ? 0.17 : 0), in: .rect(cornerRadius: 6))
                .background(.tint.opacity(state == .on ? 0.22 : 0), in: .rect(cornerRadius: 6))
                .overlay(alignment: .bottom) {
                  if state == .mixed { Capsule().fill(.tint).frame(width: 10, height: 2).allowsHitTesting(false) }
                }
                .onHover { inside in
                  if inside { hoveredIndex = index }
                  else if hoveredIndex == index { hoveredIndex = nil }
                }
                .haruTooltip(action.tooltip(placement: tooltipEdge), group: "editor-formatting")
                .accessibilityValue(state.rawValue)
            }
            if action.command == "link" { Divider().frame(height: 16).padding(.horizontal, 2) }
          }
        }
      }.padding(4)
    }.scrollIndicators(.hidden)
      .frame(width: barWidth, height: Self.height)
      .floatingControlSurface(cornerRadius: 10)
      .contentShape(Rectangle())
      .environment(\.haruTooltipCoordinator, tooltipCoordinator)
      .tint(toolbarTint)
      .pointerStyle(.default)
      .focusEffectDisabled()
  }
}

private struct LinkControlsView: View {
  let initialLabel: String
  let initialURL: String
  let isEditable: Bool
  let onBookmark: (() -> Void)?
  let onOpen: () -> Void
  let onCopy: () -> Void
  let onSave: (String, String) -> Void
  let onRemove: () -> Void

  @SwiftUI.State private var editing = false
  @SwiftUI.State private var labelText: String
  @SwiftUI.State private var urlText: String

  init(
    initialLabel: String,
    initialURL: String,
    isEditable: Bool,
    onBookmark: (() -> Void)?,
    onOpen: @escaping () -> Void,
    onCopy: @escaping () -> Void,
    onSave: @escaping (String, String) -> Void,
    onRemove: @escaping () -> Void
  ) {
    self.initialLabel = initialLabel
    self.initialURL = initialURL
    self.isEditable = isEditable
    self.onBookmark = onBookmark
    self.onOpen = onOpen
    self.onCopy = onCopy
    self.onSave = onSave
    self.onRemove = onRemove
    _labelText = SwiftUI.State(initialValue: initialLabel)
    _urlText = SwiftUI.State(initialValue: initialURL)
  }

  var body: some View {
    if editing {
      VStack(alignment: .leading, spacing: 8) {
        PopoverField(text: $labelText, placeholder: "Label", submit: { onSave(labelText, urlText) })
        PopoverField(text: $urlText, placeholder: "URL", autoFocus: false, submit: { onSave(labelText, urlText) })
        HStack {
          Spacer()
          Button("Cancel") { editing = false }
          Button("Save") { onSave(labelText, urlText) }
            .keyboardShortcut(.defaultAction)
        }
      }
      .padding(10)
      .frame(width: 280)
    } else {
      HStack(spacing: 6) {
        NativeChoice(label: "Open link", title: initialURL, symbol: "arrow.up.right.square", action: onOpen)
          .frame(maxWidth: 200).help("Open link")
        Divider().frame(height: 14)
        NativeChoice(label: "Copy link", title: "", symbol: "doc.on.doc", action: onCopy).help("Copy link")
        if isEditable {
          if let onBookmark {
            NativeChoice(label: "Show as bookmark", title: "", symbol: "bookmark", action: onBookmark).help("Show as bookmark")
          }
          NativeChoice(label: "Edit link", title: "", symbol: "pencil", action: { editing = true }).help("Edit link")
          NativeChoice(label: "Remove link", title: "", symbol: "link.badge.minus", action: onRemove).help("Remove link")
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
    }
  }
}

extension ListTextView {
  func presentWritingObject(at point: NSPoint, clicks: Int) -> Bool {
    guard let storage = textStorage, let window else { return false }
    let insertion = characterIndexForInsertion(at: point)
    for index in [insertion, insertion - 1] {
      guard let (object, range) = WritingObject.read(storage, at: index),
        !object.diagram || clicks == 1 else { continue }
      let rect = firstRect(forCharacterRange: range, actualRange: nil)
      guard convert(window.convertFromScreen(rect), from: nil).contains(point) else { continue }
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
    let rect = firstRect(forCharacterRange: range, actualRange: nil)
    let anchor = convert(window.convertFromScreen(rect), from: nil)
    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = NSHostingController(rootView:
      WritingObjectEditor(object, expand: { [weak window] vector in
        if let window { DiagramViewer.open(vector, from: window) }
      }) { [weak self, weak popover] part in
        popover?.close()
        guard let self else { return }
        self.window?.makeFirstResponder(self)
        guard let part, self.isEditable, !self.hasMarkedText(), self.string.utf8.elementsEqual(original.utf8),
          let storage = self.textStorage, WritingObject.read(storage, at: range.location)?.0 == previous else { return }
        self.replaceRich(range, with: part)
      })
    linkPopover = popover
    popover.show(relativeTo: anchor, of: self, preferredEdge: .maxY)
  }
}
