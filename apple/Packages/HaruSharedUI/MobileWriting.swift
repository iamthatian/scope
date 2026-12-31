#if os(iOS)
  import SwiftUI
  import UIKit
  import PhotosUI
  import ImageIO
  import UniformTypeIdentifiers

  private final class PhotoChoice: ObservableObject { @Published var photo: PhotosPickerItem? }

  private struct DroppedImage: Transferable {
    let data: Data
    static var transferRepresentation: some TransferRepresentation {
      DataRepresentation(importedContentType: .image) { DroppedImage(data: $0) }
    }
  }

  private final class BodyTextView: UITextView {
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
      if markedTextRange == nil, isEditable, presses.count == 1, let key = presses.first?.key,
        let session = delegate as? WritingSession, !session.source {
        let mods = key.modifierFlags.intersection([.command, .control, .shift, .alternate])
        if key.keyCode == .keyboardReturnOrEnter, mods == .command,
          EditorKeyboard.exitCode(in: textStorage, at: selectedRange.location,
            replace: { session.applyReplacement(self, $0) }) {
          typingAttributes = HaruDocumentTypography.defaultTypingAttributes(base: writingFont ?? .preferredFont(forTextStyle: .body))
          return
        }
        if key.keyCode == .keyboardTab, mods.isEmpty || mods == .shift {
          if let patch = EditorKeyboard.tab(in: textStorage, selection: selectedRange, backwards: mods == .shift,
            acceptSuggestion: { session.suggestions.handle(.accept) }) {
            session.applyReplacement(self, patch)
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
      }
      super.pressesBegan(presses, with: event)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      (delegate as? WritingSession)?.suggestions.present(self)
    }
    var attachImage: ((Data) -> Void)?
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

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
      removeTrailingSentinelIfTouchingEOF(self.selectedRange)
      super.setMarkedText(markedText, selectedRange: selectedRange)
    }

    override func unmarkText() {
      super.unmarkText()
      if let session = delegate as? WritingSession {
        reconcileTrailingSentinel(source: session.source)
      }
    }

    func currentEmbeds() -> [DocumentEmbed] { projection.embeds(in: textStorage) }

    var describeAttachment: ((String) -> HaruEmbedDescriptor?)?
    func syncEmbeds(_ embeds: [DocumentEmbed]) {
      guard markedTextRange == nil else { return }
      _ = projection.syncAttachments(embeds.map { ($0.offset, $0.id) }, in: textStorage,
        describe: describeAttachment, make: makeAttachment)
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
      let back = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(outdent))
      back.discoverabilityTitle = "Outdent"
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
      return commands + [back] + standard
    }
    @objc private func outdent() {
      guard let session = delegate as? WritingSession, !session.source, markedTextRange == nil
      else { return }
      if !session.edit("back") { session.edit("outdent") }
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
    override func draw(_ rect: CGRect) {
      super.draw(rect)
      guard let base = writingFont, textStorage.length > 0,
        let layout = textLayoutManager, let manager = layout.textContentManager
      else { return }
      let config = UIImage.SymbolConfiguration(pointSize: base.pointSize * 0.75, weight: .medium)
      let inset = textContainerInset
      var visible = NSRange(location: 0, length: textStorage.length)
      if let viewport = layout.textViewportLayoutController.viewportRange {
        let start = manager.offset(from: manager.documentRange.location, to: viewport.location)
        let length = manager.offset(from: viewport.location, to: viewport.endLocation)
        if start >= 0, length > 0, start <= textStorage.length - length {
          visible = NSRange(location: start, length: length)
        }
      }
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
      let editor = WritingObjectEditor(object, expand: { [weak presenter] vector in
        if let sheet = presenter?.presentedViewController { DiagramViewer.open(vector, from: sheet) }
      }) { [weak self, weak presenter] part in
        presenter?.dismiss(animated: true)
        guard let self, let part, self.isEditable, self.markedTextRange == nil,
          self.text.utf8.elementsEqual(original.utf8),
          WritingObject.read(self.textStorage, at: range.location)?.0 == previous else { return }
        (self.delegate as? WritingSession)?.replaceRich(self, range, part)
      }
      presenter.present(UIHostingController(rootView: editor), animated: true)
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

    @objc func tapCheck(_ gesture: UITapGestureRecognizer) {
      if let (object, range) = writingObject(gesture) {
        editWritingObject(object, replacing: range)
        return
      }
      if let vector = diagram(gesture), var presenter = window?.rootViewController {
        while let presented = presenter.presentedViewController { presenter = presented }
        DiagramViewer.open(vector, from:presenter)
        return
      }
      guard let index = checkIndex(gesture),
        let start = position(from: beginningOfDocument, offset: index),
        let end = position(from: start, offset: 1),
        let range = textRange(from: start, to: end) else { return }
      replace(range, withText: text(in: range) == "☐" ? "☑" : "☐")
    }

    private var fenced = false
    func style(source: Bool, changed: NSRange? = nil) {
      guard markedTextRange == nil else { return }
      let preferred = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      let scale = max(1, UserDefaults.standard.double(forKey: "HaruEditorScale"))
      let base = preferred.withSize(preferred.pointSize * CGFloat(scale))
      let range = writingFont == base ? changed : nil
      writingFont = base
      Formatting.paint(textStorage, base: base, changed: range)
      InlineObjects.install(textStorage, session: renders, visible: { [weak self] i in
        guard let self, window != nil, let start = position(from:beginningOfDocument,offset:i),
          let end = position(from:start,offset:1), let range = textRange(from:start,to:end)
        else { return false }
        return firstRect(for:range).intersects(bounds)
      }, dark: traitCollection.userInterfaceStyle == .dark, font: base, width: bounds.width > 32 ? bounds.width : 340,
                            local: inlineFile, scope: range) { [weak self] _ in
        self?.setNeedsLayout()
        self?.invalidateIntrinsicContentSize()
      }
    }
    private func writeSelectionToPasteboard() -> Bool {
      guard markedTextRange == nil, selectedRange.length > 0 else { return false }
      let source = textStorage.attributedSubstring(from: selectedRange)
      let transfer = EditorTransfer(source)
      let rich = transfer.visible
      var item: [String: Any] = [
        HaruClipboardTypes.markdownID: Data(transfer.markdown.utf8),
        HaruClipboardTypes.standardMarkdownID: Data(transfer.markdown.utf8),
        UTType.utf8PlainText.identifier: transfer.plain,
        UTType.html.identifier: Data(transfer.html.utf8),
      ]
      item[HaruClipboardTypes.nativeFragmentID] = transfer.native
      if let tsv = transfer.tsv { item[HaruClipboardTypes.tsvID] = Data(tsv.utf8) }
      item[UTType.rtf.identifier] = try? rich.data(
        from: NSRange(location: 0, length: rich.length),
        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
      UIPasteboard.general.items = [item]
      return true
    }
    override func copy(_ sender: Any?) {
      if !writeSelectionToPasteboard() {
        super.copy(sender)
      }
    }
    override func cut(_ sender: Any?) {
      guard isEditable, markedTextRange == nil, selectedRange.length > 0 else {
        return super.cut(sender)
      }
      if writeSelectionToPasteboard() {
        insertText("")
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
      let result = EditorPaste.route(
        storage: textStorage, selection: range, rich: session?.source == false,
        plain: plain, uri: uri, markdown: markdown(),
        native: board.data(forPasteboardType: HaruClipboardTypes.nativeFragmentID),
        resolve: { EditorPaste.resolve($0, local: makeAttachment, importEmbed: importEmbed) },
        attachments: {
          guard attachImage != nil else { return [] }
          let types = board.types
          let preferred = types.contains(UTType.svg.identifier) ? UTType.svg.identifier
            : types.first { UTType($0)?.conforms(to: .image) == true }
          guard let type = preferred, let data = board.data(forPasteboardType: type),
            data.count <= HaruClipboardTypes.maxAttachmentBytes else { return [] }
          return [(data, "Image")]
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
      case .rich(let part): session?.replaceRich(self, range, part)
      case .text(let value): insertText(value)
      case .attachments(let files):
        for (bytes, _) in files { attachImage?(bytes) }
      case .handled: break
      case .fallback: super.paste(sender)
      }
    }
  }

  @MainActor private final class WritingSession: NSObject, ObservableObject, UITextViewDelegate, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard let view = gestureRecognizer.view as? BodyTextView else { return false }
      return view.writingObject(gestureRecognizer) != nil || view.diagram(gestureRecognizer) != nil || view.checkIndex(gestureRecognizer) != nil
    }
    weak var view: UITextView?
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
        if let (range, part) = Formatting.styled(view.textStorage, selection: view.selectedRange, action: action) {
          replaceRich(view, range, part, select: true)
        }
      }
    }
    func insertLink(_ target: String, label: String? = nil) -> Bool {
      guard let view, let linkSelection, linkBody == view.text, view.markedTextRange == nil else { return false }
      view.selectedRange = linkSelection
      replaceRich(view, linkSelection, NSAttributedString(string: label ?? target,
        attributes: [RichRun.key("url"): target]))
      return true
    }
    fileprivate func replaceRich(_ view: UITextView, _ range: NSRange, _ part: NSAttributedString, select: Bool = false) {
      applyReplacement(view, EditorReplacement(range, part, select: select))
    }

    private var transactions = EditorTransactions()
    private var replay: EditorTransactions.Replay? { transactions.replay }

    override init() {
      super.init()
      let center = NotificationCenter.default
      for name in [Notification.Name.NSUndoManagerWillUndoChange, Notification.Name.NSUndoManagerWillRedoChange] {
        center.addObserver(self, selector: #selector(willReplay(_:)), name: name, object: nil)
      }
      for name in [Notification.Name.NSUndoManagerDidUndoChange, Notification.Name.NSUndoManagerDidRedoChange] {
        center.addObserver(self, selector: #selector(didReplay(_:)), name: name, object: nil)
      }
    }

    @objc private func willReplay(_ note: Notification) {
      guard let view else { return }
      transactions.startReplay(note, history: view.undoManager, selection: view.selectedRange)
    }

    @objc private func didReplay(_ note: Notification) {
      guard let view, transactions.finishReplay(note, history: view.undoManager) != nil else { return }
      changed = nil
      textViewDidChange(view)
    }

    fileprivate func replayChanged() { transactions.replayChanged() }

    fileprivate func resetHistory(_ view: UITextView) {
      view.undoManager?.removeAllActions(withTarget: self)
      view.undoManager?.removeAllActions(withTarget: view)
      transactions.reset()
      changed = nil
    }

    fileprivate func applyReplacement(_ view: UITextView, _ patch: EditorReplacement) {
      guard self.view === view, view.isEditable, !applying, view.markedTextRange == nil else { return }
      if let body = view as? BodyTextView, HaruBlockSentinel.hasSentinel(in: view.textStorage) {
        body.projection.suppressingSentinelChanges = true
        _ = HaruBlockSentinel.removeIfPresent(in: view.textStorage, undoManager: view.undoManager)
        body.projection.suppressingSentinelChanges = false
      }
      guard patch.valid(in: view.textStorage) else { return }
      if replay == nil { transactions.begin(view.selectedRange, owner: .command) }
      applying = true
      patch.apply(to: view.textStorage, before: view.selectedRange, history: view.undoManager,
        target: self) { [weak view] session, inverse in
          if let view { session.applyReplacement(view, inverse) }
        }
      view.selectedRange = patch.selection
      changed = patch.inserted
      applying = false
      textViewDidChange(view)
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
    var binding: Binding<String>?
    var onSave: ((EditorProjection.Publication) -> Void)?
    private var legacy: (String, [DocumentEmbed], RichDocument)?
    func document(_ body: String, runs: [RichRun]?, embeds: [DocumentEmbed]) -> RichDocument {
      if let runs { return RichDocument(body: body, runs: runs, embeds: embeds) }
      if let legacy, Writing.sameText(legacy.0, body), legacy.1 == embeds { return legacy.2 }
      let doc = RichDocument(body: body, runs: nil, embeds: embeds)
      legacy = (body, embeds, doc)
      return doc
    }
    func textViewDidChange(_ textView: UITextView) {
      guard !applying else { return }
      if replay != nil {
        transactions.replayChanged()
        return
      }
      guard textView.markedTextRange == nil else { suggestions.dismiss(); return }
      let transaction = transactions.commit(
        selection: textView.selectedRange, changed: changed, history: textView.undoManager)
      changed = nil
      if let onSave {
        guard let body = textView as? BodyTextView else { return }
        let snapshot = body.projection.publication(in: textView.textStorage)
        onSave(snapshot)
      } else if binding?.wrappedValue != textView.text {
        binding?.wrappedValue = textView.text
      }
      if !source, transaction.owner == .native, let span = transaction.changed,
        Formatting.isOrdinaryBodyProseEdit(span, in: textView.textStorage)
      {
        (textView as? BodyTextView)?.reconcileTrailingSentinel(source: source)
        if editing { (textView as? BodyTextView)?.tools.update(textView) }
      } else {
        restyle(transaction.changed)
      }
      suggestions.changed()
    }
    let suggestions = EditorSuggestions()
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      if let view { suggestions.present(view) }
    }
    struct EmbedSheetKind: Identifiable {
      let kind: Kind
      var id: String { kind.rawValue }
    }
    @Published var editing = false
    @Published var inserting = false
    @Published var embeddingKind: Kind?
    var embedRange: NSRange?
    var embedInitialQuery = ""
    func textViewDidChangeSelection(_ textView: UITextView) {
      let clamped = HaruBlockSentinel.clampRange(textView.selectedRange, in: textView.textStorage)
      if clamped != textView.selectedRange {
        textView.selectedRange = clamped
      }
      if !applying && editing {
        suggestions.validate()
        (textView as? BodyTextView)?.tools.update(textView)
        (textView as? BodyTextView)?.updateMarkers(focused: true)
      }
    }
    func textViewDidBeginEditing(_ textView: UITextView) {
      editing = true
      (textView as? BodyTextView)?.tools.update(textView)
      (textView as? BodyTextView)?.updateMarkers(focused: true)
    }
    func textViewDidEndEditing(_ textView: UITextView) {
      editing = false
      suggestions.dismiss()
      (textView as? BodyTextView)?.updateMarkers(focused: false)
    }
    func textView(
      _ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String
    ) -> Bool {
      guard !applying, replay == nil else { return true }
      changed = NSRange(location: range.location, length: text.utf16.count)
      guard !source, view.markedTextRange == nil,
        view.undoManager?.isUndoing != true, view.undoManager?.isRedoing != true else {
        transactions.begin(view.selectedRange, owner: .native)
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
      if text == "\n" && range == view.selectedRange && suggestions.handle(.accept) { return false }
      if (text == "\n" && range == view.selectedRange) ||
        (text.isEmpty && range.length == 1 && NSMaxRange(range) == view.selectedRange.location) {
        let logicalLen = HaruBlockSentinel.logicalLength(of: view.textStorage)
        let base = (view as? BodyTextView)?.writingFont ?? .preferredFont(forTextStyle: .body)
        let bodyAttrs = HaruDocumentTypography.defaultTypingAttributes(base: base)
        let patch = !text.isEmpty
          ? BlockCommands.calloutReturn(in: view.textStorage, logicalLength: logicalLen, selection: view.selectedRange, bodyAttributes: bodyAttrs)
          : BlockCommands.containerBackspace(in: view.textStorage, logicalLength: logicalLen, selection: view.selectedRange, bodyAttributes: bodyAttrs)
        if let patch {
          applyReplacement(view, patch)
          view.typingAttributes.removeValue(forKey: RichRun.key("quote"))
          view.typingAttributes.removeValue(forKey: RichRun.key("fence"))
          return false
        }
      }
      if text == "\n", let patch = EditorKeyboard.codeReturn(in: view.textStorage, selection: range, attributes: {
        HaruDocumentTypography.codeTypingAttributes(language: $0,
          base: (view as? BodyTextView)?.writingFont ?? .preferredFont(forTextStyle: .body), lineCount: 3)
      }) {
        applyReplacement(view, patch)
        return false
      }
      if Formatting.input(text, in: view.textStorage, target: range,
        replaceRich: { self.replaceRich(view, $0, $1) }, setMark: { view.typingAttributes[$0] = $1 }) { return false }
      if text == "\t" {
        if let patch = EditorKeyboard.tab(in: view.textStorage, selection: range, backwards: false,
          acceptSuggestion: { range == view.selectedRange && suggestions.handle(.accept) }) {
          applyReplacement(view, patch)
        }
        return false
      }
      suggestions.willEdit(range, replacement: text)
      transactions.begin(view.selectedRange, owner: .native)
      (view as? BodyTextView)?.removeTrailingSentinelIfTouchingEOF(range)
      return true
    }
    @discardableResult func edit(_ command: String, target: String? = nil, label: String? = nil, copied: ((String) -> Void)? = nil)
      -> Bool
    {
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
      guard let view, view.markedTextRange == nil, !applying, onSave != nil || view.text == binding?.wrappedValue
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
        transactions.begin(view.selectedRange, owner: .native)
        applying = true
        view.selectedRange = change.range
        let replacement = change.replacement
        if replacement.isEmpty { view.deleteBackward() } else { view.insertText(replacement) }
        let matched = Writing.sameText((view.text ?? ""), result.body)
        if matched { view.selectedRange = result.selection }
        applying = false
        changed = matched ? NSRange(location: change.range.location, length: replacement.utf16.count) : nil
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

  private struct PhoneText<Record: Entity>: UIViewRepresentable {
    let library: Library<Record>
    let record: UUID
    let session: WritingSession
    @Binding var text: String
    let embeds: [DocumentEmbed]
    let presenter: AttachmentPresenter<Record>
    let attachImage: (Data) -> Void
    let restore: (UITextView) -> Void
    func makeUIView(context: Context) -> UITextView {
      HaruAttachmentViewProvider.register()
      let view = BodyTextView()
      let tap = UITapGestureRecognizer(target: view, action: #selector(BodyTextView.tapCheck(_:)))
      tap.delegate = session
      view.addGestureRecognizer(tap)
      view.caretMarkers = nil
      view.backgroundColor = .clear
      view.attachImage = attachImage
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
      let doc = session.document(text, runs: library.item(record)?.richRuns, embeds: embeds)
      view.attributedText = doc.attributed()
      view.projection.onCharacters = { [weak session] _, _ in session?.replayChanged() }
      view.projection.observe(view.textStorage)
      view.syncEmbeds(doc.embeds)
      view.style(source: session.source)
      view.delegate = session
      view.inputAccessoryView = session.source ? nil : view.tools
      view.restoreOnce = restore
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
            session.replaceRich(view, range, NSAttributedString(string: ""))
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
            trigger: range, base: view.font ?? .preferredFont(forTextStyle: .body)) else { return }
          session.applyReplacement(view, patch)
          if let attributes { view.typingAttributes = attributes }
        } else {
          session.replaceRich(view, range, RichDocument(body: insert, runs: nil, embeds: []).attributed())
        }
      }
      session.suggestions.insertCommand = { [weak view, weak session] command, range in
        guard let view, let session else { return }
        if command == "collapse", NSMaxRange(range) <= view.textStorage.length {
          let ns = view.text as NSString
          let prefix = range.location > 0 && ns.character(at: range.location - 1) != 10 ? "\n" : ""
          let part = NSAttributedString(string: prefix + "▾ \n    \n\n")
          session.applyReplacement(view, EditorReplacement(range, part,
            selection: NSRange(location: range.location + prefix.utf16.count + 2, length: 0)))
          return
        }
        if let object = WritingObject.new(command) {
          view.editWritingObject(object, replacing: range)
          return
        }
        guard let patch = Formatting.slashInsertion(command, in: view.textStorage, trigger: range)
        else { return }
        session.applyReplacement(view, patch)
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
      return view
    }
    static func dismantleUIView(_ view: UITextView, coordinator: ()) {
      (view.delegate as? WritingSession)?.suggestions.dismiss()
      (view.delegate as? WritingSession)?.resetHistory(view)
      (view as? BodyTextView)?.attachImage = nil
    }
    func updateUIView(_ view: UITextView, context: Context) {
      session.suggestions.configure(library, id: record)
      session.binding = $text
      session.onSave = { [weak library, record] in $0.save(to: library, record: record) }
      (view as? BodyTextView)?.inlineFile = { [weak library, record] target in
        guard let library else { return nil }
        return InlineObjects.file(target, library: library, record: record)
      }
      (view as? BodyTextView)?.describeAttachment = { [weak library, record] id in
        guard let library else { return nil }
        return AttachmentFactory.descriptor(id: id, library: library, rowID: record)
      }
      (view as? BodyTextView)?.makeAttachment = { [weak library, weak presenter] id in
        guard let library, let presenter else { return nil }
        return AttachmentFactory.makeEmbed(
          id: id, library: library, rowID: record, presenter: presenter)
      }
      guard !session.applying, view.markedTextRange == nil else { return }
      let doc = session.document(text, runs: library.item(record)?.richRuns, embeds: embeds)
      let embeds = doc.embeds
      guard let bodyView = view as? BodyTextView else { return }
      let offset = view.contentOffset
      let installed = bodyView.projection.install(doc, in: view.textStorage, selection: view.selectedRange, prepare: {
        session.suggestions.dismiss()
        session.applying = true
        session.resetHistory(view)
      }, restore: { range in
        bodyView.syncEmbeds(embeds)
        bodyView.style(source: session.source)
        view.selectedRange = range
        view.setContentOffset(offset, animated: false)
        session.applying = false
      })
      if !installed && (bodyView.currentEmbeds() != embeds || bodyView.projection.needsAttachmentRefresh(
        embeds.map { ($0.offset, $0.id) }, in: view.textStorage, describe: bodyView.describeAttachment)) {
        bodyView.syncEmbeds(embeds)
      }
    }
  }

  /// Resolve the outline and templates only when the menu opens.
  private struct WritingToolsButton: UIViewRepresentable {
    let actions: () -> [UIMenuElement]
    func makeUIView(context: Context) -> UIButton {
      let button = UIButton(type: .system)
      button.setImage(UIImage(systemName: "ellipsis.circle"), for: .normal)
      button.accessibilityLabel = String(localized: "Writing tools")
      return button
    }
    func updateUIView(_ button: UIButton, context: Context) {
      button.isEnabled = context.environment.isEnabled
      button.setPrimaryChoices([UIDeferredMenuElement.uncached { complete in complete(actions()) }])
    }
  }

  struct MobileWriting<Record: Entity>: View {
    @AppStorage("HaruEditorScale") private var scale = 1.0
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var library: Library<Record>
    let row: Record
    @StateObject private var session = WritingSession()
    @StateObject private var picker = PhotoChoice()
    @StateObject private var presenter = AttachmentPresenter<Record>()
    private func attachImage(_ data: Data) {
      if ImageTransform.isSVG(data), ImageTransform.svgSize(data) != nil {
        attach(data, "Image.svg")
        return
      }
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let type = CGImageSourceGetType(source),
        let ext = UTType(type as String)?.preferredFilenameExtension
      else {
        library.error = "This image could not be read."
        return
      }
      attach(data, "Photo." + ext)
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
    private var tools: some View {
      WritingToolsButton(actions: writingActions)
        .frame(width: 44, height: 44).haruTooltip(String(localized: "Writing tools"))
    }

    private func writingActions() -> [UIMenuElement] {
      func command(_ title: String, _ symbol: String?, _ perform: @escaping () -> Void) -> UIAction {
        UIAction(title: title, image: symbol.flatMap { UIImage(systemName: $0) }) { _ in perform() }
      }
      func action(_ item: WritingAction) -> UIAction {
        command(item.title, item.symbol) { session.perform(item) }
      }
      var groups = [UIMenuElement]()
      if !session.source {
        groups.append(NativeChoice.submenu("Text styles", symbol: "textformat",
          children: WritingAction.inline.map(action)))
        groups.append(NativeChoice.submenu("Highlight color", symbol: "highlighter",
          children: WritingAction.colors.map(action)))
        var paragraphs = (WritingAction.paragraphs + WritingAction.lists).map(action)
        paragraphs.append(command("Indent", "increase.indent") { session.edit("indent") })
        paragraphs.append(command("Outdent", "decrease.indent") { session.edit("outdent") })
        groups.append(NativeChoice.submenu("Paragraph", symbol: "paragraph", children: paragraphs))
      }
      var insert: [UIMenuElement] = [command("Copy paragraph link", "link") {
        guard row.revision > 0, !row.trashed,
          session.edit("linkBlock", label: UUID().uuidString.replacingOccurrences(of: "-", with: ""),
            copied: { UIPasteboard.general.string = row.referenceText + "#" + $0 }) else {
          library.error = "Place the caret in one saved text paragraph and finish composing."
          return
        }
      }]
      insert += WritingAction.blocks.map(action)
      for name in ["row", "column", "footnote", "formula"] {
        insert.append(command(name.capitalized, nil) { session.edit(name) })
      }
      var templates = library.catalog.groups(.template).map { item in
        command(item.name, nil) { session.edit("template", label: item.body) }
      }
      templates.append(command("Manage templates", nil) { library.managing = .template })
      insert.append(NativeChoice.submenu("Templates", children: templates))
      groups.append(NativeChoice.submenu("Insert", symbol: "plus", children: insert))
      if row.body.contains("#") {
        let outline = Storage.outline(row.body).map { heading in
          command(heading.title, nil) { session.jump(heading.offset) }
        }
        if !outline.isEmpty { groups.append(NativeChoice.submenu("Outline", children: outline)) }
      }
      groups.append(command("Find and replace", "magnifyingglass") {
        session.view?.findInteraction?.presentFindNavigator(showingReplace: true)
      })
      return groups
    }
    private var insertion: some View {
      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            PhotosPicker(
              selection: $picker.photo, matching: .images, preferredItemEncoding: .current
            ) {
              Label("Attach photo", systemImage: "photo")
            }
            .haruTooltip(String(localized: "Attach photo"))
            .task(id: picker.photo) {
              guard let photo = picker.photo else { return }
              do {
                let data = try await photo.loadTransferable(type: Data.self)
                guard !Task.isCancelled else { return }
                if let data { attachImage(data) } else { library.error = "Photo unavailable." }
              } catch { if !Task.isCancelled { library.error = error.localizedDescription } }
              if !Task.isCancelled { picker.photo = nil }
            }
            MobileCapture(insert: attach, failed: { library.error = $0 })
            Divider()
            AttachmentTools(library: library, row: row, insert: attach)
          }.labelStyle(.titleAndIcon).buttonStyle(.bordered).controlSize(.large)
            .frame(maxWidth: .infinity, alignment: .leading).padding()
        }
        .navigationTitle("Attachments & history").navigationBarTitleDisplayMode(.inline)
        .toolbar { HaruButton("Done") { session.inserting = false } }
      }.presentationDetents([.medium, .large])
    }
    var body: some View {
      AttachmentShelf(library: library, row: row) { att in
        let embed = AttachmentFactory.makeEmbed(
          id: att.id, library: library, rowID: row.id, presenter: presenter)
        (session.view as? BodyTextView)?.insertEmbed(embed)
      }
      if !library.query.isEmpty && !library.filter.titleOnly {
        OccurrenceControls { session.find(library.query, backward: $0) }
      }
      PhoneText(
        library: library, record: row.id, session: session, text: library.binding(row, \.body),
        embeds: row.embeds ?? [], presenter: presenter, attachImage: attachImage
      ) {
        view in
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
      }.frame(
        minHeight: library.kind == .tasks ? (row.body.isEmpty && !session.editing ? 64 : 160) : 340
      )
      .overlay(alignment: .topLeading) {
        if row.body.isEmpty && !session.editing {
          Text(library.kind == .tasks ? "Add details…" : "Start writing…")
            .foregroundStyle(.secondary).padding(.horizontal, 5).padding(.vertical, 8)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
      }
      .onDisappear {
        guard let view = session.view, view.markedTextRange == nil else { return }
        library.readingPositions[row.id] = (
          view.text.hashValue, view.selectedRange, view.contentOffset
        )
      }
      .onChange(of: library.blockVisit) {
        if let view = session.view, view.window != nil { revealBlock(view) }
      }
      .onChange(of: library.visitNumber) {
        guard library.restoring == row.id, let view = session.view, view.markedTextRange == nil
        else { return }
        library.restoring = nil
        if library.focusBody == row.id {
          view.becomeFirstResponder()
          library.focusBody = nil
        } else {
          view.resignFirstResponder()
        }
        if let saved = library.readingPositions[row.id], saved.hash == view.text.hashValue {
          view.selectedRange = saved.selection
          view.setContentOffset(saved.scroll, animated: false)
        }
      }
      .onChange(of: typeSize) { session.restyle() }
      .onChange(of: scale) { session.restyle() }
      .onChange(of: library.query) {
        if !library.restoredSearch && !library.filter.titleOnly { session.find(library.query, first: true) }
      }
      .dropDestination(for: DroppedImage.self) { payloads, _ in
        guard !payloads.isEmpty else { return false }
        for image in payloads { attachImage(image.data) }
        return true
      }
      HStack(spacing: 20) {
        tools.frame(minWidth: 44, minHeight: 44)
        NativeChoice(label: "Attachments and history", title: "", symbol: "paperclip",
          action: { session.inserting = true }).frame(width: 44, height: 44)
          .sheet(isPresented: $session.inserting) { insertion.haruTooltipHost() }
        NativeChoice(label: "Embed item", title: "", symbol: "plus.square.on.square", action: {
          let view = session.view
          let selected = view.flatMap { v -> String? in
            let ns = (v.text ?? "") as NSString
            let r = v.selectedRange
            guard r.length > 0, NSMaxRange(r) <= ns.length else { return nil }
            return ns.substring(with: r).trimmingCharacters(in: .whitespacesAndNewlines)
          } ?? ""
          session.embedRange = view?.selectedRange
          session.embedInitialQuery = String(selected.prefix(180))
          session.embeddingKind = .tasks
        }).frame(width: 44, height: 44)
        Spacer()
      }.foregroundStyle(.secondary)
      .sheet(
        item: Binding(
          get: { session.embeddingKind.map { WritingSession.EmbedSheetKind(kind: $0) } },
          set: { session.embeddingKind = $0?.kind }
        )
      ) { item in
        NavigationStack {
          EntityEmbedPicker(
            source: row.ref,
            initialKind: item.kind,
            initialQuery: session.embedInitialQuery,
            onEmbed: { ref in
              let targetRange = session.embedRange
              session.embeddingKind = nil
              session.embedRange = nil
              session.embedInitialQuery = ""
              if let view = session.view as? BodyTextView {
                if let targetRange, NSMaxRange(targetRange) <= (view.text ?? "").utf16.count {
                  view.selectedRange = targetRange
                }
                let embed = AttachmentFactory.makeEmbed(
                  id: ref.embedID, library: library, rowID: row.id, presenter: presenter)
                view.insertEmbed(embed)
              }
            },
            onCancel: {
              session.embeddingKind = nil
              session.embedRange = nil
              session.embedInitialQuery = ""
            }
          )
          .navigationTitle("Embed item")
          .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large]).haruTooltipHost()
      }
      .sheet(isPresented: $session.insertingLink) {
        NavigationStack {
          LinkPickerView(
            targets: library.linkTargets(excluding: row.id),
            placeholder: library.kind.linkPlaceholder,
            onInsert: { target, label in
              session.insertingLink = false
              if !session.insertLink(target, label: label) {
                library.error = "Check the link address and selection, then try again."
              }
            },
            onCancel: {
              session.insertingLink = false
            }
          )
          .navigationTitle("Insert link")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              HaruButton("Cancel") { session.insertingLink = false }
            }
          }
        }
        .presentationDetents([.medium, .large]).haruTooltipHost()
      }
      .onChange(of: session.insertingLink) {
        if !session.insertingLink {
          session.address = ""
          session.linkBody = nil
          session.view?.becomeFirstResponder()
        }
      }
      .attachmentPresenter(presenter, library: library, rowID: row.id)
    }
  }
#endif

#if os(iOS) && HARU_EDITOR_PROBE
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
    return (view, session)
  }
#endif
