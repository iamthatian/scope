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
    var attachImage: ((Data) -> Void)?
    override var keyCommands: [UIKeyCommand]? {
      guard markedTextRange == nil else { return super.keyCommands }
      let back = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(outdent))
      back.discoverabilityTitle = "Outdent"
      return (super.keyCommands ?? []) + [back]
    }
    @objc private func outdent() {
      guard let session = delegate as? WritingSession, !session.source, markedTextRange == nil
      else { return }
      if !session.edit("back") { session.edit("outdent") }
    }
    var restoreOnce: ((UITextView) -> Void)?
    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard window != nil else { return }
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
    private let markers = Formatting.CaretMarkers()
    private var writingFont: UIFont?
    func updateMarkers(focused: Bool, force: Bool = false) {
      guard let writingFont, markedTextRange == nil else { return }
      markers.update(
        textStorage, base: writingFont, caret: focused ? selectedRange.location : nil, force: force)
    }
    private var fenced = false
    func style(source: Bool, changed: NSRange? = nil) {
      guard markedTextRange == nil else { return }
      let preferred = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traitCollection)
      let scale = max(1, UserDefaults.standard.double(forKey: "HaruEditorScale"))
      let base = preferred.withSize(preferred.pointSize * CGFloat(scale))
      var range = NSRange(location: 0, length: textStorage.length)
      let previous = fenced
      fenced = textStorage.string.contains("```") || textStorage.string.contains("~~~")
      if !previous, !fenced, let changed, NSMaxRange(changed) <= range.length {
        range = (textStorage.string as NSString).lineRange(for: changed)
      }
      let font =
        source ? UIFont.monospacedSystemFont(ofSize: base.pointSize, weight: .regular) : base
      let defaults: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label]
      writingFont = source ? nil : base
      if source {
        textStorage.setAttributes(defaults, range: range)
      } else {
        Formatting.render(textStorage, base: base, range: range)
        updateMarkers(focused: isFirstResponder, force: true)
      }
      typingAttributes = defaults
    }
    override func copy(_ sender: Any?) {
      guard markedTextRange == nil, selectedRange.length > 0 else { return super.copy(sender) }
      let source = textStorage.attributedSubstring(from: selectedRange)
      let rich = NSMutableAttributedString(attributedString: source)
      let all = NSRange(location: 0, length: source.length)
      source.enumerateAttribute(Formatting.syntax, in: all, options: .reverse) { value, range, _ in
        if value != nil { rich.deleteCharacters(in: range) }
      }
      var item: [String: Any] = [
        "dev.ianpark.haru.markdown": Data(source.string.utf8),
        UTType.utf8PlainText.identifier: source.string,
      ]
      item[UTType.rtf.identifier] = try? rich.data(
        from: NSRange(location: 0, length: rich.length),
        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
      item[UTType.html.identifier] = Formatting.html(rich)
      UIPasteboard.general.items = [item]
    }
    override func paste(_ sender: Any?) {
      let board = UIPasteboard.general
      guard isEditable, markedTextRange == nil else { return }
      if let data = board.data(forPasteboardType: "dev.ianpark.haru.markdown"),
        let value = String(data: data, encoding: .utf8)
      {
        insertText(value)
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
      } else if board.hasImages, let attachImage,
        let type = board.types.first(where: { UTType($0)?.conforms(to: .image) == true }),
        let data = board.data(forPasteboardType: type)
      {
        attachImage(data)
      } else {
        super.paste(sender)
      }
    }
  }

  @MainActor private final class WritingSession: NSObject, ObservableObject, UITextViewDelegate {
    weak var view: UITextView?
    @Published var reading = false
    @Published var source = false { didSet { restyle() } }
    private var changed: NSRange?
    func restyle(_ range: NSRange? = nil) {
      guard let view = view as? BodyTextView, !applying else { return }
      applying = true
      defer { applying = false }
      view.style(source: source, changed: range)
    }
    var applying = false
    var binding: Binding<String>?
    func textViewDidChange(_ textView: UITextView) {
      guard !applying, textView.markedTextRange == nil else { return }
      if binding?.wrappedValue != textView.text {
        binding?.wrappedValue = textView.text
        restyle(changed)
        changed = nil
      }
    }
    @Published var inputCaret: Int?
    @Published var editing = false
    @Published var inserting = false
    func textViewDidChangeSelection(_ textView: UITextView) {
      if !applying && editing {
        inputCaret = textView.markedTextRange == nil && textView.selectedRange.length == 0 ? textView.selectedRange.location : nil
        (textView as? BodyTextView)?.updateMarkers(focused: true)
      }
    }
    func textViewDidBeginEditing(_ textView: UITextView) {
      editing = true
      (textView as? BodyTextView)?.updateMarkers(focused: true)
    }
    func textViewDidEndEditing(_ textView: UITextView) {
      editing = false
      textViewDidChange(textView)
      (textView as? BodyTextView)?.updateMarkers(focused: false)
    }
    func textView(
      _ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String
    ) -> Bool {
      changed = nil
      guard !applying, !source, view.markedTextRange == nil, view.selectedRange.length == 0 else {
        return true
      }
      changed = NSRange(location: range.location, length: text.utf16.count)
      if text == " " && range == view.selectedRange { return !edit("listSpace") }
      if text == "\n" && range == view.selectedRange {
        return !(edit("down") || edit("listReturn"))
      }
      if text == "\t" { return !(edit("next") || edit("indent")) }
      if text.isEmpty && range.length == 1 && NSMaxRange(range) == view.selectedRange.location {
        return !edit("listDelete")
      }
      return true
    }
    @discardableResult func edit(_ command: String, target: String? = nil, label: String? = nil, copied: ((String) -> Void)? = nil)
      -> Bool
    {
      guard let view, view.markedTextRange == nil, !applying, view.text == binding?.wrappedValue
      else { return false }
      var range = view.selectedRange
      if target != nil { range.length = 0 }
      guard
        let result = Writing.edit(
          command, text: view.text, selection: range, target: target, label: label)
      else { return false }
      applying = true
      defer { applying = false }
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
        if replacement.isEmpty { view.deleteBackward() } else { view.insertText(replacement) }
        binding?.wrappedValue = view.text
      }
      guard view.text == result.body else { return false }
      if let anchor = result.anchor { copied?(anchor) }
      (view as? BodyTextView)?.style(source: source)
      view.selectedRange = result.selection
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
      reading = false
      guard let view, offset <= view.text.utf16.count else { return }
      view.selectedRange = NSRange(location: offset, length: 0)
      view.becomeFirstResponder()
      view.scrollRangeToVisible(view.selectedRange)
    }
  }

  private struct PhoneText: UIViewRepresentable {
    let session: WritingSession
    @Binding var text: String
    let attachImage: (Data) -> Void
    let restore: (UITextView) -> Void
    func makeUIView(context: Context) -> UITextView {
      let view = BodyTextView()
      view.backgroundColor = .clear
      view.attachImage = attachImage
      view.isFindInteractionEnabled = true
      view.font = .preferredFont(forTextStyle: .body)
      view.adjustsFontForContentSizeCategory = true
      view.accessibilityLabel = "Body"
      view.text = text
      view.style(source: session.source)
      view.delegate = session
      view.restoreOnce = restore
      session.view = view
      return view
    }
    static func dismantleUIView(_ view: UITextView, coordinator: ()) {
      (view as? BodyTextView)?.attachImage = nil
    }
    func updateUIView(_ view: UITextView, context: Context) {
      session.binding = $text
      guard !session.applying, view.markedTextRange == nil, view.text != text else { return }
      let range = Writing.project(view.selectedRange, from: view.text, to: text)
      let offset = view.contentOffset
      session.applying = true
      defer { session.applying = false }
      view.undoManager?.removeAllActions(withTarget: view)
      view.text = text
      (view as? BodyTextView)?.style(source: session.source)
      view.selectedRange = range
      view.setContentOffset(offset, animated: false)
    }
  }

  struct MobileWriting<Record: Entity>: View {
    @AppStorage("HaruEditorScale") private var scale = 1.0
    @AppStorage("HaruShowSyntax") private var syntax = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var library: Library<Record>
    let row: Record
    @StateObject private var session = WritingSession()
    @StateObject private var picker = PhotoChoice()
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
        let target = try library.stageFile(bytes, for: row.id)
        if !session.edit("link", target: target, label: name) {
          library.error = "Finish editing and try attaching again."
        }
      } catch { library.error = error.localizedDescription }
    }
    private func revealBlock(_ view: UITextView) {
      guard view.markedTextRange == nil,
        let range = library.requestedBlock(row.id, in: view.text) else { return }
      session.jump(range.location)
      view.selectedRange = range
      view.scrollRangeToVisible(range)
    }
    private var format: some View {
      Menu {
        Section("Style") {
          Button("Bold", systemImage: "bold") { session.edit("wrap", label: "**") }
            .keyboardShortcut("b")
          Button("Italic", systemImage: "italic") { session.edit("wrap", label: "*") }
            .keyboardShortcut("i")
          Button("Strikethrough", systemImage: "strikethrough") {
            session.edit("wrap", label: "~~")
          }
          Button("Inline code") { session.edit("wrap", label: "`") }
          Button("Heading", systemImage: "textformat.size") { session.edit("heading") }
        }
        Section("Lists") {
          listActions
          Button("Indent", systemImage: "increase.indent") { session.edit("indent") }
          Button("Outdent", systemImage: "decrease.indent") { session.edit("outdent") }
        }
        Menu("Insert", systemImage: "plus") {
          Button("Copy paragraph link", systemImage: "link") {
            guard row.revision > 0, !row.trashed,
              session.edit("linkBlock", label: UUID().uuidString.replacingOccurrences(of: "-", with: ""),
                copied: { UIPasteboard.general.string = row.referenceText + "#" + $0 }) else {
              library.error = "Place the caret in one saved text paragraph and finish composing."
              return
            }
          }
          ForEach(["table", "row", "column", "divider", "code", "footnote", "formula"], id: \.self)
          { command in
            Button(command.capitalized) { session.edit(command) }
          }
          Menu("Templates") {
            ForEach(library.catalog.groups(.template)) { t in
              Button(t.name) { session.edit("template", label: t.body) }
            }
            Button("Manage templates") { library.managing = .template }
          }
        }
        if row.body.contains("#") {
          Menu("Outline") {
            ForEach(Storage.outline(row.body), id: \.offset) { h in
              Button(h.title) { session.jump(h.offset) }
            }
          }
        }
        Button("Find and replace") {
          session.view?.findInteraction?.presentFindNavigator(showingReplace: true)
        }.keyboardShortcut("f", modifiers: [.command, .option])
        Toggle("Source mode", isOn: $session.source)
      } label: {
        Label("Format", systemImage: "textformat").labelStyle(.iconOnly)
      }
    }
    @ViewBuilder private var listActions: some View {
      Button("Bulleted list", systemImage: "list.bullet") { session.edit("bullet") }
      Button("Numbered list", systemImage: "list.number") { session.edit("number") }
      Button("Checklist", systemImage: "checklist") { session.edit("check") }
    }
    private var insertion: some View {
      NavigationStack {
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            PhotosPicker(
              selection: $picker.photo, matching: .images, preferredItemEncoding: .current
            ) {
              Label("Attach photo", systemImage: "photo")
            }.task(id: picker.photo) {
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
        .toolbar { Button("Done") { session.inserting = false } }
      }.presentationDetents([.medium, .large])
    }
    var body: some View {
      ImageStrip(library: library, row: row)
      HStack(spacing: 20) {
        if !session.editing { format.frame(minWidth: 44, minHeight: 44) }
        Button("Attachments and history", systemImage: "paperclip") { session.inserting = true }
          .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
          .sheet(isPresented: $session.inserting) { insertion }
        Spacer()
        if !row.body.isEmpty {
          Button("Read", systemImage: "book") {
            session.view?.resignFirstResponder()
            session.reading = true
          }.labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
        }
      }.toolbar {
        ToolbarItemGroup(placement: .keyboard) {
          if session.editing {
            format
            listActions.labelStyle(.iconOnly)
          }
        }
      }
      if !library.query.isEmpty && !library.filter.titleOnly {
        OccurrenceControls { session.find(library.query, backward: $0) }
      }
      if session.editing && !session.source {
        InputStrip(library: library, row: row, text: row.body, surface: "body", caret: session.inputCaret) { range, replacement in
          guard let view = session.view, view.markedTextRange == nil, view.text == row.body,
                Range(range, in: row.body) != nil else { return }
          view.selectedRange = range
          view.insertText(replacement)
        }
      }
      PhoneText(session: session, text: library.binding(row, \.body), attachImage: attachImage) {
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
      .onChange(of: syntax) { session.restyle() }
      .onChange(of: library.query) {
        if !library.restoredSearch && !library.filter.titleOnly { session.find(library.query, first: true) }
      }
      .dropDestination(for: DroppedImage.self) { payloads, _ in
        guard !payloads.isEmpty else { return false }
        for image in payloads { attachImage(image.data) }
        return true
      }
      .sheet(isPresented: $session.reading) {
        NavigationStack {
          Reading(text: row.body, resolve: { library.item($0) as? Note }, edit: session.jump)
            .padding()
            .toolbar { Button("Done") { session.reading = false } }
        }
      }
    }
  }
#endif
