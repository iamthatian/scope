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

    func currentEmbeds() -> [DocumentEmbed] {
      var result: [DocumentEmbed] = []
      textStorage.enumerateAttribute(
        .attachment, in: NSRange(location: 0, length: textStorage.length)
      ) { value, range, _ in
        if let embed = value as? HaruEmbedAttachment {
          result.append(DocumentEmbed(offset: range.location, id: embed.embedID))
        }
      }
      return result
    }

    func syncEmbeds(_ embeds: [DocumentEmbed]) {
      guard markedTextRange == nil else { return }
      let desired = Dictionary(uniqueKeysWithValues: embeds.map { ($0.offset, $0.id) })
      let text = textStorage.string as NSString
      textStorage.beginEditing()
      textStorage.enumerateAttribute(
        .attachment, in: NSRange(location: 0, length: textStorage.length)
      ) { value, range, _ in
        if let existing = value as? HaruEmbedAttachment, desired[range.location] != existing.embedID
        {
          textStorage.removeAttribute(.attachment, range: range)
        }
      }
      for embed in embeds {
        guard embed.offset >= 0, embed.offset < text.length,
          text.character(at: embed.offset) == 0xFFFC
        else { continue }
        let range = NSRange(location: embed.offset, length: 1)
        if let attachment = makeAttachment?(embed.id) {
          if let existing = textStorage.attribute(.attachment, at: embed.offset, effectiveRange: nil)
            as? HaruEmbedAttachment, existing.embedID == embed.id,
            existing.mediaKey == attachment.mediaKey, existing.title == attachment.title,
            existing.transcript == attachment.transcript,
            existing.resizing || existing.displayFraction == attachment.displayFraction { continue }
          textStorage.addAttribute(.attachment, value: attachment, range: range)
        }
      }
      textStorage.endEditing()
    }

    func insertEmbed(_ attachment: HaruEmbedAttachment) {
      guard isEditable, markedTextRange == nil else { return }
      let selection = selectedRange
      let ns = (text ?? "") as NSString
      let pos = max(0, min(selection.location, ns.length))
      let inline = attachment.kindRaw == "entity"
      let prefix = !inline && pos > 0 && ns.character(at: pos - 1) != 10 ? "\n" : ""
      let suffix =
        !inline && NSMaxRange(selection) < ns.length && ns.character(at: NSMaxRange(selection)) != 10
        ? "\n" : ""
      let base = font ?? .preferredFont(forTextStyle: .body)
      let attrs: [NSAttributedString.Key: Any] = [.font: base, .foregroundColor: UIColor.label]
      let built = NSMutableAttributedString()
      if !prefix.isEmpty { built.append(NSAttributedString(string: prefix, attributes: attrs)) }
      let embedAttr = NSMutableAttributedString(attachment: attachment)
      embedAttr.addAttributes(attrs, range: NSRange(location: 0, length: embedAttr.length))
      built.append(embedAttr)
      if !suffix.isEmpty { built.append(NSAttributedString(string: suffix, attributes: attrs)) }
      textStorage.replaceCharacters(in: selection, with: built)
      selectedRange = NSRange(location: min(selection.location + built.length, textStorage.length), length: 0)
      delegate?.textViewDidChange?(self)
    }
    lazy var tools = WritingAccessory(
      perform: { [weak self] in (self?.delegate as? WritingSession)?.perform($0) },
      done: { [weak self] in self?.resignFirstResponder() })

    @objc private func formatText(_ sender: UIKeyCommand) {
      guard let name = sender.propertyList as? String,
        let action = WritingAction.all.first(where: { $0.id == name }) else { return }
      (delegate as? WritingSession)?.perform(action)
    }
    override var keyCommands: [UIKeyCommand]? {
      guard markedTextRange == nil else { return super.keyCommands }
      let back = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(outdent))
      back.discoverabilityTitle = "Outdent"
      guard let session = delegate as? WritingSession, !session.source else { return super.keyCommands }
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
      return commands + [back] + (super.keyCommands ?? [])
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
      if action == #selector(paste(_:)), isEditable, UIPasteboard.general.hasImages { return true }
      return super.canPerformAction(action, withSender: sender)
    }
    var caretMarkers: Formatting.CaretMarkers?
    private var writingFont: UIFont?
    func updateMarkers(focused: Bool, force: Bool = false) {
      guard let writingFont, markedTextRange == nil else { return }
      caretMarkers?.update(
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
      textStorage.enumerateAttribute(
        Formatting.linkIcon, in: NSRange(location: 0, length: textStorage.length)
      ) { value, range, _ in
        guard let symbol = value as? String,
          let kern = textStorage.attribute(.kern, at: range.location, effectiveRange: nil) as? CGFloat,
          kern > 0,
          range.location + 1 < textStorage.length,
          let start = manager.location(manager.documentRange.location, offsetBy: range.location),
          let end = manager.location(start, offsetBy: 1),
          let textRange = NSTextRange(location: start, end: end)
        else { return }
        layout.enumerateTextSegments(in: textRange, type: .standard, options: .rangeNotRequired) {
          _, frame, _, _ in
          let side = ceil(base.pointSize)
          let x = inset.left + frame.minX
          let y = inset.top + frame.midY - side / 2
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
      let rich = NSMutableAttributedString(attributedString: source)
      let all = NSRange(location: 0, length: source.length)
      source.enumerateAttribute(Formatting.syntax, in: all, options: .reverse) { value, range, _ in
        if value != nil { rich.deleteCharacters(in: range) }
      }
      var item: [String: Any] = [
        HaruClipboardTypes.markdownID: Data(source.string.utf8),
        HaruClipboardTypes.standardMarkdownID: Data(source.string.utf8),
        UTType.utf8PlainText.identifier: source.string,
      ]
      item["dev.ianpark.haru.rich-runs.v1"] = try? JSONEncoder().encode(RichDocument.runs(in: source))
      if let tsv = HaruClipboardPlanner.tableToTSV(source.string) {
        item[HaruClipboardTypes.tsvID] = Data(tsv.utf8)
      }
      item[UTType.rtf.identifier] = try? rich.data(
        from: NSRange(location: 0, length: rich.length),
        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
      item[UTType.html.identifier] = Formatting.html(rich)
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
    private func isInsideFencedCodeBlock(at utf16Offset: Int) -> Bool {
      let ns = (text ?? "") as NSString
      let prefix = ns.substring(to: min(utf16Offset, ns.length))
      var fenced = false
      for line in prefix.components(separatedBy: "\n") {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
          fenced.toggle()
        }
      }
      return fenced
    }
    override func paste(_ sender: Any?) {
      let board = UIPasteboard.general
      guard isEditable, markedTextRange == nil else { return }
      let range = selectedRange
      let selected = range.length > 0 ? ((text ?? "") as NSString).substring(with: range) : nil

      if RichDocument.isCode(textStorage, at: range.location), let plain = board.string {
        insertText(plain)
        return
      }
      if let data = board.data(forPasteboardType: "dev.ianpark.haru.rich-runs.v1"),
        let runs = try? JSONDecoder().decode([RichRun].self, from: data),
        let plain = board.string, let session = delegate as? WritingSession {
        session.replaceRich(self, range, RichDocument(body: plain, runs: runs, embeds: []).attributed())
        return
      }
      if let plain = board.string, RichDocument.prefersRendererSource(plain), let session = delegate as? WritingSession, !session.source {
        session.replaceRich(self, range, RichDocument.pasted(plain).attributed())
        return
      }
      if let selected, !selected.isEmpty {
        let candidate = board.url?.absoluteString ?? board.string
        if let candidate, let linked = HaruClipboardPlanner.smartLink(url: candidate, selected: selected) {
          insertText(linked)
          return
        }
      }
      if let fragData = board.data(forPasteboardType: HaruClipboardTypes.fragmentID),
        let fragJSON = String(data: fragData, encoding: .utf8),
        let plan = HaruClipboardPlanner.plan(
          HaruPastePlanRequest(destination: .richText, haruFragment: fragJSON)),
        let value = plan.text, !value.isEmpty
      {
        insertText(value)
        return
      }
      if let data = board.data(forPasteboardType: HaruClipboardTypes.markdownID)
        ?? board.data(forPasteboardType: HaruClipboardTypes.standardMarkdownID),
        let value = String(data: data, encoding: .utf8)
      {
        insertText(value)
      } else if let data = board.data(forPasteboardType: UTType.html.identifier),
        let html = String(data: data, encoding: .utf8), html.localizedCaseInsensitiveContains("<img") {
        insertText(html)
      } else if let data = board.data(forPasteboardType: UTType.rtf.identifier),
        let rich = try? NSAttributedString(
          data: data, options: [.documentType: NSAttributedString.DocumentType.rtf],
          documentAttributes: nil), rich.length > 0, !rich.string.contains("\u{fffc}")
      {
        insertText(Formatting.markdown(rich))
      } else if let data = board.data(forPasteboardType: UTType.html.identifier),
        let value = Formatting.markdown(html: data), !value.isEmpty
      {
        insertText(value)
      } else if let tsvData = board.data(forPasteboardType: HaruClipboardTypes.tsvID),
        let tsv = String(data: tsvData, encoding: .utf8),
        let plan = HaruClipboardPlanner.plan(
          HaruPastePlanRequest(destination: .richText, tabularText: tsv)),
        let value = plan.text, !value.isEmpty
      {
        insertText(value)
      } else if board.hasImages, let attachImage,
        let type = board.types.first(where: { UTType($0)?.conforms(to: .image) == true }),
        let data = board.data(forPasteboardType: type),
        data.count <= HaruClipboardTypes.maxAttachmentBytes
      {
        attachImage(data)
      } else if let plain = board.string, plain.contains("\t"),
        let plan = HaruClipboardPlanner.plan(
          HaruPastePlanRequest(destination: .richText, plainText: plain)),
        plan.sourceFormat == "tabular-tsv",
        let value = plan.text, !value.isEmpty
      {
        insertText(value)
      } else {
        super.paste(sender)
      }
    }
  }

  @MainActor private final class WritingSession: NSObject, ObservableObject, UITextViewDelegate, UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard let view = gestureRecognizer.view as? BodyTextView else { return false }
      return view.diagram(gestureRecognizer) != nil || view.checkIndex(gestureRecognizer) != nil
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
      if action.command == "link" {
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
      let prior = view.textStorage.attributedSubstring(from: range)
      let inserted = NSRange(location: range.location, length: part.length)
      view.undoManager?.registerUndo(withTarget: self) { [weak view] session in
        if let view { session.replaceRich(view, inserted, prior, select: true) }
      }
      applying = true
      view.textStorage.replaceCharacters(in: range, with: part)
      view.selectedRange = select ? inserted : NSRange(location: NSMaxRange(inserted), length: 0)
      applying = false
      textViewDidChange(view)
    }
    private var changed: NSRange?
    func restyle(_ range: NSRange? = nil) {
      guard let view = view as? BodyTextView, !applying else { return }
      applying = true
      defer { applying = false }
      view.style(source: source, changed: range)
      if editing && !source { view.tools.update(view) }
    }
    var applying = false
    var binding: Binding<String>?
    var onSave: ((String, [DocumentEmbed], [RichRun]) -> Void)?
    private var legacy: (String, [DocumentEmbed], RichDocument)?
    func document(_ body: String, runs: [RichRun]?, embeds: [DocumentEmbed]) -> RichDocument {
      if let runs { return RichDocument(body: body, runs: runs, embeds: embeds) }
      if let legacy, legacy.0 == body, legacy.1 == embeds { return legacy.2 }
      let doc = RichDocument(body: body, runs: nil, embeds: embeds)
      legacy = (body, embeds, doc)
      return doc
    }
    func textViewDidChange(_ textView: UITextView) {
      guard !applying else { return }
      guard textView.markedTextRange == nil else { suggestions.dismiss(); return }
      let embeds = (textView as? BodyTextView)?.currentEmbeds() ?? []
      if let onSave {
        onSave(textView.text, embeds, RichDocument.runs(in: textView.textStorage))
        restyle(changed)
        changed = nil
        suggestions.changed()
      } else if binding?.wrappedValue != textView.text {
        binding?.wrappedValue = textView.text
        restyle(changed)
        changed = nil
        suggestions.changed()
      }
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
      changed = nil
      guard !applying, !source, view.markedTextRange == nil else {
        return true
      }
      changed = NSRange(location: range.location, length: text.utf16.count)
      if Formatting.input(text, in: view.textStorage, target: range,
        replaceRich: { self.replaceRich(view, $0, $1) }, setMark: { view.typingAttributes[$0] = $1 }) { return false }
      if text == "\n" && range == view.selectedRange {
        if suggestions.handle(.accept) { return false }
        return true
      }
      if text == "\t" { return !(edit("next") || edit("indent")) }
      if text.isEmpty && range.length == 1 && NSMaxRange(range) == view.selectedRange.location {
        return true
      }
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
      guard let view else { return false }
      suggestions.dismiss()
      applying = true
      defer { applying = false }
      var affected: NSRange?
      if view.text != result.body {
        // Keep undo and input autocorrection local to the actual edit.
        let old = view.text ?? ""
        let prefix = old.commonPrefix(with: result.body, options: .literal)
        let oldTail = old.dropFirst(prefix.count)
        let newTail = result.body.dropFirst(prefix.count)
        let suffix = zip(oldTail.reversed(), newTail.reversed()).prefix(while: {
          $0.0.utf8.elementsEqual($0.1.utf8)
        }).count
        view.selectedRange = NSRange(
          location: prefix.utf16.count, length: oldTail.dropLast(suffix).utf16.count)
        let replacement = String(newTail.dropLast(suffix))
        affected = NSRange(location: prefix.utf16.count, length: replacement.utf16.count)
        if replacement.isEmpty { view.deleteBackward() } else { view.insertText(replacement) }
        onSave?(view.text, (view as? BodyTextView)?.currentEmbeds() ?? [], RichDocument.runs(in: view.textStorage))
      }
      guard view.text == result.body else { return false }
      if let anchor = result.anchor { copied?(anchor) }
      view.selectedRange = result.selection
      if let affected { (view as? BodyTextView)?.style(source: source, changed: affected) }
      (view as? BodyTextView)?.tools.update(view)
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
      view.makeAttachment = { [weak library, weak presenter] id in
        guard let library, let presenter else { return nil }
        return AttachmentFactory.makeEmbed(
          id: id, library: library, rowID: record, presenter: presenter)
      }
      view.isFindInteractionEnabled = true
      view.font = .preferredFont(forTextStyle: .body)
      view.adjustsFontForContentSizeCategory = true
      view.accessibilityLabel = "Body"
      let doc = session.document(text, runs: library.item(record)?.richRuns, embeds: embeds)
      view.attributedText = doc.attributed()
      view.syncEmbeds(doc.embeds)
      view.style(source: session.source)
      view.delegate = session
      view.inputAccessoryView = session.source ? nil : view.tools
      view.restoreOnce = restore
      session.view = view
      session.onSave = { [weak library] body, embeds, runs in
        library?.updateBodyAndEmbeds(body, embeds: embeds, for: record, runs: runs)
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
          session.replaceRich(view, range, NSAttributedString(string: ""))
          session.perform(style)
        } else {
          session.replaceRich(view, range, RichDocument(body: insert, runs: nil, embeds: []).attributed())
        }
      }
      session.suggestions.insertCommand = { [weak view, weak session] command, range in
        guard let view, let session else { return }
        session.replaceRich(view, range, NSAttributedString(string: ""))
        _ = session.edit(command)
      }
      session.suggestions.embedRequest = { [weak session] kind, range in
        session?.embedRange = range
        session?.embedInitialQuery = ""
        session?.embeddingKind = kind
      }
      return view
    }
    static func dismantleUIView(_ view: UITextView, coordinator: ()) {
      (view.delegate as? WritingSession)?.suggestions.dismiss()
      (view as? BodyTextView)?.attachImage = nil
    }
    func updateUIView(_ view: UITextView, context: Context) {
      session.suggestions.configure(library, id: record)
      session.binding = $text
      session.onSave = { [weak library] body, embeds, runs in
        library?.updateBodyAndEmbeds(body, embeds: embeds, for: record, runs: runs)
      }
      (view as? BodyTextView)?.inlineFile = { [weak library, record] target in
        guard let library else { return nil }
        return InlineObjects.file(target, library: library, record: record)
      }
      (view as? BodyTextView)?.makeAttachment = { [weak library, weak presenter] id in
        guard let library, let presenter else { return nil }
        return AttachmentFactory.makeEmbed(
          id: id, library: library, rowID: record, presenter: presenter)
      }
      guard !session.applying, view.markedTextRange == nil else { return }
      let doc = session.document(text, runs: library.item(record)?.richRuns, embeds: embeds)
      let text = doc.body
      let embeds = doc.embeds
      let textChanged = view.text != text || RichDocument.runs(in: view.textStorage) != doc.runs
      let currentEmbeds = (view as? BodyTextView)?.currentEmbeds() ?? []
      let embedsChanged = currentEmbeds != embeds
      guard textChanged || embedsChanged else { return }
      if textChanged {
        session.suggestions.dismiss()
        let range = Writing.project(view.selectedRange, from: view.text, to: text)
        let offset = view.contentOffset
        session.applying = true
        defer { session.applying = false }
        view.undoManager?.removeAllActions(withTarget: view)
        view.attributedText = doc.attributed()
        (view as? BodyTextView)?.syncEmbeds(embeds)
        (view as? BodyTextView)?.style(source: session.source)
        view.selectedRange = range
        view.setContentOffset(offset, animated: false)
      } else {
        (view as? BodyTextView)?.syncEmbeds(embeds)
      }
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
      HaruActionPopover {
        HaruActionGroup("Text styles", systemImage: "textformat") {
          ForEach(WritingAction.inline) { action in
            HaruButton(verbatim: action.title, systemImage: action.symbol) { session.perform(action) }
          }
        }
        .disabled(session.source)
        HaruActionGroup("Highlight color", systemImage: "highlighter") {
          ForEach(WritingAction.colors) { action in
            HaruButton(verbatim: action.title, systemImage: action.symbol) { session.perform(action) }
          }
        }.disabled(session.source)
        HaruActionGroup("Paragraph", systemImage: "paragraph") {
          ForEach(WritingAction.paragraphs + WritingAction.lists) { action in
            HaruButton(verbatim: action.title, systemImage: action.symbol) { session.perform(action) }
          }
          HaruButton("Indent", systemImage: "increase.indent") { session.edit("indent") }
          HaruButton("Outdent", systemImage: "decrease.indent") { session.edit("outdent") }
        }
        .disabled(session.source)
        HaruActionGroup("Insert", systemImage: "plus") {
          HaruButton("Copy paragraph link", systemImage: "link") {
            guard row.revision > 0, !row.trashed,
              session.edit("linkBlock", label: UUID().uuidString.replacingOccurrences(of: "-", with: ""),
                copied: { UIPasteboard.general.string = row.referenceText + "#" + $0 }) else {
              library.error = "Place the caret in one saved text paragraph and finish composing."
              return
            }
          }
          ForEach(WritingAction.blocks) { action in
            HaruButton(verbatim: action.title, systemImage: action.symbol) { session.perform(action) }
          }
          ForEach(["row", "column", "footnote", "formula"], id: \.self)
          { command in
            HaruButton(verbatim: command.capitalized) { session.edit(command) }
          }
          HaruActionGroup("Templates") {
            ForEach(library.catalog.groups(.template)) { t in
              HaruButton(verbatim: t.name) { session.edit("template", label: t.body) }
            }
            HaruButton("Manage templates") { library.managing = .template }
          }
        }
        if row.body.contains("#") {
          HaruActionGroup("Outline") {
            ForEach(Storage.outline(row.body), id: \.offset) { h in
              HaruButton(verbatim: h.title) { session.jump(h.offset) }
            }
          }
        }
        HaruButton("Find and replace") {
          session.view?.findInteraction?.presentFindNavigator(showingReplace: true)
        }.keyboardShortcut("f", modifiers: [.command, .option])
      } label: {
        Label("Writing tools", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
      }
      .haruTooltip(String(localized: "Writing tools"))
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
        HaruButton("Attachments and history", systemImage: "paperclip") { session.inserting = true }
          .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
          .sheet(isPresented: $session.inserting) { insertion.haruTooltipHost() }
        HaruButton("Embed item", systemImage: "plus.square.on.square") {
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
        }
        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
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
