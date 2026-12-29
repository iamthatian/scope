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
      let range = selectedRange()
      if range.length > 0, applyInlineAttributes(action, in: range) {
        return
      }
      if let (targetRange, part) = Formatting.styled(storage, selection: range, action: action) {
        replaceRich(targetRange, with: part, select: true)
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

  private enum ToolbarInteractionState: Equatable {
    case hidden
    case selecting
    case visible
    case performingCommand
  }
  private var toolbarState: ToolbarInteractionState = .hidden

  func dismissPalette(reason: String = "unspecified") {
    if palette != nil || pending != nil {
      HaruEditorTrace.count("palette.dismissed.\(reason)")
    }
    pending?.cancel()
    pending = nil
    presentedRange = nil
    presentedSelection = nil
    toolbarState = .hidden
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
    if palette != nil, toolbarState != .performingCommand { refreshSelection() }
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
      refreshSelection()
    }
    reposition?()
  }

  func refreshSelection() {
    if isPerformingToolbarAction || toolbarState == .performingCommand { return }
    guard let editor = documentView as? ListTextView, let window,
      window.firstResponder === editor,
      editor.selectedRange().length > 0 else {
      dismissPalette(reason: "unfocused")
      return
    }
    // Never destroy an already-visible persistent toolbar on a selection change;
    // update its model and anchor in place once the selection settles.
    let currentRange = editor.selectedRange()
    if palette != nil {
      if presentedRange != currentRange {
        pending?.cancel()
        pending = nil
        positionPalette()
      }
      return
    }
    if presentedRange != currentRange {
      pending?.cancel()
      pending = nil
    }
    guard pending == nil else { return }
    toolbarState = .selecting
    pending = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(160))
      guard !Task.isCancelled, let self else { return }
      self.pending = nil
      self.positionPalette()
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
      guard let self, self.palette?.isVisible == true, let editor else { return }
      let activeRange = editor.selectedRange()
      guard activeRange.length > 0 else {
        self.dismissPalette(reason: "emptySelection")
        return
      }
      self.isPerformingToolbarAction = true
      self.toolbarState = .performingCommand
      defer {
        self.isPerformingToolbarAction = false
        self.toolbarState = self.palette != nil ? .visible : .hidden
      }
      editor.applyStyle(action)
      // Recalculate button states from the live selection and reposition only after
      // the formatting transaction settles.
      let postRange = editor.selectedRange()
      if postRange.length > 0, let storage = editor.textStorage, let model = self.toolbarModel {
        model.states = WritingAction.bar.map { $0.state(in: storage, selection: postRange) }
        self.presentedRange = postRange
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
    toolbarState = .visible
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

private struct LinkControlsView: View {
  let initialLabel: String
  let initialURL: String
  let isEditable: Bool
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
    onOpen: @escaping () -> Void,
    onCopy: @escaping () -> Void,
    onSave: @escaping (String, String) -> Void,
    onRemove: @escaping () -> Void
  ) {
    self.initialLabel = initialLabel
    self.initialURL = initialURL
    self.isEditable = isEditable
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
        TextField("Label", text: $labelText)
          .textFieldStyle(.roundedBorder)
        TextField("URL", text: $urlText)
          .textFieldStyle(.roundedBorder)
          .onSubmit { onSave(labelText, urlText) }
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
        Button(action: onOpen) {
          HStack(spacing: 4) {
            Image(systemName: "arrow.up.right.square")
            Text(initialURL)
              .lineLimit(1)
              .truncationMode(.middle)
              .frame(maxWidth: 200, alignment: .leading)
          }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.tint)
        .help("Open link")

        Divider().frame(height: 14)

        Button(action: onCopy) {
          Image(systemName: "doc.on.doc")
        }
        .buttonStyle(.plain)
        .help("Copy link")

        if isEditable {
          Button { editing = true } label: {
            Image(systemName: "pencil")
          }
          .buttonStyle(.plain)
          .help("Edit link")

          Button(action: onRemove) {
            Image(systemName: "link.badge.minus")
          }
          .buttonStyle(.plain)
          .help("Remove link")
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
    }
  }
}
