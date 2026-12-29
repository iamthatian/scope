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

extension ListTextView {
  func applyStyle(_ action: WritingAction) {
    guard isEditable, !hasMarkedText(), selectedRanges.count == 1 else { return }
    if richEditing, action.command != "link", let storage = textStorage {
      if let (range,part) = Formatting.styled(storage, selection: selectedRange(), action: action) {
        replaceRich(range, with: part, select: true)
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

  private func presentLinkPicker() {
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
  var width: CGFloat = 0
  var tooltipEdge: TooltipPlacement = .top
  var tooltipCoordinator: TooltipCoordinator?
  var toolbarTint: Color = .accentColor
  var perform: ((WritingAction) -> Void)?
}

private struct FloatingToolbarHost: View {
  @ObservedObject var model: FloatingToolbarModel

  var body: some View {
    FloatingEditorToolbar(
      states: model.states,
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
  var reposition: (() -> Void)?
  private var palette: NSPanel?
  private var toolbarModel: FloatingToolbarModel?
  private var pending: Task<Void, Never>?
  private var presentedRange: NSRange?
  private var presentedSelection: NSRange?
  private var isPerformingToolbarAction = false
  private let searchOverlay = SearchScrollbarOverlayView()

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

  override func layout() {
    super.layout()
    layoutSearchOverlay()
  }

  func dismissPalette(reason: String = "unspecified") {
    if palette != nil || pending != nil {
      HaruEditorTrace.count("palette.dismissed.\(reason)")
    }
    pending?.cancel()
    pending = nil
    presentedRange = nil
    presentedSelection = nil
    if let palette {
      palette.parent?.removeChildWindow(palette)
      palette.orderOut(nil)
      self.palette = nil
    }
    toolbarModel = nil
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    dismissPalette(reason: "windowChange")
    super.viewWillMove(toWindow: newWindow)
  }

  // The window hosts the bar so short editors don't clip it. Track ancestor scrolling too.
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if palette != nil { refreshSelection() }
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
    if palette != nil, !isPerformingToolbarAction { refreshSelection() }
    reposition?()
  }

  func refreshSelection() {
    guard let editor = documentView as? ListTextView, let window,
      (window.firstResponder === editor || isPerformingToolbarAction),
      editor.selectedRange().length > 0 else {
      dismissPalette(reason: "unfocused")
      return
    }
    if presentedRange != editor.selectedRange() { dismissPalette(reason: "selectionChanged") }
    guard pending == nil else { return }
    // Only the initial appearance is debounced while selecting. Once the panel
    // exists, formatting changes update its model instead of recreating it.
    let delay = palette == nil
    pending = Task { @MainActor [weak self] in
      if delay { try? await Task.sleep(for: .milliseconds(160)) }
      guard !Task.isCancelled, let self else { return }
      self.positionPalette()
      self.pending = nil
    }
  }

  private func positionPalette() {
    guard let editor = documentView as? ListTextView, let window,
      (window.firstResponder === editor || (palette != nil && isPerformingToolbarAction)),
      !editor.hasMarkedText(), !editor.sourceMode,
      editor.isEditable, editor.selectedRanges.count == 1, editor.selectedRange().length > 0,
      let storage = editor.textStorage,
      !(storage.string as NSString).substring(with: editor.selectedRange())
        .trimmingCharacters(in: CharacterSet(charactersIn: "\u{fffc}\n\r")).isEmpty
    else {
      dismissPalette(reason: "invalidSelection")
      return
    }
    let range = editor.selectedRange()
    guard !isHiddenOrHasHiddenAncestor else {
      dismissPalette(reason: "hidden")
      return
    }
    func lineRect(_ selection: NSRange) -> NSRect {
      let screen = editor.firstRect(forCharacterRange: selection, actualRange: nil)
      return convert(window.convertFromScreen(screen), from: nil)
    }
    let first = lineRect(range)
    let last = lineRect(NSRange(location: NSMaxRange(range) - 1, length: 1))
    let selection = first.union(last)
    let visible = contentView.frame.intersection(visibleRect).insetBy(dx: 4, dy: 0)
    let available = convert(window.contentLayoutRect, from: nil).insetBy(dx: 4, dy: 4)
    guard selection.intersects(visible), visible.width > 0 else {
      dismissPalette(reason: "offscreen")
      return
    }

    // Prefer staying in the editor, then use surrounding window space. Never clamp
    // the bar back onto selected text, even for a selection filling the viewport.
    let height = FloatingEditorToolbar.height
    let above = selection.minY - 6 - height
    let below = selection.maxY + 6
    let fitsAbove = above >= available.minY && selection.minY >= visible.minY
    let fitsBelow = below + height <= available.maxY && selection.maxY <= visible.maxY
    guard fitsAbove || fitsBelow else {
      dismissPalette(reason: "noFit")
      return
    }
    let useAbove = fitsAbove
    let states = WritingAction.bar.map { $0.state(in: storage, selection: range) }
    let barWidth = min(visible.width, CGFloat(WritingAction.bar.count * 30 + 24))
    let frame = NSRect(
      x: max(visible.minX, min(first.midX - barWidth / 2, visible.maxX - barWidth)),
      y: useAbove ? above : below, width: barWidth, height: height)
    let target = window.convertToScreen(convert(frame, to: nil))
    if let palette, let model = toolbarModel {
      // Retain panel, host view and selection ownership; reflect the new
      // formatting state and reposition only when geometry changed.
      if model.states != states { model.states = states }
      model.width = visible.width
      model.tooltipEdge = useAbove ? .top : .bottom
      presentedRange = range
      if palette.frame != target { palette.setFrame(target, display: true) }
      return
    }
    let model = FloatingToolbarModel()
    model.states = states
    model.width = visible.width
    model.tooltipEdge = useAbove ? .top : .bottom
    model.tooltipCoordinator = tooltipCoordinator
    model.toolbarTint = toolbarTint
    model.perform = { [weak self, weak editor] action in
      guard let self, self.palette?.isVisible == true, let editor,
        editor.selectedRange() == range else { return }
      self.isPerformingToolbarAction = true
      defer { self.isPerformingToolbarAction = false }
      editor.applyStyle(action)
      // Update formatting state in place. The panel and its selection
      // ownership survive the formatting transaction.
      if let storage = editor.textStorage, let model = self.toolbarModel {
        model.states = WritingAction.bar.map { $0.state(in: storage, selection: range) }
      }
      self.positionPalette()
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
    window.addChildWindow(panel, ordered: .above)
    panel.orderFront(nil)
  }
}

/// Contextual floating formatting toolbar anchored near selected text in Notes, Journal, and Tasks.
struct FloatingEditorToolbar: View {
  static let height: CGFloat = 34
  var barWidth: CGFloat { min(width, CGFloat(WritingAction.bar.count * 30 + 24)) }
  let states: [WritingAction.State]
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
          Button { choosingColor = false } label: {
            Image(systemName: "chevron.left").frame(width: 26, height: 26)
          }.buttonStyle(.plain).accessibilityLabel("Formatting")
          ForEach(WritingAction.colors) { color in
            Button { perform(color) } label: {
              Group {
                if let shade = HighlightShade(rawValue: color.marker) {
                  Circle().fill(Color(shade.color)).frame(width: 16, height: 16)
                } else {
                  Image(systemName: "eraser")
                }
              }.frame(width: 28, height: 26).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(color.title).haruTooltip(color.title)
          }
        } else {
          ForEach(WritingAction.bar.indices, id: \.self) { index in
            let action = WritingAction.bar[index]
            let state = states[index]
            if action.marker == "==" {
              Button { choosingColor = true } label: {
                Image(systemName: "highlighter").frame(width: 29, height: 26)
                  .background(.tint.opacity(state == .on ? 0.22 : 0), in: .rect(cornerRadius: 6))
              }
              .buttonStyle(.plain)
              .accessibilityLabel("Highlight color")
              .haruTooltip("Highlight color")
            } else {
              Button {
                perform(action)
              } label: {
                Label(action.title, systemImage: action.symbol)
                  .labelStyle(.iconOnly).font(.body.weight(.medium))
                  .frame(width: 29, height: 26)
                  .background(
                    .primary.opacity(hoveredIndex == index ? 0.17 : 0), in: .rect(cornerRadius: 6)
                  )
                  .background(.tint.opacity(state == .on ? 0.22 : 0), in: .rect(cornerRadius: 6))
                  .overlay(alignment: .bottom) {
                    if state == .mixed { Capsule().fill(.tint).frame(width: 10, height: 2) }
                  }
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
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
