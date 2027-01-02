#if os(iOS)
  import Combine
  import UIKit
  import PhotosUI
  import ImageIO
  import UniformTypeIdentifiers


  final class BodyTextView: UITextView, AttachmentRendererHost {
    var attachmentPreviews: Set<ExtensionRegistry.Preview> { projection.session.extensions.previews }

    /// Routes system undo/redo (keyboard, shake to undo, edit menu) into the
    /// single authoritative `EditorHistory` owned by the session.
    override var undoManager: UndoManager? {
      (delegate as? WritingSession)?.undoBridge ?? super.undoManager
    }

    let gutterButton = UIButton(type: .system)
    private(set) var moveOffset: Int?
    private var hoveredOffset: Int?
    var draggingBlock = false { didSet { setNeedsLayout() } }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
      super.init(frame: frame, textContainer: textContainer)
      // Keep a stable, permanent leading gutter so the insertion affordance
      // never covers editable text or changes the line layout when it appears.
      var insets = textContainerInset
      insets.left = max(insets.left, 28)
      textContainerInset = insets
      var configuration = UIButton.Configuration.plain()
      configuration.image = UIImage(systemName: "plus")
      configuration.baseForegroundColor = .secondaryLabel
      configuration.background.backgroundColor = .secondarySystemBackground
      configuration.cornerStyle = .capsule
      gutterButton.configuration = configuration
      gutterButton.accessibilityLabel = "Insert block"
      gutterButton.addTarget(self, action: #selector(insertFromGutter), for: .touchUpInside)
      gutterButton.alpha = 0
      addSubview(gutterButton)
      registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self,
        UITraitAccessibilityContrast.self]) { (view: BodyTextView, _: UITraitCollection) in
        guard view.window != nil, let session = view.delegate as? WritingSession else { return }
        view.style(source: session.source)
        view.setNeedsLayout()
      }
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(gutterHover(_:))))
    }

    func installBlockDragging(_ session: WritingSession) {
      let drag = UIDragInteraction(delegate: session)
      drag.isEnabled = true
      gutterButton.addInteraction(drag)
      addInteraction(UIDropInteraction(delegate: session))
    }

    @objc private func gutterHover(_ gesture: UIHoverGestureRecognizer) {
      guard !draggingBlock else { return }
      let point = gesture.location(in: self)
      if gesture.state == .began || gesture.state == .changed {
        if gutterButton.alpha > 0 && gutterButton.frame.contains(point) { return }
        hoveredOffset = closestPosition(to: point).map { offset(from: beginningOfDocument, to: $0) }
      } else {
        hoveredOffset = nil
      }
      updateGutter(pointerMoved: true)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func showGutterControl(_ button: UIButton, _ visible: Bool) {
      if !visible { button.layer.removeAnimation(forKey: GutterMotion.key) }
      button.isUserInteractionEnabled = visible
      let alpha: CGFloat = visible ? 1 : 0
      guard button.alpha != alpha else { return }
      if UIAccessibility.isReduceMotionEnabled {
        button.alpha = alpha
      } else {
        UIView.animate(withDuration: 0.1, delay: 0,
          options: [.beginFromCurrentState, .allowUserInteraction]) { button.alpha = alpha }
      }
    }

    @objc private func insertFromGutter() {
      guard moveOffset == nil, markedTextRange == nil, let session = delegate as? WritingSession else { return }
      session.perform(.insert)
    }

    private var gutterViewport = CGRect.null
    private func updateGutter(pointerMoved: Bool = false) {
      if gutterViewport != bounds {
        gutterViewport = bounds
        gutterButton.layer.removeAnimation(forKey: GutterMotion.key)
      }
      let range = selectedRange
      let logicalLength = HaruBlockSentinel.logicalLength(of: textStorage)
      guard isEditable, markedTextRange == nil, (delegate as? WritingSession)?.source == false,
        window?.isKeyWindow == true, textContainerInset.left >= 26, bounds.width >= 28,
        range.location <= logicalLength else {
        moveOffset = nil
        hoveredOffset = nil
        showGutterControl(gutterButton, false)
        return
      }
      guard !draggingBlock else { return }
      let text = textStorage.mutableString
      func nonemptyLine(_ offset: Int) -> Int? {
        guard offset <= logicalLength else { return nil }
        let line = text.lineRange(for: NSRange(location: offset, length: 0))
        let length = min(NSMaxRange(line), logicalLength) - line.location
        guard length > 0, !text.substring(with: NSRange(location: line.location, length: length))
          .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return line.location
      }
      let hover = hoveredOffset.flatMap(nonemptyLine)
      let emptyItem = ListProjection.isEmptyItem(at: range.location, in: textStorage)
      let target = hover ?? (emptyItem ? nil : nonemptyLine(range.location))
      guard hover != nil || (isFirstResponder && range.length == 0),
        let caret = position(from: beginningOfDocument, offset: target ?? range.location) else {
        moveOffset = nil
        showGutterControl(gutterButton, false)
        return
      }
      let frame = CGRect(x: textContainerInset.left - 26, y: caretRect(for: caret).midY - 12,
        width: 24, height: 24)
      let move = target != nil
      let hoverChanged = pointerMoved && hover != nil && moveOffset != nil && moveOffset != target
      moveOffset = target
      let motion = !UIAccessibility.isReduceMotionEnabled && gutterButton.alpha > 0
      if gutterButton.frame != frame || (!move && gutterButton.layer.animation(forKey: GutterMotion.key) != nil) {
        GutterMotion.place(gutterButton.layer, animate: hoverChanged && motion && !isDragging && !isDecelerating) {
          UIView.performWithoutAnimation { self.gutterButton.frame = frame }
        }
      }
      let label = move ? "Move block" : "Insert block"
      if gutterButton.accessibilityLabel != label {
        gutterButton.accessibilityLabel = label
        UIView.transition(with: gutterButton, duration: motion ? 0.12 : 0,
          options: [.transitionCrossDissolve, .beginFromCurrentState, .allowUserInteraction]) {
          self.gutterButton.configuration?.image = UIImage(systemName: move ? "line.3.horizontal" : "plus")
        }
      }
      showGutterControl(gutterButton, true)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if markedTextRange == nil, isEditable, presses.count == 1, let key = presses.first?.key,
        let session = delegate as? WritingSession, !session.source {
        let mods = key.modifierFlags.intersection([.command, .control, .shift, .alternate])
        let base = writingFont ?? .preferredFont(forTextStyle: .body)
        let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
        if key.keyCode == .keyboardReturnOrEnter, mods == .command {
          if session.exitEditingBlock(self, bodyAttributes: bodyAttrs) {
            return
          }
        }
        if key.keyCode == .keyboardReturnOrEnter, mods == .shift {
          if case .replace(let patch) = EditorKeyboard.codeReturnAction(
            in: textStorage,
            selection: selectedRange,
            allowExit: false,
            attributes: {
              session.codeTypingAttributes(
                in: textStorage, at: selectedRange.location, language: $0, base: base)
            },
            bodyAttributes: bodyAttrs
          ) {
            session.applyReplacement(self, patch)
            return
          }
        }
        if key.keyCode == .keyboardTab, mods.isEmpty || mods == .shift {
          let backwards = mods == .shift
          var acceptedSuggestion = false
          if let patch = EditorKeyboard.tab(in: textStorage, selection: selectedRange, backwards: backwards,
            projection: projection, acceptSuggestion: {
              acceptedSuggestion = session.suggestions.handle(.accept)
              return acceptedSuggestion
            }) {
            session.applyReplacement(self, patch)
            return
          }
          if acceptedSuggestion { return }
          if EditorKeyboard.shouldTraverseFocus(in: textStorage, selection: selectedRange, backwards: backwards) {
            super.pressesBegan(presses, with: event)
          }
          return
        }
      }
      if markedTextRange == nil, presses.count == 1, let key = presses.first?.key,
        key.modifierFlags.intersection([.command, .control, .shift, .alternate]).isEmpty,
        let session = delegate as? WritingSession {
        let input: SuggestionKey?
        switch key.keyCode {
        case .keyboardUpArrow: input = .up
        case .keyboardDownArrow: input = .down
        case .keyboardEscape: input = .cancel
        case .keyboardReturnOrEnter: input = .accept
        default: input = nil
        }
        if let input, session.suggestions.handle(input) { return }
        if !session.source, isEditable,
          key.keyCode == .keyboardDownArrow || key.keyCode == .keyboardUpArrow,
          session.handleCodeBoundaryArrow(self, down: key.keyCode == .keyboardDownArrow)
        {
          return
        }
      }
      super.pressesBegan(presses, with: event)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      updateGutter()
      (delegate as? WritingSession)?.suggestions.present(self)
    }
    var attachImages: (([Data]) -> Void)?
    var inlineFile: ((String) -> Data?)?
    var makeAttachment: ((String) -> HaruEmbedAttachment?)?
    var importEmbed: ((HaruClipboardEmbed) -> HaruEmbedAttachment?)?

    let projection = EditorProjection()

    func removeTrailingSentinel() {
      guard HaruBlockSentinel.hasSentinel(in: textStorage) else { return }
      projection.suppressingSentinelChanges = true
      defer { projection.suppressingSentinelChanges = false }
      _ = HaruBlockSentinel.removeIfPresent(in: textStorage, undoManager: undoManager)
    }

    func removeTrailingSentinelIfTouchingEOF(_ range: NSRange) {
      guard HaruBlockSentinel.hasSentinel(in: textStorage) else { return }
      let logicalLen = HaruBlockSentinel.logicalLength(of: textStorage)
      if NSMaxRange(range) >= logicalLen {
        removeTrailingSentinel()
      }
    }

    func reconcileTrailingSentinel(source: Bool) {
      let logicalLen = HaruBlockSentinel.logicalLength(of: textStorage)
      let caretAtEOF = selectedRange.location >= logicalLen
      projection.suppressingSentinelChanges = true
      let changed: Bool
      do {
        defer { projection.suppressingSentinelChanges = false }
        changed = HaruBlockSentinel.reconcile(
          in: textStorage,
          enabled: !source,
          hasMarkedText: markedTextRange != nil,
          typingAttributes: typingAttributes,
          undoManager: undoManager,
          updateAttributes: caretAtEOF
        )
      }
      if changed {
        let clamped = HaruBlockSentinel.clampRange(selectedRange, in: textStorage)
        if clamped != selectedRange { selectedRange = clamped }
      }
    }

    private var changingMarkedText = false

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
      if markedText != nil, markedTextRange == nil, let session = delegate as? WritingSession, !session.applying {
        if !session.source, !ListProjection.permitsNativeEdit(self.selectedRange, in: textStorage) { return }
        session.pendingNativeEdit = nil
        projection.beginComposition(in: textStorage, range: self.selectedRange,
          selection: SelectionBookmark(range: self.selectedRange))
      }
      removeTrailingSentinelIfTouchingEOF(self.selectedRange)
      let nested = changingMarkedText
      changingMarkedText = true
      super.setMarkedText(markedText, selectedRange: selectedRange)
      changingMarkedText = nested
      settleComposition()
    }

    override func insertText(_ text: String) {
      guard projection.session.composition.isComposing else { return super.insertText(text) }
      let nested = changingMarkedText
      changingMarkedText = true
      super.insertText(text)
      changingMarkedText = nested
      settleComposition()
    }

    override func unmarkText() {
      let nested = changingMarkedText
      changingMarkedText = true
      super.unmarkText()
      changingMarkedText = nested
      settleComposition()
    }

    fileprivate func settleComposition() {
      guard !changingMarkedText, projection.session.composition.isComposing,
        let session = delegate as? WritingSession else { return }
      if let marked = markedTextRange {
        projection.updateComposition(in: textStorage, marked: NSRange(
          location: offset(from: beginningOfDocument, to: marked.start),
          length: offset(from: marked.start, to: marked.end)))
        return
      }
      session.endComposition(in: self)
      reconcileTrailingSentinel(source: session.source)
    }

    override func deleteBackward() {
      (delegate as? WritingSession)?.activeNativeDeleteIntent = .deleteBackward
      super.deleteBackward()
      (delegate as? WritingSession)?.activeNativeDeleteIntent = nil
    }

    func currentEmbeds() -> [DocumentEmbed] { projection.embeds(in: textStorage) }

    var describeAttachment: ((String) -> HaruEmbedDescriptor?)?
    func syncEmbeds(_ embeds: [DocumentEmbed]) {
      guard markedTextRange == nil else { return }
      _ = projection.syncAttachments(embeds.map { ($0.offset, $0.id) }, in: textStorage,
        describe: describeAttachment, make: makeAttachment, configure: { [weak self] embed in
          guard let self else { return }
          (delegate as? WritingSession)?.wireResize(embed, in: self)
        })
    }

    func insertEmbed(_ attachment: HaruEmbedAttachment) {
      guard isEditable, markedTextRange == nil, let session = delegate as? WritingSession,
        let patch = EditorReplacement.embed(attachment, in: textStorage, selection: selectedRange,
          attributes: [.font: font ?? .preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label])
      else { return }
      session.applyReplacement(self, patch)
    }
    lazy var tools = WritingAccessory(
      perform: { [weak self] in (self?.delegate as? WritingSession)?.perform($0) },
      done: { [weak self] in self?.resignFirstResponder() })

    @objc private func formatText(_ sender: UIKeyCommand) {
      guard let name = sender.propertyList as? String,
        let action = WritingAction.all.first(where: { $0.id == name }) else { return }
      (delegate as? WritingSession)?.perform(action)
    }
    @objc private func showWritingFindAndReplace() {
      findInteraction?.presentFindNavigator(showingReplace: true)
    }
    override var keyCommands: [UIKeyCommand]? {
      guard markedTextRange == nil else { return super.keyCommands }
      let find = UIKeyCommand(input: "f", modifierFlags: [.command, .alternate], action: #selector(showWritingFindAndReplace))
      find.discoverabilityTitle = "Find and replace"
      let standard = [find] + (super.keyCommands ?? [])
      guard let session = delegate as? WritingSession, !session.source else { return standard }
      let commands = WritingAction.all.filter { !$0.key.isEmpty }.map { action in
        var flags: UIKeyModifierFlags = action.shifted ? [.command, .shift] : .command
        #if TASKS
          if action.key == "k" { flags.insert(.alternate) }
        #endif
        let key = UIKeyCommand(title: action.title, action: #selector(formatText(_:)),
          input: action.key, modifierFlags: flags, propertyList: action.id)
        key.wantsPriorityOverSystemBehavior = true
        return key
      }
      return commands + standard
    }
    var restoreOnce: ((UITextView) -> Void)?
    private let renders = RenderSession()
    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard window != nil else { renders.cancel(); return }
      if let session = delegate as? WritingSession { style(source: session.source) }
      DispatchQueue.main.async { [weak self] in
        guard let self, window != nil else { return }
        restoreOnce?(self)
        restoreOnce = nil
      }
    }
    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
      if action == #selector(paste(_:)), isEditable,
        UIPasteboard.general.hasImages || UIPasteboard.general.types.contains(UTType.svg.identifier) { return true }
      return super.canPerformAction(action, withSender: sender)
    }
    var caretMarkers: Formatting.CaretMarkers?
    fileprivate var writingFont: UIFont?
    func updateMarkers(focused: Bool, force: Bool = false) {
      guard let writingFont, let caretMarkers, markedTextRange == nil else { return }
      caretMarkers.update(
        textStorage, base: writingFont, caret: focused ? selectedRange.location : nil, force: force)
      setNeedsDisplay()
    }
    var visibleStorageRange: NSRange? {
      guard let layout = textLayoutManager, let manager = layout.textContentManager,
        let viewport = layout.textViewportLayoutController.viewportRange else { return nil }
      let start = manager.offset(from: manager.documentRange.location, to: viewport.location)
      let length = manager.offset(from: viewport.location, to: viewport.endLocation)
      guard start >= 0, length > 0, start <= textStorage.length - length else { return nil }
      return NSRange(location: start, length: length)
    }

    override func draw(_ rect: CGRect) {
      super.draw(rect)
      guard let base = writingFont, textStorage.length > 0,
        let layout = textLayoutManager, let manager = layout.textContentManager
      else { return }
      let config = UIImage.SymbolConfiguration(pointSize: base.pointSize * 0.75, weight: .medium)
      let inset = textContainerInset
      let visible = visibleStorageRange ?? NSRange(location: 0, length: textStorage.length)
      Formatting.dividerRects(in: textStorage, visible: visible, layout: layout,
        origin: CGPoint(x: inset.left, y: inset.top), width: bounds.width - inset.left - inset.right) { rect, _ in
        UIColor.separator.setFill()
        UIRectFill(rect)
      }
      textStorage.enumerateAttribute(Formatting.linkIcon, in: visible) { value, range, _ in
        guard let symbol = value as? String,
          let kern = textStorage.attribute(.kern, at: range.location, effectiveRange: nil) as? CGFloat,
          kern > 0,
          let start = manager.location(manager.documentRange.location, offsetBy: range.location),
          let end = manager.location(start, offsetBy: 1),
          let textRange = NSTextRange(location: start, end: end)
        else { return }
        layout.enumerateTextSegments(in: textRange, type: .standard, options: .rangeNotRequired) {
          _, frame, baseline, _ in
          let side = ceil(base.pointSize)
          let x = inset.left + frame.minX
          let y = inset.top + frame.minY + baseline - (base.capHeight + side) / 2
          let iconRect = CGRect(x: x, y: y, width: side, height: side)
          if iconRect.intersects(rect),
            let img = UIImage(systemName: symbol, withConfiguration: config)
          {
            let tint =
              textStorage.attribute(Formatting.linkTint, at: range.location, effectiveRange: nil)
              as? UIColor ?? .link
            let tinted = img.withTintColor(tint, renderingMode: .alwaysOriginal)
            let imgSize = tinted.size
            let scale = min(
              1,
              min(
                iconRect.width / max(imgSize.width, 1),
                iconRect.height / max(imgSize.height, 1)))
            let w = imgSize.width * scale
            let h = imgSize.height * scale
            let drawRect = CGRect(
              x: iconRect.midX - w / 2,
              y: iconRect.midY - h / 2,
              width: w,
              height: h)
            tinted.draw(in: drawRect)
          }
          return false
        }
      }
    }
    func checkIndex(_ gesture: UIGestureRecognizer) -> Int? {
      guard isEditable, markedTextRange == nil, let writingFont else { return nil }
      let point = gesture.location(in: self)
      guard let location = closestPosition(to: point) else { return nil }
      let index = offset(from: beginningOfDocument, to: location)
      let text = textStorage.string as NSString
      let line = text.lineRange(for: NSRange(location: index, length: 0))
      var result: Int?
      textStorage.enumerateAttribute(Formatting.linkIcon, in: line) { icon, range, stop in
        guard icon != nil, textStorage.attribute(Formatting.checkMarker, at: range.location, effectiveRange: nil) != nil,
          let start = position(from: beginningOfDocument, offset: range.location) else { return }
        var hit = caretRect(for: start)
        hit.size.width = ceil(writingFont.pointSize)
        if hit.insetBy(dx: -4, dy: -2).contains(point) {
          result = range.location
          stop.pointee = true
        }
      }
      return result
    }

    func writingObject(_ gesture: UIGestureRecognizer) -> (WritingObject, NSRange)? {
      let point = gesture.location(in: self)
      guard isEditable, markedTextRange == nil, let position = closestPosition(to: point) else { return nil }
      let i = offset(from: beginningOfDocument, to: position)
      for index in [i, i - 1] {
        guard let result = WritingObject.read(textStorage, at: index),
          let start = self.position(from: beginningOfDocument, offset: result.1.location),
          let end = self.position(from: start, offset: result.1.length),
          let range = textRange(from: start, to: end), firstRect(for: range).contains(point) else { continue }
        return result
      }
      return nil
    }

    func editWritingObject(_ object: WritingObject, replacing range: NSRange) {
      guard var presenter = window?.rootViewController else { return }
      while let presented = presenter.presentedViewController { presenter = presented }
      let original = text ?? ""
      let previous = WritingObject.read(textStorage, at: range.location)?.0
      let editor = WritingObjectController(object) { [weak self] part in
        guard let self, self.isEditable, self.markedTextRange == nil,
          self.text.utf8.elementsEqual(original.utf8),
          WritingObject.read(self.textStorage, at: range.location)?.0 == previous else { return }
        (self.delegate as? WritingSession)?.replaceRich(self, range, part)
      }
      let navigation = UINavigationController(rootViewController: editor)
      navigation.modalPresentationStyle = .formSheet
      navigation.preferredContentSize = editor.preferredContentSize
      presenter.present(navigation, animated: true)
    }

    func diagram(_ gesture: UIGestureRecognizer) -> String? {
      let point = gesture.location(in: self)
      guard let location = closestPosition(to: point) else { return nil }
      let i = offset(from:beginningOfDocument,to:location)
      for index in [i,i-1] {
        if let vector = InlineObjects.vector(in:textStorage,at:index),
          let start = position(from:beginningOfDocument,offset:index),
          let end = position(from:start,offset:1), let range = textRange(from:start,to:end),
          firstRect(for:range).contains(point) { return vector }
      }
      return nil
    }

    /// True when a point lands visually below a trailing fenced code, Mermaid, or
    /// LaTeX source block so the visual card boundary and editing boundary agree.
    func pointIsBelowTrailingCodeBlock(_ point: CGPoint) -> Bool {
      guard isEditable, markedTextRange == nil, let session = delegate as? WritingSession,
        !session.source
      else { return false }
      let limit = HaruBlockSentinel.logicalLength(of: textStorage)
      guard limit > 0,
        textStorage.attribute(RichRun.key("fence"), at: limit - 1, effectiveRange: nil) != nil,
        textStorage.attribute(RichRun.key("payload"), at: limit - 1, effectiveRange: nil) == nil
      else { return false }
      var block = NSRange()
      _ = textStorage.attribute(RichRun.key("fence"), at: limit - 1, longestEffectiveRange: &block,
        in: NSRange(location: 0, length: limit))
      guard NSMaxRange(block) == limit,
        let end = position(from: beginningOfDocument, offset: limit) else { return false }
      let endRect = caretRect(for: end)
      return endRect.height > 0 && point.y > endRect.maxY + 4
    }

    /// Exits a trailing code/Mermaid/LaTeX block into ordinary body prose when the
    /// tap lands below its visual card.
    @discardableResult func exitBelowTrailingCodeBlock(at point: CGPoint) -> Bool {
      guard pointIsBelowTrailingCodeBlock(point),
        let session = delegate as? WritingSession else { return false }
      let limit = HaruBlockSentinel.logicalLength(of: textStorage)
      selectedRange = NSRange(location: limit, length: 0)
      let base = writingFont ?? .preferredFont(forTextStyle: .body)
      let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
      return session.exitEditingBlock(self, newParagraph: true, bodyAttributes: bodyAttrs)
    }

    @objc func tapCheck(_ gesture: UITapGestureRecognizer) {
      if exitBelowTrailingCodeBlock(at: gesture.location(in: self)) { return }
      if let (object, range) = writingObject(gesture) {
        editWritingObject(object, replacing: range)
        return
      }
      if let vector = diagram(gesture), var presenter = window?.rootViewController {
        while let presented = presenter.presentedViewController { presenter = presented }
        DiagramViewer.open(vector, from:presenter)
        return
      }
      guard let index = checkIndex(gesture), let session = delegate as? WritingSession,
        !session.source, !session.applying,
        let patch = ListProjection.toggle(at: index, in: textStorage, selection: selectedRange,
          projection: projection) else { return }
      session.applyReplacement(self, patch)
    }

    private var fenced = false
    func style(source: Bool, changed: NSRange? = nil) {
      guard markedTextRange == nil else { return }
      let preferred = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      let scale = max(1, UserDefaults.standard.double(forKey: "HaruEditorScale"))
      let base = preferred.withSize(preferred.pointSize * CGFloat(scale))
      let range = writingFont == base ? changed : nil
      writingFont = base
      Formatting.paint(textStorage, base: base, changed: range, extensions: projection.session.extensions)
      InlineObjects.install(textStorage, session: renders, previews: projection.session.extensions.previews, visible: { [weak self] i in
        guard let self, window != nil, let start = position(from:beginningOfDocument,offset:i),
          let end = position(from:start,offset:1), let range = textRange(from:start,to:end)
        else { return false }
        return firstRect(for:range).intersects(bounds)
      }, dark: traitCollection.userInterfaceStyle == .dark, font: base, width: bounds.width > 32 ? bounds.width : 340,
                            local: inlineFile, scope: range, repaint: { [weak self] in self?.setNeedsDisplay() }) { [weak self] _ in
        self?.setNeedsLayout()
        self?.invalidateIntrinsicContentSize()
      }
    }
    private func writeSelectionToPasteboard() -> Bool {
      guard markedTextRange == nil, selectedRange.length > 0, projection.canExportSelection,
        let resources = EditorPaste.exportResources(in: textStorage, range: selectedRange, describe: describeAttachment)
      else { return false }
      let source = textStorage.attributedSubstring(from: selectedRange)
      let transfer = EditorTransfer(source, codec: projection.session.extensions.export)
      let rich = transfer.visible
      var item: [String: Any] = [
        HaruClipboardTypes.markdownID: Data(transfer.markdown.utf8),
        HaruClipboardTypes.standardMarkdownID: Data(transfer.markdown.utf8),
        UTType.utf8PlainText.identifier: transfer.plain,
        UTType.html.identifier: Data(transfer.html.utf8),
      ]
      item[HaruClipboardTypes.nativeFragmentID] = transfer.native
      if (delegate as? WritingSession)?.source == false {
        item[HaruClipboardTypes.sliceID] = projection.copySlice(in: textStorage, range: selectedRange, authorized: resources)
      }
      if let tsv = transfer.tsv { item[HaruClipboardTypes.tsvID] = Data(tsv.utf8) }
      item[UTType.rtf.identifier] = try? rich.data(
        from: NSRange(location: 0, length: rich.length),
        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
      UIPasteboard.general.items = [item]
      return true
    }
    override func copy(_ sender: Any?) {
      _ = writeSelectionToPasteboard()
    }
    override func cut(_ sender: Any?) {
      guard isEditable, markedTextRange == nil, selectedRange.length > 0 else { return }
      if writeSelectionToPasteboard() {
        if let session = delegate as? WritingSession, !session.source,
          let patch = ListProjection.deletion(in: textStorage, selection: selectedRange, projection: projection) {
          session.applyReplacement(self, patch, origin: .cut, intent: .cut)
          return
        }
        (delegate as? WritingSession)?.activeCutIntent = true
        insertText("")
        (delegate as? WritingSession)?.activeCutIntent = false
      }
    }
    override func paste(_ sender: Any?) {
      guard isEditable, markedTextRange == nil else { return }
      let board = UIPasteboard.general
      let range = selectedRange
      let session = delegate as? WritingSession
      let plain = board.string
      let uri = board.url?.absoluteString
      func string(_ type: String) -> String? {
        board.data(forPasteboardType: type).flatMap { String(data: $0, encoding: .utf8) }
      }
      func markdown() -> String? {
        string(HaruClipboardTypes.markdownID) ?? string(HaruClipboardTypes.standardMarkdownID)
      }
      if let session, !session.source, !session.applying, session.view === self,
        let data = board.data(forPasteboardType: HaruClipboardTypes.sliceID),
        range.length == 0 || HaruClipboardPlanner.safePasteURL(uri ?? plain ?? "") == nil,
        let patch = projection.pasteSlice(data, in: textStorage, range: range, resolve: makeAttachment) {
        session.applyReplacement(self, patch, origin: .paste, intent: .paste)
        return
      }
      let result = EditorPaste.route(
        extensions: projection.session.extensions,
        storage: textStorage, selection: range, rich: session?.source == false,
        plain: plain, uri: uri, markdown: markdown(),
        native: board.data(forPasteboardType: HaruClipboardTypes.nativeFragmentID),
        resolve: { EditorPaste.resolve($0, local: makeAttachment, importEmbed: importEmbed) },
        attachments: {
          guard attachImages != nil, let items = board.types(forItemSet: nil) else { return [] }
          var files: [(Data, String)] = []
          var remaining = HaruClipboardTypes.maxBatchAttachmentBytes
          for (index, types) in items.enumerated() {
            let preferred = types.contains(UTType.svg.identifier) ? UTType.svg.identifier
              : types.first { UTType($0)?.conforms(to: .image) == true }
            guard let type = preferred,
              let data = board.data(forPasteboardType: type, inItemSet: IndexSet(integer: index))?.first,
              data.count <= min(remaining, HaruClipboardTypes.maxAttachmentBytes) else { return [] }
            remaining -= data.count
            files.append((data, "Image"))
          }
          return files
        },
        readText: { selected in
          EditorTransfer.read(plain: plain, uri: uri, selected: selected,
            fragment: board.data(forPasteboardType: HaruClipboardTypes.fragmentID),
            markdown: markdown(), html: board.data(forPasteboardType: UTType.html.identifier),
            tsv: string(HaruClipboardTypes.tsvID)) {
              guard let data = board.data(forPasteboardType: UTType.rtf.identifier) else { return nil }
              return try? NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
                documentAttributes: nil)
            }
        })
      switch result {
      case .rich(let part):
        session?.replaceRich(self, range, part, origin: .paste, intent: .paste, policy: .isolate)
      case .text(let value):
        session?.activePasteIntent = true
        insertText(value)
        session?.activePasteIntent = false
      case .attachments(let files):
        attachImages?(files.map { $0.0 })
      case .handled: break
      case .fallback:
        session?.activePasteIntent = true
        super.paste(sender)
        session?.activePasteIntent = false
      }
    }
  }

  @MainActor final class WritingSession: NSObject, ObservableObject, UITextViewDelegate,
    UIGestureRecognizerDelegate, UIDragInteractionDelegate, UIDropInteractionDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard let view = gestureRecognizer.view as? BodyTextView else { return false }
      return view.writingObject(gestureRecognizer) != nil || view.diagram(gestureRecognizer) != nil
        || view.checkIndex(gestureRecognizer) != nil
        || view.pointIsBelowTrailingCodeBlock(gestureRecognizer.location(in: view))
    }
    weak var view: UITextView? {
      didSet {
        editorHistory.projection = (view as? BodyTextView)?.projection
        editorHistory.replayInView = { [weak self] event, undo in
          guard let self, let view = self.view, view.window != nil else { return nil }
          guard view.isEditable, view.markedTextRange == nil, !self.source else { return false }
          return self.replayHistoryEvent(event, isUndo: undo, in: view)
        }
      }
    }
    private var nativeGutterGuide: UIView?

    @MainActor private final class GutterDragContext {
      weak var sourceView: BodyTextView?
      weak var sourceSession: WritingSession?
      let source: BlockDropResolver.StructuralBlock
      let generation: UInt64

      init(view: BodyTextView, session: WritingSession, source: BlockDropResolver.StructuralBlock) {
        sourceView = view
        sourceSession = session
        self.source = source
        generation = session.transactions.generation
      }

      func isValid(for destination: BodyTextView, session: WritingSession) -> Bool {
        sourceView === destination && sourceSession === session && destination.isEditable
          && destination.window?.isKeyWindow == true && destination.markedTextRange == nil && !session.source
          && session.transactions.generation == generation
      }
    }

    @MainActor func structuralRangeRect(_ range: NSRange, in view: UITextView) -> CGRect? {
      guard let start = view.position(from: view.beginningOfDocument, offset: min(max(0, range.location), (view.text as NSString).length)) else {
        return nil
      }
      let startRect = view.caretRect(for: start)
      guard startRect.height.isFinite, startRect.height > 0, startRect.height < 400 else { return nil }
      let endOffset = min((view.text as NSString).length, NSMaxRange(range))
      guard endOffset != range.location,
        let end = view.position(from: view.beginningOfDocument, offset: endOffset)
      else { return startRect }
      let endRect = view.caretRect(for: end)
      if endRect.height.isFinite, endRect.height > 0, endRect.height < 400,
        endRect.maxY >= startRect.minY - 1
      {
        return startRect.union(endRect)
      }
      return startRect
    }

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
      guard let view = view as? BodyTextView, view.isEditable, !source,
        view.markedTextRange == nil else { return [] }
      let logicalLength = HaruBlockSentinel.logicalLength(of: view.textStorage)
      guard logicalLength > 0,
        let offset = view.moveOffset, offset < logicalLength,
        let block = BlockDropResolver.structuralBlock(
          at: offset,
          in: view.textStorage, logicalLength: logicalLength, isEditable: true,
          projectionIndex: view.projection.session.projection)
      else { return [] }
      let context = GutterDragContext(view: view, session: self, source: block)
      view.draggingBlock = true
      session.localContext = context
      let item = UIDragItem(itemProvider: NSItemProvider())
      item.localObject = context
      return [item]
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionAllowsMoveOperation session: UIDragSession) -> Bool {
      true
    }

    func dragInteraction(_ interaction: UIDragInteraction, session: UIDragSession, didEndWith operation: UIDropOperation) {
      clearNativeGutterGuide()
      (session.localContext as? GutterDragContext)?.sourceView?.draggingBlock = false
      session.localContext = nil
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
      session.localDragSession != nil
        && session.items.contains { $0.localObject is GutterDragContext }
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
      guard let view = view as? BodyTextView,
        let context = session.items.compactMap({ $0.localObject as? GutterDragContext }).first,
        context.isValid(for: view, session: self)
      else { clearNativeGutterGuide(); return UIDropProposal(operation: .cancel) }
      let source = context.source
      let point = session.location(in: view)
      let logicalLength = HaruBlockSentinel.logicalLength(of: view.textStorage)
      let gap = BlockDropResolver.resolveDropGap(
        at: point.y, sourceBlock: source.moveRange, in: view.textStorage,
        logicalLength: logicalLength, visibleRange: view.visibleStorageRange,
        rectForRange: { [weak self, weak view] range in
          guard let self, let view else { return nil }
          return self.structuralRangeRect(range, in: view)
        })
      if let gap {
        let guide = nativeGutterGuide ?? UIView()
        nativeGutterGuide = guide
        guide.backgroundColor = .tintColor
        guide.layer.cornerRadius = 1.5
        guide.isUserInteractionEnabled = false
        if guide.superview == nil { view.addSubview(guide) }
        guide.frame = CGRect(x: view.textContainerInset.left, y: max(2, gap.guideY),
          width: max(24, view.bounds.width - view.textContainerInset.left - view.textContainerInset.right), height: 3)
        guide.isHidden = false
      } else {
        nativeGutterGuide?.isHidden = true
      }
      return UIDropProposal(operation: gap == nil ? .cancel : .move)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidExit session: UIDropSession) {
      clearNativeGutterGuide()
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidEnd session: UIDropSession) {
      clearNativeGutterGuide()
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
      guard let view = view as? BodyTextView,
        let context = session.items.compactMap({ $0.localObject as? GutterDragContext }).first,
        context.isValid(for: view, session: self)
      else { clearNativeGutterGuide(); return }
      let source = context.source
      let point = session.location(in: view)
      let logicalLength = HaruBlockSentinel.logicalLength(of: view.textStorage)
      let gap = BlockDropResolver.resolveDropGap(
        at: point.y, sourceBlock: source.moveRange, in: view.textStorage,
        logicalLength: logicalLength, visibleRange: view.visibleStorageRange,
        rectForRange: { [weak self, weak view] range in
          guard let self, let view else { return nil }
          return self.structuralRangeRect(range, in: view)
        })
      clearNativeGutterGuide()
      if let gap { _ = moveStructuralRange(source.moveRange, to: gap.insertionOffset, in: view) }
    }

    private func clearNativeGutterGuide() {
      nativeGutterGuide?.removeFromSuperview()
      nativeGutterGuide = nil
    }

    /// Commits one structural range move as a single isolated history transaction,
    /// preserving paragraph attributes, embedded objects, and blank lines outside
    /// the moved range.
    @discardableResult
    @MainActor func moveStructuralRange(_ range: NSRange, to destination: Int, in view: UITextView) -> Bool {
      let storage = view.textStorage
      let logicalLength = HaruBlockSentinel.logicalLength(of: storage)
      let base = (view as? BodyTextView)?.writingFont ?? view.font ?? .preferredFont(forTextStyle: .body)
      let newlineAttributes = HaruDocumentTypography.defaultTypingAttributes(base: base)
      guard let patch = BlockDropResolver.planMoveBlock(
        sourceBlock: range,
        to: destination,
        in: storage,
        logicalLength: logicalLength,
        newlineAttributes: newlineAttributes
      ) else { return false }
      applyReplacement(view, patch, origin: .userDrag, intent: .moveBlock, policy: .isolate)
      return true
    }

    /// Bind a menu command to the original session and generation. A different
    /// item may occupy exactly the same range after an edit.
    func structuralMenuMove(_ block: BlockDropResolver.StructuralBlock, direction: Int,
      in view: UITextView) -> @MainActor () -> Bool {
      let generation = transactions.generation
      return { [weak self, weak view] in
        guard let self, let view, self.view === view, self.transactions.generation == generation,
          !self.source, view.isEditable, view.markedTextRange == nil,
          let destination = BlockDropResolver.adjacentMoveDestination(
            for: block, direction: direction, in: view.textStorage,
            logicalLength: HaruBlockSentinel.logicalLength(of: view.textStorage))
        else { return false }
        return self.moveStructuralRange(block.moveRange, to: destination, in: view)
      }
    }

    @discardableResult
    func moveStructuralBlock(at offset: Int, direction: Int, in view: UITextView) -> Bool {
      let logicalLength = HaruBlockSentinel.logicalLength(of: view.textStorage)
      guard offset >= 0, offset < logicalLength,
        let block = BlockDropResolver.structuralBlock(
          at: offset, in: view.textStorage, logicalLength: logicalLength,
          projectionIndex: (view as? BodyTextView)?.projection.session.projection)
      else { return false }
      return structuralMenuMove(block, direction: direction, in: view)()
    }

    @Published var source = false {
      didSet {
        guard let view = view as? BodyTextView else { return }
        suggestions.dismiss()
        restyle()
        view.inputAccessoryView = source ? nil : view.tools
        view.reloadInputViews()
      }
    }
    @Published var address = ""
    @Published var insertingLink = false
    var linkSelection: NSRange?
    var linkBody: String?
    #if NOTES
      var extractSelection: ((NSRange) -> Void)?
    #endif

    func pastePlainText() {
      guard let view, view.isEditable, view.markedTextRange == nil, !applying,
        let plain = UIPasteboard.general.string
      else { return }
      suggestions.dismiss()
      let range = view.selectedRange
      let part: NSAttributedString
      if source {
        part = NSAttributedString(string: plain, attributes: view.typingAttributes)
      } else {
        part = EditorPaste.literal(plain, in: view.textStorage, selection: range)
      }
      replaceRich(view, range, part, origin: .paste, intent: .paste, policy: .isolate)
    }
    func perform(_ action: WritingAction) {
      guard let view, view.markedTextRange == nil, view.isEditable, !source else { return }
      if action.command == "insert" {
        if view.selectedRange.length == 0 { view.insertText("/") }
      } else if action.command == "createTask" {
        suggestions.createTask()
      } else if action.command == "link" {
        linkSelection = view.selectedRange
        linkBody = view.text
        insertingLink = true
      } else {
        if let (range, part) = Formatting.styled(view.textStorage, selection: view.selectedRange, action: action, projection: (view as? BodyTextView)?.projection) {
          replaceRich(view, range, part, select: true, origin: .userToolbar, intent: .formatting, policy: .isolate)
        }
      }
    }
    func insertLink(_ target: String, label: String? = nil) -> Bool {
      guard let view, let linkSelection, linkBody == view.text, view.markedTextRange == nil else { return false }
      view.selectedRange = linkSelection
      replaceRich(view, linkSelection, NSAttributedString(string: label ?? target,
        attributes: [RichRun.key("url"): target]),
        origin: .userToolbar, intent: .formatting, policy: .isolate)
      return true
    }
    fileprivate func replaceRich(
      _ view: UITextView,
      _ range: NSRange,
      _ part: NSAttributedString,
      select: Bool = false,
      origin: EditOrigin = .userKeyboard,
      intent: EditIntent = .structural,
      policy: HistoryPolicy = .isolate
    ) {
      applyReplacement(
        view, EditorReplacement(range, part, select: select),
        origin: origin, intent: intent, policy: policy)
    }

    /// Single authoritative semantic undo/redo history for this editing session,
    /// shared with macOS (`EditorHistory`) instead of relying on UIKit coalescing.
    let editorHistory = EditorHistory()
    fileprivate lazy var undoBridge: EditorUndoManagerBridge = {
      let bridge = EditorUndoManagerBridge()
      bridge.history = editorHistory
      bridge.onUndo = { [weak self] in self?.performSemanticUndo() }
      bridge.onRedo = { [weak self] in self?.performSemanticRedo() }
      return bridge
    }()

    private var transactions = EditorTransactions()

    func wireResize(_ embed: HaruEmbedAttachment, in body: BodyTextView) {
      guard embed.kindRaw == "image" || embed.kindRaw == "video" else { return }
      embed.onReflow = { [weak body, weak embed] in
        guard let body, let embed, let layout = body.textLayoutManager, let manager = layout.textContentManager,
          let offset = body.projection.uniqueOffset(of: embed, in: body.textStorage),
          let start = manager.location(manager.documentRange.location, offsetBy: offset),
          let end = manager.location(start, offsetBy: 1), let range = NSTextRange(location: start, end: end)
        else { return }
        layout.invalidateLayout(for: range)
        body.setNeedsLayout()
      }
      body.projection.wireResize(embed, in: body.textStorage, generation: { [weak self, weak body] in
        guard let self, let body, self.view === body, body.isEditable, body.markedTextRange == nil, !self.source else { return nil }
        return self.transactions.generation
      }) { [weak self, weak body] embed, offset, old, new in
        guard let self, let body, !self.applying else { return false }
        let selection = SelectionBookmark(range: body.selectedRange)
        guard body.projection.publishCommand({
          self.transactions.begin(body.selectedRange, owner: .command, origin: .userDrag, intent: .resizeAttachment, policy: .isolate)
          body.projection.stageResize(embed, at: offset, from: old, to: new)
          embed.displayFraction = new
          self.changed = NSRange(location: offset, length: 1)
          self.textViewDidChange(body)
        }) else { return false }
        self.editorHistory.record(origin: .userDrag, intent: .resizeAttachment, policy: .isolate,
          operation: .resizeAttachment(AttachmentResizeChange(occurrence: body.projection.occurrence(of: embed),
            attachmentID: embed.embedID, kind: embed.kindRaw, mediaKey: embed.mediaKey, offset: offset,
            previousFraction: old, updatedFraction: new)), selectionBefore: selection, selectionAfter: selection)
        return true
      }
    }

    private var pendingImage: HaruPasteContext?
    private var loadingImage: Progress?
    private var loadedImages: [Data] = []
    private var imageProviders: [NSItemProvider] = []

    func cancelImages() {
      pendingImage = nil
      loadingImage?.cancel()
      loadingImage = nil
      imageProviders.removeAll()
      loadedImages.removeAll()
    }

    func beginImage(for record: UUID) -> HaruPasteContext? {
      cancelImages()
      guard let view = view as? BodyTextView, view.projection.recordID == record,
        view.isEditable, view.markedTextRange == nil, !source, !applying else { return nil }
      pendingImage = HaruPasteContext(projection: view.projection, generation: transactions.generation,
        selection: view.selectedRange)
      return pendingImage
    }

    func finishImage(_ target: HaruPasteContext) -> Bool {
      guard let view = view as? BodyTextView else { return false }
      return target.consume(&pendingImage, projection: view.projection, generation: transactions.generation,
        selection: view.selectedRange, editable: view.isEditable && view.markedTextRange == nil && !source && !applying)
    }

    // Load one representation at a time to bound memory and retain source order.
    func loadImages(_ providers: [NSItemProvider], target: HaruPasteContext,
      complete: @MainActor @Sendable @escaping ([Data]) -> Void) {
      guard !providers.isEmpty, pendingImage == target else { return }
      imageProviders = providers
      loadNextImage(target: target, complete: complete)
    }

    private func loadNextImage(target: HaruPasteContext,
      complete: @MainActor @Sendable @escaping ([Data]) -> Void) {
      let index = loadedImages.count
      loadingImage = imageProviders[index].loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) {
        [weak self] bytes, _ in
        Task { @MainActor in
          guard let self, self.pendingImage == target, self.loadedImages.count == index else { return }
          guard let bytes, !bytes.isEmpty, bytes.count <= HaruClipboardTypes.maxAttachmentBytes,
            self.loadedImages.reduce(bytes.count, { $0 + $1.count }) <= HaruClipboardTypes.maxBatchAttachmentBytes
          else { self.cancelImages(); return }
          self.loadedImages.append(bytes)
          if self.loadedImages.count < self.imageProviders.count {
            self.loadNextImage(target: target, complete: complete)
          } else {
            let images = self.loadedImages
            self.loadedImages.removeAll()
            self.imageProviders.removeAll()
            self.loadingImage = nil
            if self.finishImage(target) { complete(images) }
          }
        }
      }
    }

    func insertImages(_ attachments: [HaruEmbedAttachment], into view: BodyTextView) -> Bool {
      guard let patch = EditorReplacement.embeds(attachments, in: view.textStorage, selection: view.selectedRange,
        attributes: [.font: view.font ?? .preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label])
      else { return false }
      let generation = transactions.generation
      applyReplacement(view, patch, origin: .paste, intent: .paste)
      return generation != transactions.generation
    }

    private var replay: EditorTransactions.Replay? { transactions.replay }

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
    var activeNativeDeleteIntent: EditIntent?
    var activePasteIntent = false
    var activeCutIntent = false
    private var lastEditSelectionAfter: NSRange?
    private var lastKnownSelection: NSRange?
    private var replaySpan: NSRange?

    func replayChanged() { transactions.replayChanged() }

    func resetHistory(_ view: UITextView) {
      cancelImages()
      editorHistory.reset()
      transactions.reset()
      pendingNativeEdit = nil
      changed = nil
    }

    fileprivate func exitEditingBlock(
      _ view: UITextView,
      newParagraph: Bool = true,
      overrideSource: String? = nil,
      resolvedBlock: NSRange? = nil,
      resolvedLanguage: String? = nil,
      bodyAttributes: [NSAttributedString.Key: Any]
    ) -> Bool {
      let storage = view.textStorage
      let limit = HaruBlockSentinel.logicalLength(of: storage)
      guard limit > 0 else { return false }
      let ns = storage.mutableString

      func performExit(block: NSRange, value: String) -> Bool {
        if value == "mermaid-source" || value == "latex-source" {
          var source = overrideSource ?? ns.substring(with: block)
          if overrideSource == nil, source.hasSuffix("\n") { source.removeLast() }
          if !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let object = WritingObject.new(value == "mermaid-source" ? "mermaid" : "latex")
          {
            let result = object.replacement(source: source, day: Date())
            applyReplacement(view, EditorKeyboard.exitBlock(
              in: storage, block: block, rendering: result,
              newParagraph: newParagraph, bodyAttributes: bodyAttributes))
            view.typingAttributes = bodyAttributes
            return true
          }
          if !newParagraph { return true }
        }
        let patch = EditorKeyboard.exitBlock(
          in: storage, block: block, newParagraph: newParagraph, bodyAttributes: bodyAttributes)
        if patch.content.length == 0 { view.selectedRange = patch.selection }
        else { applyReplacement(view, patch) }
        view.typingAttributes = bodyAttributes
        return true
      }

      if let block = resolvedBlock, let language = resolvedLanguage,
        block.location >= 0, NSMaxRange(block) <= limit
      {
        return performExit(block: block, value: language)
      }

      let caret = min(view.selectedRange.location, limit)
      let probe = caret == limit
        ? limit - 1
        : ns.lineRange(for: NSRange(location: caret, length: 0)).location
      guard probe < limit else { return false }
      for kind in ["fence", "quote"] {
        guard let value = storage.attribute(RichRun.key(kind), at: probe, effectiveRange: nil) as? String,
          let block = BlockDropResolver.cardRange(at: probe, in: storage, logicalLength: limit),
          storage.attribute(RichRun.key("payload"), at: probe, effectiveRange: nil) == nil
        else { continue }
        return performExit(block: block, value: value)
      }
      return false
    }

    fileprivate func handleCodeBoundaryArrow(_ view: UITextView, down: Bool) -> Bool {
      guard view.selectedRange.length == 0 else { return false }
      let storage = view.textStorage
      let limit = HaruBlockSentinel.logicalLength(of: storage)
      guard limit > 0,
        case .code(let language) = RichDocument.insertionContext(in: storage, at: view.selectedRange.location)
      else { return false }
      let probe = view.selectedRange.location < limit ? view.selectedRange.location : limit - 1
      guard let block = BlockDropResolver.cardRange(at: probe, in: storage, logicalLength: limit),
        storage.attribute(RichRun.key("payload"), at: probe, effectiveRange: nil) == nil
      else { return false }
      let base = (view as? BodyTextView)?.writingFont ?? .preferredFont(forTextStyle: .body)
      let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
      let ns = storage.mutableString
      func caretRect(at offset: Int) -> CGRect? {
        guard offset >= 0, offset <= limit,
          let pos = view.position(from: view.beginningOfDocument, offset: offset) else { return nil }
        return view.caretRect(for: pos)
      }
      if down {
        let blockEnd = NSMaxRange(block)
        let endsWithNL = blockEnd > block.location && ns.character(at: blockEnd - 1) == 10
        let isOnFinalVisualLine: Bool
        if view.selectedRange.location >= blockEnd {
          isOnFinalVisualLine = true
        } else {
          // Mid-document blocks end at their final content line; EOF blocks with a
          // trailing newline own the extra empty line after it.
          let endAnchor = (blockEnd < limit && endsWithNL)
            ? max(block.location, blockEnd - 1)
            : blockEnd
          if let selRect = caretRect(at: view.selectedRange.location),
            let endRect = caretRect(at: min(endAnchor, limit))
              ?? caretRect(at: max(block.location, blockEnd - 1))
          {
            isOnFinalVisualLine = selRect.maxY >= endRect.maxY - 1.5
          } else {
            let lastLine = ns.lineRange(for: NSRange(location: max(block.location, blockEnd - 1), length: 0))
            isOnFinalVisualLine = view.selectedRange.location >= lastLine.location
          }
        }
        guard isOnFinalVisualLine else { return false }
        if blockEnd < limit {
          if language == "mermaid-source" || language == "latex-source" {
            return exitEditingBlock(view, newParagraph: false, bodyAttributes: bodyAttrs)
          }
          let nextOffset = endsWithNL ? blockEnd : (ns.character(at: blockEnd) == 10 ? min(limit, blockEnd + 1) : blockEnd)
          view.selectedRange = NSRange(location: nextOffset, length: 0)
          sanitizeTypingAttributes(in: view)
          return true
        }
        return exitEditingBlock(view, newParagraph: true, bodyAttributes: bodyAttrs)
      } else {
        let isOnFirstVisualLine: Bool
        if view.selectedRange.location == block.location {
          isOnFirstVisualLine = true
        } else if let selRect = caretRect(at: view.selectedRange.location),
          let startRect = caretRect(at: block.location)
        {
          isOnFirstVisualLine = abs(selRect.minY - startRect.minY) <= 1.5
        } else {
          let firstLine = ns.lineRange(for: NSRange(location: block.location, length: 0))
          isOnFirstVisualLine = view.selectedRange.location <= NSMaxRange(firstLine)
        }
        guard isOnFirstVisualLine else { return false }
        guard block.location == 0 else { return false }
        applyReplacement(view, EditorReplacement(
          NSRange(location: 0, length: 0),
          NSAttributedString(string: "\n", attributes: bodyAttrs),
          selection: NSRange(location: 0, length: 0)
        ))
        sanitizeTypingAttributes(in: view)
        return true
      }
    }

    fileprivate func applyReplacement(
      _ view: UITextView,
      _ patch: EditorReplacement,
      origin: EditOrigin = .userKeyboard,
      intent: EditIntent = .structural,
      policy: HistoryPolicy = .isolate
    ) {
      guard self.view === view, view.isEditable, !applying, view.markedTextRange == nil else { return }
      if let body = view as? BodyTextView, HaruBlockSentinel.hasSentinel(in: view.textStorage) {
        body.projection.suppressingSentinelChanges = true
        _ = HaruBlockSentinel.removeIfPresent(in: view.textStorage, undoManager: nil)
        body.projection.suppressingSentinelChanges = false
      }
      guard patch.valid(in: view.textStorage) else { return }
      let selectionBefore = SelectionBookmark(range: view.selectedRange)
      let removed = view.textStorage.attributedSubstring(from: patch.range)
      pendingNativeEdit = nil
      if replay == nil {
        transactions.begin(
          view.selectedRange, owner: .command, origin: origin, intent: intent, policy: policy)
      }
      applying = true
      (view as? BodyTextView)?.projection.stageIdentity(patch.identityChange, at: patch.range.location, in: view.textStorage)
      if let body = view as? BodyTextView {
        patch.content.enumerateAttribute(.attachment, in: NSRange(location: 0, length: patch.content.length)) { value, _, _ in
          if let embed = value as? HaruEmbedAttachment { self.wireResize(embed, in: body) }
        }
      }
      view.textStorage.replaceCharacters(in: patch.range, with: patch.content)
      view.selectedRange = patch.selection
      changed = patch.inserted
      applying = false
      if allowsHistoryRecording {
        let after = SelectionBookmark(range: view.selectedRange)
        lastEditSelectionAfter = view.selectedRange
        editorHistory.record(
          origin: origin,
          intent: intent,
          policy: policy,
          operation: .replaceText(TextReplacementOp(
            range: patch.range, removed: removed, inserted: patch.content, identityChange: patch.identityChange)),
          selectionBefore: selectionBefore,
          selectionAfter: after, awaitingPublication: true
        )
      }
      textViewDidChange(view)
    }

    private var allowsHistoryRecording: Bool {
      !editorHistory.isReplaying && replay == nil && (view as? BodyTextView)?.projection.compositionConflicted != true
    }

    // MARK: - Typing attribute hygiene

    /// Derives code typing attributes from the active insertion context so paragraph
    /// geometry, semantic `fence` membership, and block identity stay in sync.
    fileprivate func codeTypingAttributes(
      in storage: NSAttributedString,
      at location: Int,
      language: String,
      base: UIFont
    ) -> [NSAttributedString.Key: Any] {
      let limit = HaruBlockSentinel.logicalLength(of: storage)
      let probe = min(max(0, location), max(0, limit - 1))
      var block = NSRange(location: 0, length: limit)
      if limit > 0 {
        _ = storage.attribute(RichRun.key("fence"), at: probe, longestEffectiveRange: &block,
          in: NSRange(location: 0, length: limit))
      }
      let ns = (storage as? NSMutableAttributedString)?.mutableString ?? (storage.string as NSString)
      var lineCount = 1
      if block.length > 0 {
        var pos = block.location
        while pos < NSMaxRange(block) {
          let line = ns.lineRange(for: NSRange(location: pos, length: 0))
          pos = NSMaxRange(line)
          if pos < NSMaxRange(block) { lineCount += 1 }
        }
      }
      let lineStart = ns.lineRange(for: NSRange(location: probe, length: 0)).location
      let blockId = limit > 0
        ? storage.attribute(RichRun.key("blockId"), at: probe, effectiveRange: nil) as? String
        : nil
      return HaruDocumentTypography.codeTypingAttributes(
        language: language, base: base, lineCount: max(1, lineCount),
        firstLine: lineStart <= block.location, blockId: blockId)
    }

    fileprivate func setTypingAttributesIfNeeded(
      _ desired: [NSAttributedString.Key: Any], in view: UITextView
    ) {
      if NSDictionary(dictionary: view.typingAttributes).isEqual(to: desired) { return }
      view.typingAttributes = desired
    }

    /// Recomputes `typingAttributes` from the current insertion context so block
    /// attributes (`fence`, `quote`, `heading`, table markers, `blockId`,
    /// attachments) never leak into subsequent prose or empty lines.
    fileprivate func sanitizeTypingAttributes(in view: UITextView) {
      guard !applying, !source, view.markedTextRange == nil else { return }
      let storage = view.textStorage
      let base = (view as? BodyTextView)?.writingFont
        ?? view.font ?? .preferredFont(forTextStyle: .body)
      let clean = HaruDocumentTypography.defaultTypingAttributes(base: base)
      let limit = HaruBlockSentinel.logicalLength(of: storage)
      let sel = view.selectedRange
      let loc = min(max(0, sel.location), limit)
      guard limit > 0 else {
        setTypingAttributesIfNeeded(clean, in: view)
        return
      }
      let context = RichDocument.insertionContext(in: storage, at: loc)
      if case .code(let language) = context {
        setTypingAttributesIfNeeded(
          codeTypingAttributes(in: storage, at: loc, language: language, base: base), in: view)
        return
      }
      var next = view.typingAttributes
      let blockKeys: [NSAttributedString.Key] = [
        .attachment, RichRun.key("fence"), RichRun.key("payload"),
        RichRun.key("tableHeader"), RichRun.key("tableRow"), RichRun.key("rule"),
        RichRun.key("blockId"),
      ]
      for key in blockKeys { next.removeValue(forKey: key) }
      func normalizedBodyFont() -> UIFont {
        guard let font = next[.font] as? UIFont else { return base }
        if abs(font.pointSize - base.pointSize) > 0.25
          || font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
        { return base }
        return font
      }
      switch context {
      case .body, .list:
        next.removeValue(forKey: RichRun.key("heading"))
        next.removeValue(forKey: RichRun.key("quote"))
        next[.paragraphStyle] = HaruDocumentTypography.insertionStyle(in: storage, at: loc, context: context, base: base)
        if next[.foregroundColor] == nil { next[.foregroundColor] = clean[.foregroundColor] }
        next[.font] = normalizedBodyFont()
      case .heading(let level):
        next.removeValue(forKey: RichRun.key("quote"))
        next[RichRun.key("heading")] = String(level)
        next[.font] = HaruDocumentTypography.headingFont(level: level, base: base)
        if next[.foregroundColor] == nil { next[.foregroundColor] = clean[.foregroundColor] }
      case .quote:
        next.removeValue(forKey: RichRun.key("heading"))
        let ns = storage.mutableString
        let startsParagraph = loc > 0 && ns.character(at: loc - 1) == 10
        let paragraphStart = startsParagraph
          ? loc
          : ns.lineRange(for: NSRange(location: min(loc, limit - 1), length: 0)).location
        let source = min(paragraphStart, limit - 1)
        if let quoteValue = storage.attribute(RichRun.key("quote"), at: source, effectiveRange: nil) {
          next[RichRun.key("quote")] = quoteValue
        }
        if let style = storage.attribute(.paragraphStyle, at: source, effectiveRange: nil) {
          next[.paragraphStyle] = style
        }
        if let blockId = storage.attribute(RichRun.key("blockId"), at: source, effectiveRange: nil) {
          next[RichRun.key("blockId")] = blockId
        }
        if next[.foregroundColor] == nil { next[.foregroundColor] = clean[.foregroundColor] }
        next[.font] = normalizedBodyFont()
      case .code:
        break
      }
      setTypingAttributesIfNeeded(next, in: view)
    }

    // MARK: - Semantic undo/redo replay

    /// Replays one atomic undo event, restoring exact before-selection and
    /// publishing exactly once.
    @discardableResult
    func performSemanticUndo() -> Bool {
      guard let view, view.isEditable, view.markedTextRange == nil else { return false }
      return editorHistory.performUndo { [weak self] event in
        self?.replayHistoryEvent(event, isUndo: true, in: view) ?? false
      } != nil
    }

    /// Replays one atomic redo event, restoring exact post-edit selection and
    /// publishing exactly once.
    @discardableResult
    func performSemanticRedo() -> Bool {
      guard let view, view.isEditable, view.markedTextRange == nil else { return false }
      return editorHistory.performRedo { [weak self] event in
        self?.replayHistoryEvent(event, isUndo: false, in: view) ?? false
      } != nil
    }

    private func replayHistoryEvent(_ event: HistoryEvent, isUndo: Bool, in view: UITextView) -> Bool {
      guard let body = view as? BodyTextView else { return false }
      guard let steps = ReplayStep.prepare(event, undo: isUndo, in: view.textStorage, projection: body.projection) else { return false }
      let prior = view.selectedRange
      let binding = body.projection.bindingID
      let accepted = body.projection.publishReplay(steps, in: view.textStorage) {
        applyReplay(steps, event: event, isUndo: isUndo, in: body)
      }
      if !accepted, binding == body.projection.bindingID, NSMaxRange(prior) <= view.textStorage.length {
        view.selectedRange = prior
      }
      return accepted
    }

    private func applyReplay(_ steps: [ReplayStep], event: HistoryEvent, isUndo: Bool, in body: BodyTextView) -> Bool {
      let view = body
      replaySpan = nil
      transactions.startSemanticReplay(
        owner: isUndo ? .undo : .redo, selection: view.selectedRange)
      applying = true
      for step in steps { applyHistoryOperation(step, in: body) }
      applying = false
      guard let state = transactions.finishSemanticReplay() else {
        replaySpan = nil
        return false
      }
      changed = replaySpan
      replaySpan = nil
      let target = isUndo ? event.selectionBefore : event.selectionAfter
      let clamped = target.clamped(to: HaruBlockSentinel.logicalLength(of: view.textStorage))
      let restored = clamped.nsRange.flatMap { range in
        NSMaxRange(range) <= view.textStorage.length ? range : nil
      }
      if let restored { view.selectedRange = restored }
      _ = state
      textViewDidChange(view)
      if let restored { revealSelectionIfOutsideViewport(restored, in: view) }
      return true
    }

    private func revealSelectionIfOutsideViewport(_ range: NSRange, in view: UITextView) {
      let length = view.textStorage.length
      let offset = min(max(0, range.location), length)
      guard let pos = view.position(from: view.beginningOfDocument, offset: offset) else { return }
      let rect = view.caretRect(for: pos)
      guard rect.width > 0 || rect.height > 0 else { return }
      if !view.bounds.insetBy(dx: -1, dy: -1).intersects(rect) {
        view.scrollRangeToVisible(range)
      }
    }

    private func applyHistoryOperation(_ step: ReplayStep, in view: BodyTextView) {
      let storage = view.textStorage
      switch step {
      case .replaceText(let targetRange, let replacement, let move):
        view.projection.stageIdentity(move, at: targetRange.location, in: storage)
        view.removeTrailingSentinelIfTouchingEOF(targetRange)
        storage.replaceCharacters(in: targetRange, with: replacement)
        replaySpan = NSRange(location: targetRange.location, length: replacement.length)
        transactions.replayChanged()

      case .setAttributes(let attr, let spans):
        storage.beginEditing()
        storage.removeAttribute(attr.key, range: attr.range)
        for span in spans where NSMaxRange(span.range) <= storage.length {
          if let value = span.value { storage.addAttribute(attr.key, value: value, range: span.range) }
        }
        storage.endEditing()
        view.projection.recordAttributes(in: attr.range)
        replaySpan = attr.range
        transactions.replayChanged()

      case .resize(let embed, let offset, let fraction):
        view.projection.stageResize(embed, at: offset, from: embed.displayFraction, to: fraction)
        embed.displayFraction = min(1, max(0.1, fraction))
        embed.onReflow?()
        view.projection.invalidateEmbeds()
        replaySpan = NSRange(location: offset, length: 1)
        transactions.replayChanged()
      }
    }

    // MARK: - Native change classification

    private func resolveNativeEditStyle(
      view: UITextView, range: NSRange, replacement value: String
    ) -> (origin: EditOrigin, intent: EditIntent, policy: HistoryPolicy) {
      if activePasteIntent {
        activePasteIntent = false
        return (.paste, .paste, .isolate)
      }
      if activeCutIntent {
        activeCutIntent = false
        return (.cut, .cut, .isolate)
      }
      if value.isEmpty, range.length > 0 {
        let removed = view.textStorage.attributedSubstring(from: range).string
        if removed.contains("\n") || range.length > 1 {
          return (.userKeyboard, .structural, .isolate)
        }
        return (.userKeyboard, activeNativeDeleteIntent ?? .deleteBackward, .coalesce)
      }
      if value == "\n" { return (.userKeyboard, .structural, .isolate) }
      // A single typed character can span multiple UTF-16 units.
      if range.length > 0 || !value.dropFirst().isEmpty {
        return (.userKeyboard, .replaceSelection, .isolate)
      }
      return (.userKeyboard, .typing, .coalesce)
    }

    fileprivate func finishCompositionForHandoff(in view: UITextView) {
      guard self.view === view, view.markedTextRange != nil else { return }
      view.unmarkText()
    }

    fileprivate func endComposition(in view: BodyTextView) {
      guard self.view === view else { return }
      view.projection.finishComposition(in: view.textStorage) { operation, selection in
        transactions.begin(operation.range, owner: .native, origin: .userKeyboard, intent: .composition, policy: .isolate)
        if allowsHistoryRecording, !view.projection.compositionConflicted {
          lastEditSelectionAfter = view.selectedRange
          editorHistory.record(origin: .userKeyboard, intent: .composition, policy: .isolate,
            operation: .replaceText(operation), selectionBefore: selection,
            selectionAfter: SelectionBookmark(range: view.selectedRange), awaitingPublication: true)
        }
        changed = operation.insertedRange
        textViewDidChange(view)
      }
    }

    private func commitPendingNativeHistory(in view: UITextView) {
      guard let pending = pendingNativeEdit else { return }
      pendingNativeEdit = nil
      guard allowsHistoryRecording, !applying else { return }
      let storage = view.textStorage
      let insertedLength = max(0, storage.length - (pending.storageLengthBefore - pending.removed.length))
      let location = min(pending.range.location, storage.length)
      let length = min(insertedLength, storage.length - location)
      guard pending.removed.length > 0 || length > 0 else { return }
      let inserted = storage.attributedSubstring(from: NSRange(location: location, length: length))
      let after = view.selectedRange
      lastEditSelectionAfter = after
      editorHistory.record(
        origin: pending.origin,
        intent: pending.intent,
        policy: pending.policy,
        operation: .replaceText(TextReplacementOp(
          range: pending.range, removed: pending.removed, inserted: inserted)),
        selectionBefore: pending.selectionBefore,
        selectionAfter: SelectionBookmark(range: after), awaitingPublication: true
      )
    }

    private var changed: NSRange?
    func restyle(_ range: NSRange? = nil) {
      guard let view = view as? BodyTextView, !applying else { return }
      applying = true
      defer { applying = false }
      view.style(source: source, changed: range)
      view.reconcileTrailingSentinel(source: source)
      if editing && !source { view.tools.update(view) }
    }
    var applying = false
    var onSave: ((EditorProjection.Publication) -> Void)?
    private var legacy: (String, [DocumentEmbed], RichDocument)?
    func document(_ body: String, runs: [RichRun]?, embeds: [DocumentEmbed]) -> RichDocument {
      if let runs { return RichDocument(body: body, runs: runs, embeds: embeds) }
      if let legacy, Writing.sameText(legacy.0, body), legacy.1 == embeds { return legacy.2 }
      let doc = RichDocument(body: body, runs: nil, embeds: embeds)
      legacy = (body, embeds, doc)
      return doc
    }
    @available(iOS 16.0, *)
    func textView(
      _ textView: UITextView,
      editMenuForTextIn range: NSRange,
      suggestedActions: [UIMenuElement]
    ) -> UIMenu? {
      guard !source, textView.isEditable, textView.markedTextRange == nil else {
        return UIMenu(children: suggestedActions)
      }
      var actions = suggestedActions
      if range.length > 0 {
        actions.append(UIAction(
          title: String(localized: "Convert selection to Unicode math"),
          image: UIImage(systemName: "function")
        ) { [weak textView, weak self] _ in
          guard let textView, let self else { return }
          textView.selectedRange = range
          _ = self.edit("notation")
        })
        #if NOTES
          if let extract = extractSelection {
            actions.append(UIAction(
              title: String(localized: "Extract selection into a note"),
              image: UIImage(systemName: "arrow.up.right.square")
            ) { [weak textView] _ in
              if let textView { textView.selectedRange = range }
              extract(range)
            })
          }
        #endif
      }
      let storage = textView.textStorage
      let logicalLength = HaruBlockSentinel.logicalLength(of: storage)
      guard range.location >= 0, range.location < logicalLength,
        let block = BlockDropResolver.structuralBlock(
          at: range.location, in: storage, logicalLength: logicalLength,
          projectionIndex: (textView as? BodyTextView)?.projection.session.projection),
        NSMaxRange(range) <= NSMaxRange(block.moveRange)
      else { return UIMenu(children: actions) }
      for direction in [-1, 1] {
        guard BlockDropResolver.adjacentMoveDestination(
          for: block, direction: direction, in: storage, logicalLength: logicalLength) != nil else { continue }
        let title = direction < 0 ? "Move Block Up" : "Move Block Down"
        let image = UIImage(systemName: direction < 0 ? "arrow.up" : "arrow.down")
        let move = structuralMenuMove(block, direction: direction, in: textView)
        actions.append(UIAction(title: title, image: image) { _ in _ = move() })
      }
      return UIMenu(children: actions)
    }

    func textViewDidChange(_ textView: UITextView) {
      guard !applying else { return }
      if replay != nil {
        transactions.replayChanged()
        return
      }
      if let body = textView as? BodyTextView, !body.projection.session.composition.shouldPublishNativeEdit {
        suggestions.dismiss()
        body.settleComposition()
        return
      }
      guard textView.markedTextRange == nil else {
        pendingNativeEdit = nil
        suggestions.dismiss()
        return
      }
      commitPendingNativeHistory(in: textView)
      let transaction = transactions.commit(
        selection: textView.selectedRange, changed: changed, history: textView.undoManager)
      changed = nil
      if let onSave {
        guard let body = textView as? BodyTextView else { return }
        let snapshot = body.projection.publicationForSave(in: textView.textStorage)
        onSave(snapshot)
      }
      if !source, transaction.owner == .native, let span = transaction.changed,
        Formatting.isOrdinaryBodyProseEdit(span, in: textView.textStorage)
      {
        (textView as? BodyTextView)?.reconcileTrailingSentinel(source: source)
        if editing { (textView as? BodyTextView)?.tools.update(textView) }
      } else {
        restyle(transaction.changed)
      }
      if !source, textView.markedTextRange == nil {
        sanitizeTypingAttributes(in: textView)
      }
      suggestions.changed()
    }
    let suggestions = EditorSuggestions()
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      if let view { suggestions.present(view) }
    }
    @Published var editing = false
    @Published var inserting = false
    @Published var embeddingKind: Kind?
    var embedRange: NSRange?
    var embedInitialQuery = ""
    func textViewDidChangeSelection(_ textView: UITextView) {
      if let body = textView as? BodyTextView, !body.projection.session.composition.shouldReconcileSelection { return }
      var clamped = HaruBlockSentinel.clampRange(textView.selectedRange, in: textView.textStorage)
      if !source, !applying, textView.markedTextRange == nil, pendingNativeEdit == nil {
        clamped = ListProjection.protectedSelection(clamped, previous: lastKnownSelection ?? clamped,
          in: textView.textStorage)
      }
      if clamped != textView.selectedRange {
        textView.selectedRange = clamped
      }
      let selection = textView.selectedRange
      transactions.selectionChanged(to: selection)
      let moved = lastKnownSelection != selection
      lastKnownSelection = selection
      if !applying && allowsHistoryRecording, moved, textView.markedTextRange == nil,
        pendingNativeEdit == nil, selection != lastEditSelectionAfter
      {
        editorHistory.noteSelectionBoundary()
      }
      if !applying, !source, textView.markedTextRange == nil {
        sanitizeTypingAttributes(in: textView)
      }
      if !applying && editing {
        suggestions.validate()
        (textView as? BodyTextView)?.tools.update(textView)
        (textView as? BodyTextView)?.updateMarkers(focused: true)
        textView.setNeedsLayout()
      }
    }
    func textViewDidBeginEditing(_ textView: UITextView) {
      editing = true
      (textView as? BodyTextView)?.tools.update(textView)
      (textView as? BodyTextView)?.updateMarkers(focused: true)
      textView.setNeedsLayout()
    }
    func textViewDidEndEditing(_ textView: UITextView) {
      editing = false
      suggestions.dismiss()
      (textView as? BodyTextView)?.updateMarkers(focused: false)
      textView.setNeedsLayout()
    }
    func textView(
      _ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String
    ) -> Bool {
      guard !applying, replay == nil else { return true }
      if let body = view as? BodyTextView, !body.projection.session.composition.shouldTriggerInputRules { return true }
      if !source, view.isEditable, view.markedTextRange == nil,
        text.isEmpty, range.length > 0, NSMaxRange(range) == view.selectedRange.location,
        let patch = transactions.takeInlineReversal(at: view.selectedRange),
        range == view.textStorage.mutableString.rangeOfComposedCharacterSequence(at: range.location) {
        applyReplacement(view, patch, origin: .inputRule, intent: .inputRule)
        return false
      }
      if !source, view.isEditable, view.markedTextRange == nil,
        text.isEmpty, range.length == 1, range.location == view.selectedRange.location,
        let body = view as? BodyTextView,
        let patch = ListProjection.joinForward(in: view.textStorage, selection: view.selectedRange, projection: body.projection) {
        applyReplacement(view, patch)
        sanitizeTypingAttributes(in: view)
        return false
      }
      if !source, view.markedTextRange == nil,
        !ListProjection.permitsNativeEdit(range, in: view.textStorage) {
        if text.isEmpty, range.length == 1, NSMaxRange(range) == view.selectedRange.location,
          let body = view as? BodyTextView,
          let patch = ListProjection.backspace(in: view.textStorage, selection: view.selectedRange, projection: body.projection) {
          applyReplacement(view, patch)
          sanitizeTypingAttributes(in: view)
        }
        return false
      }
      if !source, view.isEditable, view.markedTextRange == nil,
        text.isEmpty, range.length > 0, range == view.selectedRange, let body = view as? BodyTextView,
        let patch = ListProjection.deletion(in: view.textStorage, selection: range, projection: body.projection) {
        applyReplacement(view, patch)
        sanitizeTypingAttributes(in: view)
        return false
      }
      changed = NSRange(location: range.location, length: text.utf16.count)
      if allowsHistoryRecording, view.markedTextRange == nil,
        range.location != NSNotFound, NSMaxRange(range) <= view.textStorage.length
      {
        (view as? BodyTextView)?.removeTrailingSentinelIfTouchingEOF(range)
        let style = resolveNativeEditStyle(view: view, range: range, replacement: text)
        transactions.begin(
          view.selectedRange, owner: .native,
          origin: style.origin, intent: style.intent, policy: style.policy)
        pendingNativeEdit = PendingNativeEdit(
          range: range,
          removed: view.textStorage.attributedSubstring(from: range),
          selectionBefore: SelectionBookmark(range: view.selectedRange),
          origin: style.origin,
          intent: style.intent,
          policy: style.policy,
          storageLengthBefore: view.textStorage.length
        )
      }
      guard !source, view.markedTextRange == nil,
        view.undoManager?.isUndoing != true, view.undoManager?.isRedoing != true else {
        return true
      }
      if text.isEmpty, range.length > 0,
        range == view.selectedRange || (view.selectedRange.length == 0 && range.length == 1 &&
          (NSMaxRange(range) == view.selectedRange.location || range.location == view.selectedRange.location)),
        let action = EditorKeyboard.deleteBlock(in: view.textStorage, selection: view.selectedRange,
          backwards: NSMaxRange(range) == view.selectedRange.location) {
        changed = nil
        switch action {
        case .select(let block): view.selectedRange = block
        case .remove(let patch): applyReplacement(view, patch)
        }
        return false
      }
      if !source, view.isEditable, view.markedTextRange == nil, text == "\n",
        range == view.selectedRange, range.length == 0, let body = view as? BodyTextView
      {
        let storage = view.textStorage
        let ns = view.text as NSString
        let caret = min(max(0, range.location), ns.length)
        let line = caret >= ns.length ? NSRange(location: ns.length, length: 0)
          : ns.lineRange(for: NSRange(location: caret, length: 0))
        if line.length > 0, let ref = SectionEditing.lineRef(in: storage, line: line) {
          if !ref.id.isEmpty {
            switch SectionEditing.returnOnTitle(in: storage, line: line, ref: ref) {
            case .focus(let target, let targetRef):
              view.selectedRange = target
              view.typingAttributes = SectionEditing.sectionAttributes(
                SectionEditing.clearSectionAttribute(in: view.typingAttributes), ref: targetRef)
              return false
            case .patch(let patch):
              applyReplacement(view,
                EditorReplacement(patch.range, patch.content, selection: patch.selection),
                origin: .userKeyboard, intent: .structural, policy: .isolate)
              if let typing = patch.typing { view.typingAttributes = typing }
              sanitizeTypingAttributes(in: view)
              return false
            }
          } else if ref.depth > 0,
            SectionEditing.isTrailingEmptyBodyLine(in: storage, line: line, ref: ref)
          {
            let copy = storage.attributedSubstring(from: line).mutableCopy() as! NSMutableAttributedString
            let span = NSRange(location: 0, length: copy.length)
            let depth = ref.depth - 1
            if depth == 0 {
              copy.removeAttribute(SectionEditing.attributeKey, range: span)
            } else {
              copy.addAttribute(SectionEditing.attributeKey,
                value: SectionEditing.body(depth: depth).runValue, range: span)
            }
            applyReplacement(view,
              EditorReplacement(line, copy, selection: NSRange(location: line.location, length: 0)),
              origin: .userKeyboard, intent: .structural, policy: .isolate)
            return false
          }
        }
        _ = body
      }
      if text == "\n" && range == view.selectedRange {
        let base = (view as? BodyTextView)?.writingFont ?? .preferredFont(forTextStyle: .body)
        let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
        let routed = EditorCommandRouter.route(
          .return,
          in: view.textStorage,
          selection: range,
          isEditable: view.isEditable,
          hasMarkedText: view.markedTextRange != nil,
          sourceMode: source,
          projection: (view as? BodyTextView)?.projection,
          bodyAttributes: bodyAttrs,
          codeAttributes: {
            codeTypingAttributes(in: view.textStorage, at: range.location, language: $0, base: base)
          },
          acceptSuggestion: { suggestions.handle(.accept) }
        )
        if routed.outcome != .nativeFallback {
          if let action = routed.action {
            switch action {
            case .replace(let patch):
              applyReplacement(view, patch)
              sanitizeTypingAttributes(in: view)
            case .exitSource(let block, let language, let trimmedSource):
              _ = exitEditingBlock(
                view,
                newParagraph: true,
                overrideSource: trimmedSource,
                resolvedBlock: block,
                resolvedLanguage: language,
                bodyAttributes: bodyAttrs
              )
            case .selectBlock(let blockRange):
              view.selectedRange = blockRange
            }
          }
          return false
        }
      }
      if text.isEmpty && range.length == 1 && NSMaxRange(range) == view.selectedRange.location {
        let base = (view as? BodyTextView)?.writingFont ?? .preferredFont(forTextStyle: .body)
        let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
        let routed = EditorCommandRouter.route(
          .backspace,
          in: view.textStorage,
          selection: view.selectedRange,
          isEditable: view.isEditable,
          hasMarkedText: view.markedTextRange != nil,
          sourceMode: source,
          projection: (view as? BodyTextView)?.projection,
          bodyAttributes: bodyAttrs,
          codeAttributes: {
            codeTypingAttributes(in: view.textStorage, at: view.selectedRange.location, language: $0, base: base)
          }
        )
        if routed.outcome != .nativeFallback {
          if let action = routed.action {
            switch action {
            case .replace(let patch):
              applyReplacement(view, patch)
              sanitizeTypingAttributes(in: view)
            case .selectBlock(let blockRange):
              view.selectedRange = blockRange
            case .exitSource:
              break
            }
          }
          return false
        }
      }
      let multiCharacter = text.utf16.count > 1
      let previous = transactions.generation
      if Formatting.input(text, in: view.textStorage, target: range, projection: (view as? BodyTextView)?.projection,
        typingAttributes: view.typingAttributes,
        rememberInlineRule: { self.transactions.rememberInlineRule($0, after: previous) },
        replaceRich: { range, replacement in
          if multiCharacter {
            self.replaceRich(view, range, replacement, origin: .paste, intent: .paste, policy: .isolate)
          } else {
            self.replaceRich(view, range, replacement, origin: .inputRule, intent: .inputRule, policy: .isolate)
          }
        },
        setMark: { view.typingAttributes[$0] = $1 }) { return false }
      if text == "\t" {
        if let patch = EditorKeyboard.tab(in: view.textStorage, selection: range, backwards: false,
          projection: (view as? BodyTextView)?.projection, acceptSuggestion: { range == view.selectedRange && suggestions.handle(.accept) }) {
          applyReplacement(view, patch)
        }
        return false
      }
      suggestions.willEdit(range, replacement: text)
      return true
    }
    @discardableResult func edit(_ command: String, target: String? = nil, label: String? = nil, copied: ((String) -> Void)? = nil)
      -> Bool
    {
      if !source, command == "indent" || command == "outdent" {
        guard let view = view as? BodyTextView, view.isEditable, view.markedTextRange == nil, !applying,
          let patch = EditorKeyboard.tab(in: view.textStorage, selection: view.selectedRange,
            backwards: command == "outdent", projection: view.projection, acceptSuggestion: { false })
        else { return false }
        applyReplacement(view, patch)
        return true
      }
      if !source, ["template","footnote","formula","row","column"].contains(command) {
        guard let view, view.markedTextRange == nil, view.isEditable, !applying,
          let (range, part) = Formatting.insertion(command, label: label, storage: view.textStorage, selection: view.selectedRange) else { return false }
        replaceRich(view, range, part, select: command == "formula")
        return true
      }
      if let block = WritingAction.blocks.first(where: { $0.command == command }) {
        perform(block)
        return true
      }
      guard let view, view.markedTextRange == nil, !applying, onSave != nil
      else { return false }
      var range = view.selectedRange
      if target != nil && label != nil { range.length = 0 }
      guard
        let result = Writing.edit(
          command, text: view.text, selection: range, target: target, label: label)
      else { return false }
      return applyEdit(result, copied: copied)
    }
    @discardableResult func applyEdit(_ result: Writing.Edit, copied: ((String) -> Void)? = nil) -> Bool {
      guard let view, view.isEditable, view.markedTextRange == nil, !applying else { return false }
      suggestions.dismiss()
      let old = view.text ?? ""
      if let change = Writing.commandChange(from: old, to: result.body) {
        let selectionBefore = SelectionBookmark(range: view.selectedRange)
        let removed = view.textStorage.attributedSubstring(from: change.range)
        pendingNativeEdit = nil
        transactions.begin(
          view.selectedRange, owner: .command,
          origin: .userKeyboard, intent: .structural, policy: .isolate)
        applying = true
        view.selectedRange = change.range
        let replacement = change.replacement
        if replacement.isEmpty { view.deleteBackward() } else { view.insertText(replacement) }
        let matched = Writing.sameText((view.text ?? ""), result.body)
        if matched { view.selectedRange = result.selection }
        applying = false
        changed = matched ? NSRange(location: change.range.location, length: replacement.utf16.count) : nil
        if matched, allowsHistoryRecording {
          let insertedRange = NSRange(location: change.range.location, length: replacement.utf16.count)
          let inserted = NSMaxRange(insertedRange) <= view.textStorage.length
            ? view.textStorage.attributedSubstring(from: insertedRange)
            : NSAttributedString(string: replacement)
          lastEditSelectionAfter = view.selectedRange
          editorHistory.record(
            origin: .userKeyboard, intent: .structural, policy: .isolate,
            operation: .replaceText(TextReplacementOp(
              range: change.range, removed: removed, inserted: inserted)),
            selectionBefore: selectionBefore,
            selectionAfter: SelectionBookmark(range: view.selectedRange), awaitingPublication: true)
        }
        if !Writing.sameText((view.text ?? ""), old) { textViewDidChange(view) }
        else { transactions.reset() }
        guard matched else { return false }
      } else {
        view.selectedRange = result.selection
      }
      if let anchor = result.anchor { copied?(anchor) }
      view.scrollRangeToVisible(result.selection)
      return true
    }
    func find(_ query: String, backward: Bool = false, first: Bool = false) {
      guard let view, view.markedTextRange == nil else { return }
      let cursor =
        first ? 0 : (backward ? view.selectedRange.location : NSMaxRange(view.selectedRange))
      guard let match = Writing.occurrence(query, in: view.text, from: cursor, backward: backward)
      else { return }
      view.selectedRange = match
      view.scrollRangeToVisible(match)
    }
    func jump(_ offset: Int) {
      guard let view, offset <= view.text.utf16.count else { return }
      view.selectedRange = NSRange(location: offset, length: 0)
      view.becomeFirstResponder()
      view.scrollRangeToVisible(view.selectedRange)
    }
  }

  final class MobileWriting<Record: Entity>: UIStackView, UIDropInteractionDelegate, PHPickerViewControllerDelegate,
    UIAdaptivePresentationControllerDelegate {
    private let library: Library<Record>
    private let record: UUID
    private var row: Record
    private let session = WritingSession()
    private let presenter = AttachmentPresenter<Record>()
    private let placeholder = UILabel()
    private let matches = UIStackView()
    private let editor = BodyTextView()
    private var minimum: NSLayoutConstraint!
    private var subscriptions = Set<AnyCancellable>()
    private var lastQuery = ""
    private var lastVisit: Int
    private var lastBlock: Library<Record>.BlockVisit?
    private var lastScale: Double
    private weak var panel: UIViewController?
    private var queued = false

    init(library: Library<Record>, row: Record) {
      self.library = library
      record = row.id
      self.row = row
      lastQuery = library.query
      lastVisit = library.visitNumber
      lastBlock = library.blockVisit
      lastScale = UserDefaults.standard.double(forKey: "HaruEditorScale")
      super.init(frame: .zero)
      axis = .vertical
      spacing = 18
      setupEditor()
      setupControls()
      presenter.install(in: self, library: library, rowID: record)
      library.objectWillChange.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
      session.objectWillChange.sink { [weak self] _ in self?.schedule() }.store(in: &subscriptions)
      NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
        .receive(on: DispatchQueue.main).sink { [weak self] _ in
          guard let self else { return }
          let scale = UserDefaults.standard.double(forKey: "HaruEditorScale")
          if scale != lastScale { lastScale = scale; session.restyle() }
        }.store(in: &subscriptions)
      registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (writing: MobileWriting, _) in
        writing.session.restyle()
      }
      refresh()
    }
    required init(coder: NSCoder) { fatalError("Programmatic editor") }

    private func setupEditor() {
      let view = editor
      let text = row.body
      let embeds = row.embeds ?? []
      let record = self.record
      view.projection.bind(to: library, record: record)
      view.isEditable = !row.trashed && !library.isReadOnly(record) && view.projection.supportsEditing
      let tap = UITapGestureRecognizer(target: view, action: #selector(BodyTextView.tapCheck(_:)))
      tap.delegate = session
      view.addGestureRecognizer(tap)
      view.installBlockDragging(session)
      view.caretMarkers = nil
      view.backgroundColor = .clear
      view.attachImages = { [weak self] in self?.attachImages($0) }
      view.describeAttachment = { [weak library, record] id in
        guard let library else { return nil }
        return AttachmentFactory.descriptor(id: id, library: library, rowID: record)
      }
      view.makeAttachment = { [weak library, weak presenter] id in
        guard let library, let presenter else { return nil }
        return AttachmentFactory.makeEmbed(
          id: id, library: library, rowID: record, presenter: presenter)
      }
      view.importEmbed = { [weak library, weak presenter] embed in
        guard let library, let presenter, let data = embed.data, embed.kindRaw != "entity" else { return nil }
        do {
          let name = HaruClipboardPlanner.sanitizeFilename(embed.title)
          let imported = try library.addAttachment(data, named: name, to: record, embedAt: nil)
          return AttachmentFactory.makeEmbed(id: imported.id, library: library, rowID: record,
            presenter: presenter, supplied: imported)
        } catch {
          library.error = error.localizedDescription
          return nil
        }
      }
      view.isFindInteractionEnabled = true
      view.font = .preferredFont(forTextStyle: .body)
      view.adjustsFontForContentSizeCategory = true
      view.accessibilityLabel = "Body"
      let draft = library.pendingEditorDraft(for: record)
      let doc = session.document(draft?.body ?? text, runs: draft?.runs ?? library.item(record)?.richRuns,
        embeds: draft?.embeds ?? embeds)
      view.attributedText = doc.attributed()
      view.projection.onCharacters = { [weak session] _, _ in session?.replayChanged() }
      view.projection.observe(view.textStorage)
      view.syncEmbeds(doc.embeds)
      view.style(source: session.source)
      view.delegate = session
      view.inputAccessoryView = session.source ? nil : view.tools
      view.restoreOnce = { [weak self] in self?.restore($0) }
      session.view = view
      session.onSave = { [weak library, record] in $0.save(to: library, record: record) }
      session.suggestions.storage = view.textStorage
      session.suggestions.textAtCaret = { [weak view, weak session] in
        guard let view, view.isFirstResponder, view.isEditable, view.markedTextRange == nil,
          session?.source == false else { return nil }
        return (view.textStorage.mutableString, view.selectedRange)
      }
      session.suggestions.selection = { [weak view, weak session] in
        guard let view, view.isFirstResponder, view.isEditable, view.markedTextRange == nil,
          session?.source == false else { return nil }
        return (view.text, view.selectedRange)
      }
      session.suggestions.position = { [weak view, weak session] in
        if let view { session?.suggestions.present(view) }
      }
      session.suggestions.apply = { [weak session] result in _ = session?.applyEdit(result) }
      session.suggestions.insertRich = { [weak view, weak session] range, style, insert in
        guard let view, let session else { return }
        if let style {
          if style.command == "wrap" {
            session.replaceRich(view, range, NSAttributedString(string: ""),
              origin: .slashCommand, intent: .slashCommand, policy: .isolate)
            let map: [String: (String, Any)] = [
              "**": ("bold", "1"), "*": ("italic", "1"), "~~": ("strike", "1"),
              "++": ("underline", "1"), "==": ("highlight", "yellow"), "`": ("code", "1"),
            ]
            if let (name, value) = map[style.marker] {
              var next = view.typingAttributes
              next[RichRun.key(name)] = value
              view.typingAttributes = next
            }
            return
          }
          guard let (patch, attributes) = Formatting.slashStyle(style, in: view.textStorage,
            trigger: range, base: view.font ?? .preferredFont(forTextStyle: .body), projection: view.projection) else { return }
          session.applyReplacement(view, patch, origin: .slashCommand, intent: .slashCommand, policy: .isolate)
          if let attributes { view.typingAttributes = attributes }
        } else {
          session.replaceRich(view, range, RichDocument(body: insert, runs: nil, embeds: []).attributed(),
            origin: .slashCommand, intent: .slashCommand, policy: .isolate)
        }
      }
      session.suggestions.insertCommand = { [weak view, weak session] command, range in
        guard let view, let session else { return }
        if command == "collapse", NSMaxRange(range) <= view.textStorage.length {
          let ns = view.text as NSString
          let prefix = range.location > 0 && ns.character(at: range.location - 1) != 10
          let base = range.location > 0
            ? view.textStorage.attributes(at: range.location - 1, effectiveRange: nil)
            : (view.textStorage.length > 0
              ? view.textStorage.attributes(at: 0, effectiveRange: nil) : view.typingAttributes)
          let template = SectionEditing.template(prefix: prefix, attributes: base)
          session.applyReplacement(view, EditorReplacement(range, template.content,
            selection: NSRange(location: range.location + template.selection.location, length: 0)),
            origin: .slashCommand, intent: .slashCommand, policy: .isolate)
          view.typingAttributes = SectionEditing.sectionAttributes(
            SectionEditing.clearSectionAttribute(in: base), ref: template.titleRef)
          return
        }
        if let object = WritingObject.new(command) {
          view.editWritingObject(object, replacing: range)
          return
        }
        guard let patch = Formatting.slashInsertion(command, in: view.textStorage, trigger: range)
        else { return }
        session.applyReplacement(view, patch, origin: .slashCommand, intent: .slashCommand, policy: .isolate)
      }
      session.suggestions.linkRequest = { [weak view, weak session] range in
        guard let view, let session, view.markedTextRange == nil, view.isEditable,
          !session.source, NSMaxRange(range) <= view.textStorage.length else { return }
        view.selectedRange = range
        session.linkSelection = range
        session.linkBody = view.text
        session.insertingLink = true
      }
      session.suggestions.dateMentionRequest = { [weak view, weak session] source, range in
        guard let view, let session, view.markedTextRange == nil, view.isEditable,
          !session.source, NSMaxRange(range) <= view.textStorage.length,
          let part = WritingObject.dateMention(source) else { return }
        session.replaceRich(view, range, part, origin: .slashCommand, intent: .slashCommand,
          policy: .isolate)
      }
      session.suggestions.removeRange = { [weak view, weak session] range in
        if let view { session?.replaceRich(view, range, NSAttributedString(string: "")) }
      }
      session.suggestions.attachFileRequest = { [weak view, weak session] range in
        guard let view, NSMaxRange(range) <= view.textStorage.length else { return }
        // Keep trigger selected so canceling the attachment picker preserves typed text.
        view.selectedRange = range
        session?.inserting = true
      }
      session.suggestions.recordAudioRequest = nil
      session.suggestions.embedRequest = { [weak session] kind, range in
        session?.embedRange = range
        session?.embedInitialQuery = ""
        session?.embeddingKind = kind
      }
      #if NOTES
        session.extractSelection = { [weak self] range in self?.extractSelection(range) }
      #endif
      view.addInteraction(UIDropInteraction(delegate: self))
    }

    override func willMove(toWindow newWindow: UIWindow?) {
      if newWindow == nil, window != nil {
        session.finishCompositionForHandoff(in: editor)
        session.cancelImages()
        session.suggestions.dismiss()
        if editor.markedTextRange == nil {
          library.readingPositions[record] = (editor.text.hashValue, editor.selectedRange, editor.contentOffset)
        }
      }
      super.willMove(toWindow: newWindow)
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil { schedule() }
    }

    private func schedule() {
      guard !queued else { return }
      queued = true
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        queued = false
        refresh()
      }
    }

    #if NOTES
      private func extractSelection(_ range: NSRange) {
        guard let owner = (library as Any) as? Notebook, let note = owner.item(record),
          note.revision > 0, !note.trashed, range.length > 0 else { return }
        owner.extract(note, selection: range)
      }
    #endif

    private func refresh() {
      guard let current = library.item(record) else { return }
      row = current
      updateText(editor)
      let empty = row.body.isEmpty && !session.editing
      placeholder.isHidden = !empty
      minimum.constant = library.kind == .tasks ? (empty ? 64 : 160) : 340
      matches.isHidden = library.query.isEmpty || library.filter.titleOnly
      guard window != nil else { return }
      if lastBlock != library.blockVisit {
        lastBlock = library.blockVisit
        revealBlock(editor)
      }
      if lastVisit != library.visitNumber, editor.markedTextRange == nil {
        lastVisit = library.visitNumber
        if library.restoring == record {
          if library.focusBody != record { editor.resignFirstResponder() }
          restore(editor)
        }
      }
      if lastQuery != library.query {
        lastQuery = library.query
        if !library.restoredSearch && !library.filter.titleOnly { session.find(lastQuery, first: true) }
      }
      presentRequests()
    }

    private func updateText(_ view: UITextView) {
      let text = row.body
      let savedEmbeds = row.embeds ?? []
      guard !session.applying else { return }
      if let body = view as? BodyTextView, view.markedTextRange != nil || body.projection.session.composition.isComposing {
        guard body.projection.recordID != record else {
          body.projection.deferCompositionRefresh()
          return
        }
        (view.delegate as? WritingSession)?.finishCompositionForHandoff(in: view)
        guard view.markedTextRange == nil, !body.projection.session.composition.isComposing else { return }
      }
      let direction: UISemanticContentAttribute = effectiveUserInterfaceLayoutDirection == .rightToLeft
        ? .forceRightToLeft : .forceLeftToRight
      if view.semanticContentAttribute != direction { view.semanticContentAttribute = direction }
      session.suggestions.configure(library, id: record)
      session.onSave = { [weak library, record] in $0.save(to: library, record: record) }
      (view as? BodyTextView)?.inlineFile = { [weak library, record] target in
        guard let library else { return nil }
        return InlineObjects.file(target, library: library, record: record)
      }
      (view as? BodyTextView)?.describeAttachment = { [weak library, record] id in
        guard let library else { return nil }
        return AttachmentFactory.descriptor(id: id, library: library, rowID: record)
      }
      (view as? BodyTextView)?.makeAttachment = { [weak library, weak presenter, record] id in
        guard let library, let presenter else { return nil }
        return AttachmentFactory.makeEmbed(
          id: id, library: library, rowID: record, presenter: presenter)
      }
      guard !session.applying, view.markedTextRange == nil else { return }
      guard let bodyView = view as? BodyTextView else { return }
      let draft = library.pendingEditorDraft(for: record)
      let doc: RichDocument
      if let current = bodyView.projection.conflictRefresh, current.record == record {
        doc = session.document(current.body, runs: current.runs, embeds: current.embeds)
      } else {
        doc = session.document(draft?.body ?? text, runs: draft?.runs ?? library.item(record)?.richRuns,
          embeds: draft?.embeds ?? savedEmbeds)
      }
      let embeds = doc.embeds
      if bodyView.projection.recordID != record { session.cancelImages() }
      bodyView.attachImages = { [weak self] in self?.attachImages($0) }
      bodyView.projection.bind(to: library, record: record)
      bodyView.isEditable = !row.trashed && !library.isReadOnly(record) && bodyView.projection.supportsEditing
      defer { if !embeds.isEmpty { bodyView.projection.bindOccurrences(in: view.textStorage) } }
      let refresh = bodyView.projection.conflictRefresh
      let offset = view.contentOffset
      let installed = bodyView.projection.install(doc, in: view.textStorage, selection: view.selectedRange, prepare: {
        session.suggestions.dismiss()
        session.applying = true
        session.editorHistory.projectHistory(
          from: HaruBlockSentinel.logicalString(of: view.textStorage), to: doc.body)
        session.resetHistory(view)
      }, restore: { range in
        bodyView.syncEmbeds(embeds)
        bodyView.style(source: session.source)
        view.selectedRange = range
        view.setContentOffset(offset, animated: false)
        session.applying = false
      })
      if let refresh { bodyView.projection.didInstallConflictRefresh(refresh) }
      if !installed && (bodyView.currentEmbeds() != embeds || bodyView.projection.needsAttachmentRefresh(
        embeds.map { ($0.offset, $0.id) }, in: view.textStorage, describe: bodyView.describeAttachment)) {
        bodyView.syncEmbeds(embeds)
      }
    }

    private func attachImages(_ images: [Data]) {
      guard let view = session.view as? BodyTextView, view.projection.recordID == row.id,
        view.isEditable, view.markedTextRange == nil, view.projection.supportsEditing,
        library.item(row.id)?.trashed == false else { return }
      do {
        let files = try images.map { data -> (Data, String) in
          guard data.count <= HaruClipboardTypes.maxAttachmentBytes else { throw CocoaError(.fileReadTooLarge) }
          if ImageTransform.isSVG(data), let size = ImageTransform.svgSize(data),
            size.width * size.height <= CGFloat(HaruClipboardTypes.maxImagePixels) {
            return (data, "Image.svg")
          }
          guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(source), let uti = UTType(type as String), uti.conforms(to: .image),
            let ext = uti.preferredFilenameExtension,
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
            let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0,
            width <= HaruClipboardTypes.maxImagePixels / height
          else { throw CocoaError(.fileReadCorruptFile) }
          return (data, "Photo." + ext)
        }
        _ = try library.withPendingAttachments(files, for: row.id) { records in
          session.insertImages(records.map { record in
            AttachmentFactory.makeEmbed(id: record.id, library: library, rowID: row.id,
              presenter: presenter, supplied: record)
          }, into: view)
        }
      } catch { library.error = error.localizedDescription }
    }
    private func attach(_ bytes: Data, _ name: String) {
      do {
        guard bytes.count <= 32 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        let record = try library.addAttachment(bytes, named: name, to: row.id, embedAt: nil)
        let embed = AttachmentFactory.makeEmbed(
          id: record.id, library: library, rowID: row.id, presenter: presenter)
        (session.view as? BodyTextView)?.insertEmbed(embed)
      } catch { library.error = error.localizedDescription }
    }
    private func revealBlock(_ view: UITextView) {
      guard view.markedTextRange == nil,
        let range = library.requestedBlock(row.id, in: view.text) else { return }
      session.jump(range.location)
      view.selectedRange = range
      view.scrollRangeToVisible(range)
    }

    private func restore(_ view: UITextView) {
        guard view.window != nil, view.markedTextRange == nil else { return }
        library.readPosition[row.id] = { [weak view] in
          guard let view, view.markedTextRange == nil else { return nil }
          return (
            (view.text.hashValue, view.selectedRange, view.contentOffset), view.isFirstResponder
          )
        }
        if library.blockVisit?.record == row.id { revealBlock(view); return }
        let traveling = library.restoring == row.id
        if traveling { library.restoring = nil }
        if library.focusBody == row.id {
          view.becomeFirstResponder()
          library.focusBody = nil
        }
        if !traveling && !library.query.isEmpty && !library.filter.titleOnly {
          session.find(library.query, first: true)
        } else if let saved = library.readingPositions[row.id], saved.hash == view.text.hashValue {
          view.selectedRange = saved.selection
          view.layoutIfNeeded()
          view.setContentOffset(saved.scroll, animated: false)
        }

    }

    private func submenu(_ title: String, symbol: String? = nil, children: [UIMenuElement]) -> UIMenu {
      UIMenu(title: title, image: symbol.flatMap { UIImage(systemName: $0) }, children: children)
    }
    private func writingActions() -> [UIMenuElement] {
      let session = self.session
      let library = self.library
      let row = library.item(self.row.id) ?? self.row
      let selection = session.view?.selectedRange ?? NSRange(location: 0, length: 0)
      let body = session.view?.text ?? row.body
      let hasSelection = selection.length > 0 && selection.location >= 0
        && NSMaxRange(selection) <= ((session.view?.text ?? body) as NSString).length
      func command(_ title: String, _ symbol: String?, enabled: Bool = true,
        _ perform: @escaping () -> Void) -> UIAction {
        let action = UIAction(title: title, image: symbol.flatMap { UIImage(systemName: $0) }) { _ in
          perform()
        }
        if !enabled { action.attributes.insert(.disabled) }
        return action
      }
      func action(_ item: WritingAction) -> UIAction {
        command(item.title, item.symbol) { session.perform(item) }
      }
      var groups = [UIMenuElement]()
      if !session.source {
        groups.append(submenu(String(localized: "Text styles"), symbol: "textformat",
          children: WritingAction.inline.map(action)))
        groups.append(submenu(String(localized: "Highlight color"), symbol: "highlighter",
          children: WritingAction.colors.map(action)))
        var paragraphs = (WritingAction.paragraphs + WritingAction.lists).map(action)
        paragraphs.append(command(String(localized: "Indent"), "increase.indent") {
          _ = session.edit("indent")
        })
        paragraphs.append(command(String(localized: "Outdent"), "decrease.indent") {
          _ = session.edit("outdent")
        })
        groups.append(submenu(String(localized: "Paragraph"), symbol: "paragraph", children: paragraphs))
      }
      var insert: [UIMenuElement] = [
        command(String(localized: "Copy paragraph link"), "link") {
          guard row.revision > 0, !row.trashed,
            session.edit("linkBlock", label: UUID().uuidString.replacingOccurrences(of: "-", with: ""),
              copied: { UIPasteboard.general.string = row.referenceText + "#" + $0 })
          else {
            library.error = String(localized: "Place the caret in one saved text paragraph and finish composing.")
            return
          }
        },
      ]
      insert += WritingAction.blocks.map(action)
      insert.append(command(String(localized: "Add row"), "plus.rectangle.on.rectangle") {
        _ = session.edit("row")
      })
      insert.append(command(String(localized: "Add column"), "plus.rectangle.split.3x1") {
        _ = session.edit("column")
      })
      insert.append(command(String(localized: "Insert footnote"), "text.append") {
        _ = session.edit("footnote")
      })
      insert.append(command(String(localized: "Insert display equation"), "function") {
        _ = session.edit("formula")
      })
      var templates = library.catalog.groups(.template).map { item in
        command(item.name, "doc.on.doc") { _ = session.edit("template", label: item.body) }
      }
      templates.append(command(String(localized: "Manage templates…"), "gearshape") {
        library.managing = .template
      })
      insert.append(submenu(String(localized: "Templates"), symbol: "doc.on.doc", children: templates))
      groups.append(submenu(String(localized: "Insert"), symbol: "plus", children: insert))
      var editor: [UIMenuElement] = [
        command(String(localized: "Convert selection to Unicode math"), "function",
          enabled: hasSelection && !session.source) {
            _ = session.edit("notation")
          },
        command(String(localized: "Embed note…"), "doc.text", enabled: !session.source) {
          let text = (session.view?.text ?? "") as NSString
          let selected = selection.length > 0 && NSMaxRange(selection) <= text.length
            ? text.substring(with: selection).trimmingCharacters(in: .whitespacesAndNewlines) : ""
          session.embedRange = selection
          session.embedInitialQuery = String(selected.prefix(180))
          session.embeddingKind = .notes
        },
      ]
      #if NOTES
        let canExtract = hasSelection && !session.source
          && row.revision > 0 && !row.trashed && (library as Any) is Notebook
        editor.append(command(String(localized: "Extract selection into a note"),
          "arrow.up.right.square", enabled: canExtract) {
            session.extractSelection?(selection)
          })
      #endif
      editor.append(command(String(localized: "Toggle Markdown source"),
        "chevron.left.forwardslash.chevron.right") {
          session.source.toggle()
        })
      editor.append(command(String(localized: "Paste plain text"), "doc.on.clipboard",
        enabled: UIPasteboard.general.string != nil) {
          session.pastePlainText()
        })
      groups.append(submenu(String(localized: "Editor"), symbol: "doc.text", children: editor))
      if body.contains("#") {
        let outline = Storage.outline(body).map { heading in
          command(String(repeating: "  ", count: max(0, heading.level - 1)) + heading.title,
            heading.level == 1 ? "textformat.size" : "textformat") {
              session.jump(heading.offset)
            }
        }
        if !outline.isEmpty { groups.append(submenu(String(localized: "Outline"),
          symbol: "list.bullet.indent", children: outline)) }
      }
      groups.append(command(String(localized: "Find and replace"), "magnifyingglass") {
        session.view?.findInteraction?.presentFindNavigator(showingReplace: true)
      })
      return groups
    }

    private func setupControls() {
      let shelf = AttachmentShelf(library: library, row: row) { [weak self] attachment in
        guard let self else { return }
        editor.insertEmbed(AttachmentFactory.makeEmbed(id: attachment.id, library: library, rowID: record, presenter: presenter))
      }
      addArrangedSubview(shelf)
      func button(_ label: String, _ icon: String, _ action: (() -> Void)? = nil) -> UIButton {
        let control = UIButton(type: .system)
        control.accessibilityLabel = label
        control.setImage(UIImage(systemName: icon), for: .normal)
        control.widthAnchor.constraint(equalToConstant: 44).isActive = true
        control.heightAnchor.constraint(equalToConstant: 44).isActive = true
        if let action { control.addAction(UIAction { _ in action() }, for: .touchUpInside) }
        return control
      }
      matches.addArrangedSubview(button(String(localized: "Previous match"), "chevron.up") { [weak self] in self?.find(true) })
      matches.addArrangedSubview(button(String(localized: "Next match"), "chevron.down") { [weak self] in self?.find(false) })
      matches.addArrangedSubview(UIView())
      addArrangedSubview(matches)
      addArrangedSubview(editor)
      minimum = editor.heightAnchor.constraint(greaterThanOrEqualToConstant: 64)
      minimum.isActive = true
      let preferred = editor.heightAnchor.constraint(equalToConstant: 0)
      preferred.priority = .defaultLow
      preferred.isActive = true
      placeholder.font = .preferredFont(forTextStyle: .body)
      placeholder.adjustsFontForContentSizeCategory = true
      placeholder.text = library.kind == .tasks ? String(localized: "Add details…") : String(localized: "Start writing…")
      placeholder.textColor = .secondaryLabel
      placeholder.isAccessibilityElement = false
      placeholder.translatesAutoresizingMaskIntoConstraints = false
      addSubview(placeholder)
      NSLayoutConstraint.activate([
        placeholder.leadingAnchor.constraint(equalTo: editor.leadingAnchor, constant: 5),
        placeholder.topAnchor.constraint(equalTo: editor.topAnchor, constant: 8),
        placeholder.trailingAnchor.constraint(lessThanOrEqualTo: editor.trailingAnchor)
      ])
      let tools = button(String(localized: "Writing tools"), "ellipsis.circle")
      tools.showsMenuAsPrimaryAction = true
      tools.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.writingActions() ?? []) }])
      let attachments = button(String(localized: "Attachments and history"), "paperclip") { [weak self] in self?.session.inserting = true }
      let link = button(String(localized: "Embed item"), "plus.square.on.square") { [weak self] in
        guard let self else { return }
        let range = editor.selectedRange
        let text = (editor.text ?? "") as NSString
        let selection = range.length > 0 && NSMaxRange(range) <= text.length
          ? text.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        session.embedRange = range
        session.embedInitialQuery = String(selection.prefix(180))
        session.embeddingKind = .tasks
      }
      let line = UIStackView(arrangedSubviews: [tools, attachments, link, UIView()])
      line.spacing = 20
      line.tintColor = .secondaryLabel
      addArrangedSubview(line)
    }
    private func find(_ previous: Bool) { session.find(library.query, backward: previous) }
    override var keyCommands: [UIKeyCommand]? {
      guard !matches.isHidden else { return nil }
      return [UIKeyCommand(input: "g", modifierFlags: .command, action: #selector(match(_:))),
              UIKeyCommand(input: "g", modifierFlags: [.command, .shift], action: #selector(match(_:)))]
    }
    @objc private func match(_ command: UIKeyCommand) { find(command.modifierFlags.contains(.shift)) }

    private func presentRequests() {
      guard panel == nil, let root = window?.rootViewController else { return }
      var owner = root
      while let next = owner.presentedViewController { owner = next }
      guard isDescendant(of: owner.view), !owner.isBeingDismissed else { return }
      let page: UIViewController
      if session.inserting {
        page = attachmentPage()
      } else if let kind = session.embeddingKind {
        page = EntityEmbedPicker(source: row.ref, initialKind: kind, initialQuery: session.embedInitialQuery,
          onEmbed: { [weak self] ref in
            guard let self else { return }
            let target = session.embedRange
            closePanel()
            if let target, NSMaxRange(target) <= (editor.text ?? "").utf16.count { editor.selectedRange = target }
            editor.insertEmbed(AttachmentFactory.makeEmbed(id: ref.embedID, library: library, rowID: record, presenter: presenter))
          }, onCancel: { [weak self] in self?.closePanel() })
        page.title = String(localized: "Embed item")
      } else if session.insertingLink {
        page = LinkPickerView(targets: library.linkTargets(excluding: record), placeholder: library.kind.linkPlaceholder,
          onInsert: { [weak self] target, label in
            guard let self else { return }
            if !session.insertLink(target, label: label) { library.error = "Check the link address and selection, then try again." }
            closePanel()
          }, onCancel: { [weak self] in self?.closePanel() })
        page.title = String(localized: "Insert link")
        page.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.closePanel() })
      } else { return }
      page.navigationItem.largeTitleDisplayMode = .never
      let navigation = UINavigationController(rootViewController: page)
      navigation.sheetPresentationController?.detents = [.medium(), .large()]
      navigation.presentationController?.delegate = self
      panel = navigation
      owner.present(navigation, animated: true)
    }

    private func closePanel() {
      let link = session.insertingLink
      session.inserting = false
      session.embeddingKind = nil
      session.embedRange = nil
      session.embedInitialQuery = ""
      session.insertingLink = false
      session.address = ""
      session.linkBody = nil
      let restore = { [weak self] in if link { self?.editor.becomeFirstResponder() } }
      if let panel, panel.presentingViewController != nil { panel.dismiss(animated: true, completion: restore) }
      else { restore() }
      panel = nil
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { closePanel() }

    private func attachmentPage() -> UIViewController {
      let page = UIViewController()
      page.title = String(localized: "Attachments & history")
      page.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.closePanel() })
      let scroll = UIScrollView()
      scroll.backgroundColor = HaruColors.surfaceBase
      page.view = scroll
      let stack = UIStackView()
      stack.axis = .vertical
      stack.spacing = 14
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
        stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
        stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
        stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
        stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
      ])
      let photo = UIButton(configuration: .tinted(), primaryAction: UIAction(title: String(localized: "Attach photo"),
        image: UIImage(systemName: "photo")) { [weak self, weak page] _ in
          var config = PHPickerConfiguration()
          config.filter = .images
          config.preferredAssetRepresentationMode = .current
          let picker = PHPickerViewController(configuration: config)
          picker.delegate = self
          page?.present(picker, animated: true)
        })
      stack.addArrangedSubview(photo)
      let insert: (Data, String) -> Void = { [weak self] in self?.attach($0, $1) }
      stack.addArrangedSubview(MobileCapture(owner: page, insert: insert, failed: { [weak library] in library?.error = $0 }))
      stack.addArrangedSubview(AttachmentTools(library: library, row: row, insert: insert))
      return page
    }
    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
      picker.dismiss(animated: true)
      guard let item = results.first, let target = session.beginImage(for: record) else { return }
      session.loadImages([item.itemProvider], target: target) { [weak self] images in self?.attachImages(images) }
    }
    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
      session.hasItemsConforming(toTypeIdentifiers: [UTType.image.identifier])
    }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
      UIDropProposal(operation: .copy)
    }
    func dropInteraction(_ interaction: UIDropInteraction, performDrop drop: UIDropSession) {
      guard !drop.items.isEmpty, let target = session.beginImage(for: record) else { return }
      session.loadImages(drop.items.map(\.itemProvider), target: target) { [weak self] in self?.attachImages($0) }
    }
  }
#endif

#if os(iOS) && (HARU_EDITOR_PROBE || HARU_BENCH)
  @MainActor func verifyGutterAnchors(in window: UIWindow) {
    let (raw, session) = makeEditorProbe("\nAlpha\n\n1. \n")
    let view = raw as! BodyTextView
    view.frame = CGRect(x: 0, y: 0, width: 320, height: 140)
    window.addSubview(view)
    defer { view.removeFromSuperview() }
    precondition(view.becomeFirstResponder())
    withExtendedLifetime(session) {
      for offset in [0, 7, 11, 12, 0] {
        view.selectedRange = NSRange(location: offset, length: 0)
        view.setNeedsLayout()
        view.layoutIfNeeded()
        let caret = view.caretRect(for: view.selectedTextRange!.start)
        precondition(view.gutterButton.alpha == 1 && view.moveOffset == nil)
        precondition(abs(view.gutterButton.frame.midY - caret.midY) <= 1)
        precondition(view.gutterButton.layer.animation(forKey: GutterMotion.key) == nil)
      }
    }
  }

  /// Production-path UIKit checks for P2 block escape, callout containers and
  /// semantic undo/redo through the native undo manager bridge.
  @MainActor func verifyEditorP2Probe() -> Bool {
    func make(_ body: String, runs: [RichRun]) -> (BodyTextView, WritingSession) {
      let (raw, owner) = makeEditorProbe("")
      guard let view = raw as? BodyTextView, let session = owner as? WritingSession else {
        preconditionFailure("UIKit probe editor unavailable")
      }
      let doc = RichDocument(body: body, runs: runs, embeds: [])
      session.replaceRich(view, NSRange(location: 0, length: view.textStorage.length), doc.attributed())
      view.style(source: false)
      session.resetHistory(view)
      view.frame = CGRect(x: 0, y: 0, width: 320, height: 420)
      view.layoutIfNeeded()
      return (view, session)
    }
    func logical(_ view: UITextView) -> String {
      HaruBlockSentinel.logicalString(of: view.textStorage)
    }

    do {
      let (view, session) = make("abc", runs: [])
      let record = UUID()
      view.projection.bind(to: EditorSession.DocumentState(), record: record)
      let cancelled = session.beginImage(for: record)!
      session.cancelImages()
      precondition(!session.finishImage(cancelled))
      let moved = session.beginImage(for: record)!
      view.selectedRange = NSRange(location: 1, length: 1)
      precondition(!session.finishImage(moved))
      let valid = session.beginImage(for: record)!
      precondition(session.finishImage(valid) && !session.finishImage(valid))
      let files = ["file1", "file2"].map { HaruEmbedAttachment(embedID: $0, kindRaw: "file") }
      precondition(session.insertImages(files, into: view))
      precondition(logical(view) == "a\n\u{fffc}\n\u{fffc}\nc")
      view.undoManager?.undo()
      precondition(logical(view) == "abc")
    }

    // Programmatic insertText bypasses shouldChangeTextIn. Deliver the keyboard
    // delegate callbacks, applying the native edit only when the session permits it.
    func send(_ text: String, to view: BodyTextView, session: WritingSession) {
      let target = view.selectedRange
      guard session.textView(view, shouldChangeTextIn: target, replacementText: text) else { return }
      let part = NSAttributedString(string: text, attributes: view.typingAttributes)
      view.textStorage.replaceCharacters(in: target, with: part)
      view.selectedRange = NSRange(location: target.location + text.utf16.count, length: 0)
      session.textViewDidChange(view)
    }

    do {
      let body = "9. A\n10. B\n11. C\n1. D"
      let (view, session) = make(body, runs: [])
      let target = NSRange(location: 0, length: 5)
      view.selectedRange = target
      send("", to: view, session: session)
      precondition(logical(view) == "9. B\n10. C\n1. D" && view.selectedRange == NSRange(location: 3, length: 0))
      precondition(session.performSemanticUndo() && logical(view) == body && view.selectedRange == target)
      precondition(session.performSemanticRedo() && logical(view) == "9. B\n10. C\n1. D")
    }

    // 1. Code double-Return escape, typing, and semantic undo/redo via UIKit undoManager.
    do {
      let (view, session) = make("let a = 1", runs: [
        RichRun(kind: "fence", start: 0, length: 9, value: "swift")
      ])
      view.selectedRange = NSRange(location: 9, length: 0)
      session.sanitizeTypingAttributes(in: view)
      send("\n", to: view, session: session)
      precondition(logical(view) == "let a = 1\n")
      precondition(view.typingAttributes[RichRun.key("fence")] as? String == "swift",
        "UIKit first Return lost code typing context")
      send("\n", to: view, session: session)
      precondition(logical(view) == "let a = 1\n")
      precondition(view.typingAttributes[RichRun.key("fence")] == nil,
        "UIKit double-Return exit leaked fence into typing attributes")
      send("Prose", to: view, session: session)
      precondition(logical(view) == "let a = 1\nProse", "got \(logical(view).debugDescription)")
      precondition(session.editorHistory.undoDepth == 3,
        "Expected 3 isolated UIKit events, got \(session.editorHistory.undoDepth)")
      precondition(view.undoManager === session.undoBridge)
      view.undoManager?.undo()
      precondition(logical(view) == "let a = 1\n" && view.selectedRange == NSRange(location: 10, length: 0))
      view.undoManager?.undo()
      precondition(logical(view) == "let a = 1\n")
      precondition(view.textStorage.attribute(RichRun.key("fence"), at: 9, effectiveRange: nil) as? String == "swift",
        "UIKit undo exit failed to restore fenced terminator")
      precondition(view.selectedRange == NSRange(location: 10, length: 0))
      view.undoManager?.undo()
      precondition(logical(view) == "let a = 1" && view.selectedRange == NSRange(location: 9, length: 0))
      view.undoManager?.redo()
      view.undoManager?.redo()
      view.undoManager?.redo()
      precondition(logical(view) == "let a = 1\nProse")
      precondition(view.typingAttributes[RichRun.key("fence")] == nil)
    }

    // 2. Mermaid source exit renders preview; undo restores source, redo returns preview.
    do {
      let source = "graph LR\nA --> B"
      let end = source.utf16.count + 1
      let (view, session) = make(source + "\n", runs: [
        RichRun(kind: "fence", start: 0, length: end, value: "mermaid-source")
      ])
      view.selectedRange = NSRange(location: end, length: 0)
      session.sanitizeTypingAttributes(in: view)
      let target = view.selectedRange
      precondition(!session.textView(view, shouldChangeTextIn: target, replacementText: "\n"))
      precondition(WritingObject.read(view.textStorage, at: 0)?.0.source == source,
        "UIKit source exit did not render preview")
      precondition(session.editorHistory.undoDepth == 1)
      view.undoManager?.undo()
      precondition(logical(view) == source + "\n")
      precondition(view.textStorage.attribute(RichRun.key("fence"), at: 0, effectiveRange: nil) as? String == "mermaid-source")
      view.undoManager?.redo()
      precondition(WritingObject.read(view.textStorage, at: 0)?.0.source == source)
    }

    // 3. Callout continuation, empty-line exit, and block identity preservation.
    do {
      let body = "First line\nSecond line"
      let (view, session) = make(body, runs: [
        RichRun(kind: "quote", start: 0, length: body.utf16.count, value: "NOTE"),
        RichRun(kind: "blockId", start: 0, length: body.utf16.count, value: "callout-a"),
      ])
      view.selectedRange = NSRange(location: body.utf16.count, length: 0)
      session.sanitizeTypingAttributes(in: view)
      precondition(view.typingAttributes[RichRun.key("quote")] as? String == "NOTE")
      precondition(view.typingAttributes[RichRun.key("blockId")] as? String == "callout-a")
      send("\n", to: view, session: session)
      precondition(logical(view) == body + "\n")
      precondition(view.textStorage.attribute(RichRun.key("quote"), at: body.utf16.count, effectiveRange: nil) as? String == "NOTE",
        "UIKit Return inside callout must continue the container")
      view.undoManager?.undo()
      precondition(logical(view) == body)
      precondition(view.selectedRange == NSRange(location: body.utf16.count, length: 0))
    }

    // 4. Adjacent same-language code blocks keep distinct block identities and geometry.
    do {
      let first = "let a = 1\n"
      let second = "let b = 2"
      let runs = [
        RichRun(kind: "fence", start: 0, length: first.utf16.count, value: "swift"),
        RichRun(kind: "blockId", start: 0, length: first.utf16.count, value: "blk1"),
        RichRun(kind: "fence", start: first.utf16.count, length: second.utf16.count, value: "swift"),
        RichRun(kind: "blockId", start: first.utf16.count, length: second.utf16.count, value: "blk2"),
      ]
      let (view, session) = make(first + second, runs: runs)
      let firstStyle = view.textStorage.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
      let secondStyle = view.textStorage.attribute(.paragraphStyle, at: first.utf16.count, effectiveRange: nil) as? NSParagraphStyle
      precondition((firstStyle?.paragraphSpacing ?? 0) > 0, "UIKit first adjacent code block merged")
      precondition((secondStyle?.paragraphSpacingBefore ?? 0) > 0, "UIKit second adjacent code block merged")
      view.selectedRange = NSRange(location: 9, length: 0)
      session.sanitizeTypingAttributes(in: view)
      let target = view.selectedRange
      precondition(!session.textView(view, shouldChangeTextIn: target, replacementText: "\n"))
      precondition(logical(view) == "let a = 1\n\nlet b = 2")
      precondition(view.textStorage.attribute(RichRun.key("blockId"), at: 9, effectiveRange: nil) as? String == "blk1",
        "UIKit new code line lost block identity")
      precondition(view.textStorage.attribute(RichRun.key("blockId"), at: 11, effectiveRange: nil) as? String == "blk2")
      view.undoManager?.undo()
      precondition(logical(view) == first + second)
    }

    // 5. Arrow-key boundary navigation and tap-below exit into ordinary prose.
    do {
      let (view, session) = make("let z = 0", runs: [
        RichRun(kind: "fence", start: 0, length: 9, value: "swift")
      ])
      view.selectedRange = NSRange(location: 9, length: 0)
      precondition(session.handleCodeBoundaryArrow(view, down: true))
      precondition(logical(view) == "let z = 0\n")
      precondition(view.selectedRange == NSRange(location: 10, length: 0))
      precondition(view.typingAttributes[RichRun.key("fence")] == nil)

      let (downView, downSession) = make("let y = 1", runs: [
        RichRun(kind: "fence", start: 0, length: 9, value: "swift")
      ])
      downView.selectedRange = NSRange(location: 9, length: 0)
      downView.layoutIfNeeded()
      let end = downView.position(from: downView.beginningOfDocument, offset: 9)!
      let endRect = downView.caretRect(for: end)
      if endRect.height > 0 {
        let point = CGPoint(x: 40, y: endRect.maxY + 16)
        precondition(downView.pointIsBelowTrailingCodeBlock(point), "tap below trailing code block not detected")
        precondition(downView.exitBelowTrailingCodeBlock(at: point))
        precondition(logical(downView) == "let y = 1\n")
        precondition(downSession.editorHistory.undoDepth == 1)
      }
    }

    // 6. IME composition is one event and blocks undo while marked.
    do {
      let (view, session) = make("Start ", runs: [])
      view.selectedRange = NSRange(location: 6, length: 0)
      var saves: [String] = []
      session.onSave = { saves.append($0.body) }
      view.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0))
      precondition(view.markedTextRange != nil)
      precondition(view.projection.session.composition.active?.provisionalText == "ㅎ")
      view.setMarkedText("하", selectedRange: NSRange(location: 1, length: 0))
      precondition(view.projection.session.composition.active?.provisionalText == "하" && saves.isEmpty)
      precondition(!session.performSemanticUndo(), "UIKit undo must not run during composition")
      view.insertText("한")
      view.unmarkText()
      precondition(!view.projection.session.composition.isComposing && saves == ["Start 한"])
      precondition(logical(view) == "Start 한", "got \(logical(view).debugDescription)")
      precondition(session.editorHistory.undoDepth == 1,
        "UIKit composition must be one event, got \(session.editorHistory.undoDepth)")
      view.undoManager?.undo()
      precondition(logical(view) == "Start ")
      view.undoManager?.redo()
      precondition(logical(view) == "Start 한")
    }

    // A26. Immediate Backspace restores the literal, including the closing delimiter.
    for (literal, mark) in [("**hey**", "bold"), ("*hey*", "italic"), ("~~hey~~", "strike")] {
      let (view, session) = make("Prior\n", runs: [])
      view.selectedRange = NSRange(location: 6, length: 0)
      func verify(_ converted: Bool) {
        let snapshot = view.projection.publication(in: view.textStorage)
        precondition(snapshot.body == "Prior\n" + (converted ? "hey" : literal),
          "UIKit shortcut \(literal) yielded \(snapshot.body.debugDescription)")
        let expected = RichRun(kind: mark, start: 6, length: 3, value: "1")
        precondition(snapshot.runs == (converted ? [expected] : []))
        precondition(view.selectedRange == NSRange(location: snapshot.body.utf16.count, length: 0))
      }
      withExtendedLifetime(session) {
        for char in literal { send(String(char), to: view, session: session) }
        verify(true)
        let backspace = view.textStorage.mutableString.rangeOfComposedCharacterSequence(at: view.selectedRange.location - 1)
        precondition(!session.textView(view, shouldChangeTextIn: backspace, replacementText: ""))
        verify(false)
        view.undoManager?.undo()
        verify(true)
        view.undoManager?.redo()
        verify(false)
      }
    }

    return true
  }

  @MainActor func verifyEditorProbe() -> Bool {
    let (view, owner) = makeEditorProbe("---\n한글")
    guard let session = owner as? WritingSession else { return false }
    var snapshots = [EditorProjection.Publication]()
    session.onSave = { snapshots.append($0) }
    view.textStorage.addAttribute(RichRun.key("rule"), value: "1", range: NSRange(location: 0, length: 3))
    view.selectedRange = NSRange(location: 4, length: 0)
    guard !session.textView(view, shouldChangeTextIn: NSRange(location: 3, length: 1), replacementText: ""),
      view.selectedRange == NSRange(location: 0, length: 3), snapshots.isEmpty,
      !session.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: ""),
      view.text == "한글", snapshots.count == 1, snapshots.last?.body == "한글" else { return false }
    let source = NSAttributedString(string: "graph TD", attributes: [RichRun.key("fence"): "mermaid-source"])
    session.replaceRich(view, NSRange(location: 0, length: view.textStorage.length), source)
    guard !session.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: "\t"),
      view.text == "graph TD\t", snapshots.count == 3 else { return false }
    return snapshots.last?.runs.first?.length == view.textStorage.length
  }

  /// Touch-equivalent structural movement: shared block classification,
  /// suppressed handles on blank/whitespace paragraphs, semantic subtree moves,
  /// and one isolated undoable history transaction per move.
  @MainActor func verifyStructuralMovementProbe() -> Bool {
    func make(_ body: String, runs: [RichRun] = []) -> (BodyTextView, WritingSession) {
      let (raw, owner) = makeEditorProbe("")
      guard let view = raw as? BodyTextView, let session = owner as? WritingSession else {
        preconditionFailure("UIKit structural probe editor unavailable")
      }
      let doc = RichDocument(body: body, runs: runs, embeds: [])
      session.replaceRich(view, NSRange(location: 0, length: view.textStorage.length), doc.attributed())
      view.style(source: false)
      session.resetHistory(view)
      view.frame = CGRect(x: 0, y: 0, width: 320, height: 420)
      view.layoutIfNeeded()
      return (view, session)
    }
    func logical(_ view: UITextView) -> String {
      HaruBlockSentinel.logicalString(of: view.textStorage)
    }

    do {
      let (list, owner) = make("• Parent\n  • A\n  • B\n• Next\n• Last")
      let child = BlockDropResolver.structuralBlock(at: 9, in: list.textStorage,
        logicalLength: HaruBlockSentinel.logicalLength(of: list.textStorage))!
      let move = owner.structuralMenuMove(child, direction: 1, in: list)
      if #available(iOS 16.0, *) {
        let menu = owner.textView(list, editMenuForTextIn: child.blockRange, suggestedActions: [])
        precondition(menu?.children.map(\.title) == ["Move Block Down"])
        let both = owner.textView(list, editMenuForTextIn: NSRange(location: 9, length: 12), suggestedActions: [])
        precondition(both?.children.isEmpty == true)
      }
      precondition(move())
      precondition(logical(list) == "• Parent\n  • B\n  • A\n• Next\n• Last")
      precondition(!move(), "The stale menu must not move B in place of A")
      precondition(!owner.moveStructuralBlock(at: 15, direction: 1, in: list))
      precondition(owner.editorHistory.undoDepth == 1)
    }

    let body = "Alpha\n\n   \n• Parent\n  • Child\nHeading"
    let (view, session) = make(body)
    let logicalLength = HaruBlockSentinel.logicalLength(of: view.textStorage)
    let ns = body as NSString
    precondition(BlockDropResolver.structuralBlock(at: 0, in: view.textStorage, logicalLength: logicalLength)?.kind == .paragraph)
    precondition(BlockDropResolver.structuralBlock(at: ns.range(of: "\n\n").location + 1, in: view.textStorage, logicalLength: logicalLength) == nil,
      "Blank paragraphs must not expose a structural handle")
    precondition(BlockDropResolver.structuralBlock(at: ns.range(of: "   ").location, in: view.textStorage, logicalLength: logicalLength) == nil,
      "Whitespace-only paragraphs must not expose a structural handle")
    let listStart = ns.range(of: "• Parent").location
    let headingStart = ns.range(of: "Heading").location
    let listBlock = BlockDropResolver.structuralBlock(at: listStart, in: view.textStorage, logicalLength: logicalLength)
    precondition(listBlock?.moveUnit == .subtree)
    precondition(NSMaxRange(listBlock!.moveRange) == headingStart,
      "List item subtree must include nested descendants: \(String(describing: listBlock))")

    do {
      let (paragraphs, owner) = make("Aaa\nBbb\nCcc", runs: [RichRun(kind: "bold", start: 0, length: 3, value: "1")])
      paragraphs.selectedRange = NSRange(location: 0, length: 0)
      let ids = paragraphs.projection.publication(in: paragraphs.textStorage).nativeBlocks.blocks.map(\.id)
      var snapshots = [EditorProjection.Publication]()
      owner.onSave = { snapshots.append($0) }
      precondition(owner.moveStructuralRange(NSRange(location: 0, length: 4), to: 11, in: paragraphs))
      precondition(owner.performSemanticUndo())
      precondition(owner.performSemanticRedo())
      precondition(snapshots.count == 3)
      for (step, snapshot) in snapshots.enumerated() {
        let expected = step == 1 ? ids : [ids[1], ids[2], ids[0]]
        let nodes = try! snapshot.typed!.dictionary()["nodes"] as! [[String: Any]]
        precondition(snapshot.nativeBlocks.blocks.map(\.id) == expected)
        precondition(nodes.map { $0["id"] as! String } == expected)
        precondition(snapshot.body == (step == 1 ? "Aaa\nBbb\nCcc" : "Bbb\nCcc\nAaa"))
        precondition(snapshot.runs == [RichRun(kind: "bold", start: step == 1 ? 0 : 8, length: 3, value: "1")])
      }
    }

    // Move the list subtree down one structural unit, then undo as one event.
    precondition(session.moveStructuralBlock(at: listStart, direction: 1, in: view))
    let moved = logical(view)
    precondition((moved as NSString).range(of: "• Parent").location > (moved as NSString).range(of: "Heading").location,
      "List subtree must move past following block: \(moved.debugDescription)")
    precondition(moved.contains("• Parent\n  • Child"))
    precondition(session.editorHistory.undoDepth == 1)
    view.undoManager?.undo()
    precondition(logical(view) == body, "One undo must restore the complete list subtree")
    view.undoManager?.redo()
    precondition(logical(view) == moved)

    // Paragraph move stays a plain text block with its move unit separate from its role.
    let (simple, simpleSession) = make("One\nTwo\nThree")
    precondition(simpleSession.moveStructuralBlock(at: 0, direction: 1, in: simple))
    precondition(logical(simple) == "Two\nOne\nThree", "Unexpected paragraph move: \(logical(simple).debugDescription)")
    simple.undoManager?.undo()
    precondition(logical(simple) == "One\nTwo\nThree")
    return true
  }

  @MainActor func makeEditorProbe(_ text: String) -> (UITextView, AnyObject) {
    let session = WritingSession()
    let view = BodyTextView()
    view.font = .preferredFont(forTextStyle: .body)
    view.text = text
    view.projection.onCharacters = { [weak session] _, _ in session?.replayChanged() }
    view.projection.observe(view.textStorage)
    view.style(source: false)
    view.delegate = session
    session.view = view
    session.suggestions.storage = view.textStorage
    view.installBlockDragging(session)
    return (view, session)
  }
#endif
