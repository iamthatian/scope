import SwiftUI

private struct InsertTools<Content: View>: View {
  private typealias PopoverState<Value> = SwiftUI.State<Value>
  @PopoverState private var visible = false
  @ViewBuilder let content: () -> Content
  var body: some View {
    Button("Files, recording and history", systemImage: "paperclip") { visible.toggle() }
      .labelStyle(.iconOnly).help("Files, recording and history")
      .popover(isPresented: $visible) {
        content().labelStyle(.titleAndIcon).buttonStyle(.borderless).controlSize(.regular).padding(
          18)
      }
  }
}

struct WritingView: NSViewRepresentable {
  let view: ListTextView
  @Binding var bodyText: String
  let focus: Bool
  var journal = false
  var query = ""
  @AppStorage("HaruEditorScale") private var scale = 1.0
  @AppStorage("HaruShowSyntax") private var syntax = false
  private var writingFont: NSFont {
    let size = (journal ? 19 : 16) * CGFloat(scale)
    return (journal ? NSFont(name: "Georgia", size: size) : nil) ?? .systemFont(ofSize: size)
  }
  var inputOwner: EditorOwner?
  func makeCoordinator() -> Coordinator {
    let coordinator = Coordinator($bodyText)
    coordinator.owner = inputOwner
    return coordinator
  }
  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    view.setAccessibilityLabel(journal ? "Journal entry" : "Body")
    view.isRichText = false
    view.registerForDraggedTypes(view.registeredDraggedTypes + [.fileURL])
    view.allowsUndo = true
    view.usesFindBar = true
    view.isIncrementalSearchingEnabled = true
    view.drawsBackground = false
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.font = writingFont
    context.coordinator.showMarkers = syntax
    let style = NSMutableParagraphStyle()
    style.lineSpacing = journal ? 8 : 5
    view.defaultParagraphStyle = style
    view.textColor = .labelColor
    view.textContainer?.lineFragmentPadding = 0
    view.textContainer?.widthTracksTextView = true
    view.isVerticallyResizable = true
    view.autoresizingMask = [.width]
    view.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    view.string = bodyText
    view.baseFont = view.baseFont ?? view.font ?? .systemFont(ofSize: 16)
    view.refreshFormatting()
    view.delegate = context.coordinator
    scroll.documentView = view
    if focus { DispatchQueue.main.async { view.window?.makeFirstResponder(view) } }
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    view.isEditable = context.environment.isEnabled
    if !view.hasMarkedText(),
      view.baseFont != writingFont || context.coordinator.showMarkers != syntax
    {
      view.baseFont = writingFont
      context.coordinator.showMarkers = syntax
      view.refreshFormatting()
    }
    view.loadProjection(bodyText)
    if context.coordinator.lastQuery != query && !view.hasMarkedText() {
      context.coordinator.lastQuery = query
      view.navigate(query, first: true)
    }
  }
  final class Coordinator: NSObject, NSTextViewDelegate {
    weak var owner: EditorOwner?
    var lastQuery = ""
    var showMarkers = false
    var text: Binding<String>
    init(_ text: Binding<String>) { self.text = text }
    func textViewDidChangeSelection(_ notification: Notification) {
      guard let view = notification.object as? ListTextView, view.window?.firstResponder === view
      else { return }
      let range = view.selectedRange()
      let location = view.hasMarkedText() || range.length != 0 ? nil : range.location
      DispatchQueue.main.async { [weak owner] in owner?.inputCaret = location }
      view.updateMarkers(focused: true)
    }
    func textDidChange(_ notification: Notification) {
      if let view = notification.object as? NSTextView, !view.hasMarkedText() {
        text.wrappedValue = view.string
      }
    }
  }
}

@MainActor final class EditorOwner: ObservableObject {
  @Published var reading = false
  @Published var focused = false
  @Published var inputCaret: Int?
  @ViewBuilder func suggestions(_ w: AppModel, _ row: Row) -> some View {
    if focused && !reading {
      InputStrip(library: w, row: row, text: row.body, surface: "body", caret: inputCaret) { [weak view] range, replacement in
        guard let view, !view.hasMarkedText(), view.string == row.body,
          Range(range, in: row.body) != nil else { return }
        view.insertText(replacement, replacementRange: range)
      }
    }
  }
  let view = ListTextView(usingTextLayoutManager: true)
  init() {
    view.focusChanged = { [weak self] active in
      DispatchQueue.main.async { self?.focused = active }
    }
  }
  func remember(_ library: AppModel, _ row: Row) {
    guard !view.hasMarkedText() else { return }
    library.readingPositions[row.id] = (
      view.string.hashValue, view.selectedRange(),
      view.enclosingScrollView?.contentView.bounds.origin ?? .zero
    )
  }
  func revealBlock(_ library: AppModel, _ row: Row) {
    guard library.blockVisit?.record == row.id else { return }
    reading = false
    DispatchQueue.main.async { [weak view] in
      guard let view, !view.hasMarkedText(),
        let range = library.requestedBlock(row.id, in: view.string) else { return }
      view.jumpToHeading(range.location)
      view.setSelectedRange(range)
      view.scrollRangeToVisible(range)
    }
  }
  func restore(_ library: AppModel, _ row: Row) {
    library.readPosition[row.id] = { [weak view] in
      guard let view, !view.hasMarkedText() else { return nil }
      return (
        (
          view.string.hashValue, view.selectedRange(),
          view.enclosingScrollView?.contentView.bounds.origin ?? .zero
        ),
        view.window?.firstResponder === view
      )
    }
    if library.blockVisit?.record == row.id { revealBlock(library, row); return }
    let traveling = library.restoring == row.id
    if traveling {
      library.restoring = nil
      let focus = library.focusBody == row.id
      DispatchQueue.main.async { [weak view] in
        guard let view, !view.hasMarkedText() else { return }
        if focus {
          view.window?.makeFirstResponder(view)
        } else if view.window?.firstResponder === view {
          view.window?.makeFirstResponder(nil)
        }
      }
    }
    guard traveling || library.query.isEmpty, let saved = library.readingPositions[row.id],
      saved.hash == row.body.hashValue
    else { return }
    DispatchQueue.main.async { [weak view] in
      guard let view, view.string.hashValue == saved.hash, !view.hasMarkedText(),
        let scroll = view.enclosingScrollView
      else { return }
      view.setSelectedRange(saved.selection)
      scroll.contentView.scroll(to: saved.scroll)
      scroll.reflectScrolledClipView(scroll.contentView)
    }
  }
  func files(_ library: AppModel, _ row: Row) -> some View {
    let attach: (Data, String) -> Void = { [weak view, weak library] bytes, name in
      guard let library, let view, view.isEditable, !view.hasMarkedText() else { return }
      do {
        guard bytes.count <= 32 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        let target = try library.stageFile(bytes, for: row.id)
        let caret = view.selectedRange().location
        view.setSelectedRange(NSRange(location: caret, length: 0))
        if !view.performEdit("link", target: target, label: name) {
          library.error = "Could not insert attachment"
        }
      } catch { library.error = error.localizedDescription }
    }
    return InsertTools {
      AttachmentTools(library: library, row: row, insert: attach)
    }
    .onAppear { [view] in view.attach = attach }
  }
  func menu(_ library: AppModel, _ row: Row) -> some View {
    #if NOTES
      let extract: (() -> Void)? = { [view] in
        guard !view.hasMarkedText(), view.selectedRanges.count == 1 else { return }
        library.extract(row, selection: view.selectedRange())
      }
      let candidates = library.items.filter { !$0.trashed && $0.id != row.id }
    #else
      let extract: (() -> Void)? = nil
      let candidates = [Note]()
    #endif
    return WritingMenu(
      extract: extract, notes: candidates,
      embed: { [view] note in
        _ = view.performEdit(
          "embed", target: "haru-notes://note/" + note.id.uuidString, label: note.name)
      }, bodyText: row.body, templates: library.catalog.groups(.template),
      manageTemplates: { library.managing = .template },
      applyTemplate: { [view] in _ = view.performEdit("template", label: $0) },
      copyReference: {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(
          "\(library.kind.scheme)://\(library.kind.singular)/\(row.id)", forType: .string)
      }, copyBlock: { [view] in
        guard row.revision > 0, !row.trashed, !view.hasMarkedText(),
          view.performEdit("linkBlock", label: UUID().uuidString.replacingOccurrences(of: "-", with: ""),
            copied: { anchor in
              let board = NSPasteboard.general
              board.clearContents()
              board.setString(row.referenceText + "#" + anchor, forType: .string)
            }) else {
          library.error = "Place the caret in one saved text paragraph and finish composing."
          return
        }
      }, paragraph: view.setParagraph, list: view.prefixLine, wrap: view.wrapSelection,
      fold: view.toggleFold, unfold: view.unfold, jump: view.jumpToHeading, find: view.showReplace,
      insert: { [view] in if !view.performEdit($0) { NSSound.beep() } },
      link: { [view] in
        let alert = NSAlert()
        alert.messageText = "Insert link"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "https://"
        alert.accessoryView = field
        alert.addButton(withTitle: "Insert")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn
          && !view.performEdit("link", target: field.stringValue)
        {
          NSSound.beep()
        }
      }, source: { [view] in view.sourceMode.toggle() },
      pastePlain: { [view] in view.pasteAsPlainText(nil) })
  }
}
#if TASKS
  struct TaskDetails: View {
    @ObservedObject var w: AppModel
    let row: Row
    @Binding var text: String
    let query: String
    @StateObject private var owner = EditorOwner()

    var body: some View {
      owner.suggestions(w, row)
      ZStack(alignment: .topLeading) {
        if text.isEmpty {
          Text("Add details…").foregroundStyle(.secondary).allowsHitTesting(false)
        }
        HStack(alignment: .top) {
          WritingView(
            view: owner.view, bodyText: $text, focus: false, query: w.filter.titleOnly ? "" : query, inputOwner: owner)
          if !query.isEmpty && !w.filter.titleOnly {
            OccurrenceControls { owner.view.navigate(query, backward: $0) }
          }
          if !text.isEmpty {
            Button {
              owner.reading = true
            } label: {
              Image(systemName: "book")
            }.accessibilityLabel("Read details").help("Read details")
              .sheet(isPresented: $owner.reading) {
                VStack {
                  Reading(text: text) { offset in
                    owner.reading = false
                    owner.view.jumpToHeading(offset)
                  }
                  Button("Done") { owner.reading = false }
                }.padding().frame(width: 500, height: 380)
              }
          }
          if owner.focused {
            owner.menu(w, row)
            References(library: w, row: row)
          }
          owner.files(w, row)
        }.buttonStyle(.borderless)
      }.frame(
        height: CGFloat(
          min(
            8,
            max(
              2, text.split(separator: "\n", maxSplits: 7, omittingEmptySubsequences: false).count))
        ) * 25
      )
      .onAppear { owner.restore(w, row) }
      .onChange(of: w.blockVisit) { owner.revealBlock(w, row) }
        .onChange(of: w.visitNumber) { if w.restoring == row.id { owner.restore(w, row) } }
      .onDisappear { owner.remember(w, row) }
    }
  }
#else
  struct Manuscript: View {
    @ObservedObject var w: AppModel
    let row: Row
    @StateObject private var owner = EditorOwner()
    @FocusState private var titleFocused: Bool
    var secondary = false
    var onFocus: (() -> Void)?
    func resolveNote(_ id: UUID) -> Note? {
      #if NOTES
        return w.item(id)
      #else
        return nil
      #endif
    }
    var journal: Bool { w.kind == .journal }
    private var prompt: String {
      #if JOURNAL
        return Calendar.current.isDateInToday(row.date)
          ? "What stayed with you today?" : "What do you remember?"
      #else
        return "Start writing…"
      #endif
    }
    var body: some View {
      VStack(alignment: .leading, spacing: 18) {
        #if NOTES
          TextField("Add title", text: w.binding(row, \.title))
            .textFieldStyle(.plain).font(
              row.title.isEmpty ? .body : .system(size: 30, weight: .bold, design: .serif)
            ).focused($titleFocused)
            .onSubmit { owner.view.window?.makeFirstResponder(owner.view) }
        #endif
        HStack(spacing: 17) {
          if !row.body.isEmpty || owner.reading {
            Button {
              guard !owner.view.hasMarkedText() else { return }
              owner.view.window?.makeFirstResponder(nil)
              owner.reading.toggle()
            } label: {
              Image(systemName: owner.reading ? "pencil" : "book")
            }.accessibilityLabel(owner.reading ? "Edit" : "Read and fold sections").help(
              "Read and fold sections")
          }
          if !owner.reading {
            if !w.query.isEmpty && !w.filter.titleOnly {
              OccurrenceControls { owner.view.navigate(w.query, backward: $0) }
            }
            owner.menu(w, row)
            References(library: w, row: row).menuStyle(.borderlessButton).menuIndicator(.hidden)
              .fixedSize()
            owner.files(w, row)
            if !secondary && w.tasksAvailable && row.revision > 0 {
              Button {
                let view = owner.view
                let text = (view.string as NSString).substring(with: view.selectedRange())
                  .trimmingCharacters(in: .whitespacesAndNewlines)
                if text.isEmpty && (journal || row.name == "Untitled note") {
                  w.error = "Select text to turn into a task."
                } else {
                  w.linkTask(text.isEmpty ? row.name : String(text.prefix(180)), from: row)
                }
              } label: {
                Label("Create task", systemImage: "checkmark.circle.badge.plus").labelStyle(
                  .iconOnly)
              }.help("Create a linked task from the selected text")
            }
          }
          Spacer(minLength: 0)
          if !row.body.isEmpty, let stats = Writing.statistics(row.body) {
            Text(stats.words == 1 ? "1 word" : "\(stats.words) words").font(.caption)
              .monospacedDigit().help(
                "\(stats.characters) characters")
          }
        }.foregroundStyle(w.kind.tint).buttonStyle(.plain).font(.system(size: 14)).controlSize(
          .regular)
        owner.suggestions(w, row)
        ZStack(alignment: .topLeading) {
          if row.body.isEmpty && !owner.reading {
            Text(prompt)
              .font(.system(size: journal ? 19 : 16, design: journal ? .serif : .default))
              .foregroundStyle(.secondary).allowsHitTesting(false)
          }
          WritingView(
            view: owner.view, bodyText: w.binding(row, \.body), focus: w.focusBody == row.id,
            journal: journal, query: w.filter.titleOnly ? "" : w.query, inputOwner: owner
          )
          .opacity(owner.reading ? 0 : 1).allowsHitTesting(!owner.reading)
          if owner.reading {
            Reading(text: row.body, resolve: resolveNote) { offset in
              owner.reading = false
              owner.view.jumpToHeading(offset)
            }
          }
        }.frame(maxHeight: .infinity)
        ImageStrip(library: w, row: row)
        if !secondary && !w.previews.isEmpty {
          Text(journal && w.dailyContext ? "Linked and completed that day" : "Linked tasks").font(
            .callout.bold()
          )
          .foregroundStyle(.secondary)
          ScrollView {
            VStack(alignment: .leading, spacing: 8) {
              ForEach(w.previews) { task in
                HStack {
                  if task.trashed {
                    Label("Task in Trash", systemImage: "trash").foregroundStyle(.secondary)
                  } else {
                    Button {
                      w.togglePreview(task, from: row)
                    } label: {
                      Image(
                        systemName: task.canceled
                          ? "xmark.circle"
                          : task.completed == nil ? "circle" : "checkmark.circle.fill"
                      )
                      .foregroundStyle(Kind.tasks.tint)
                    }.accessibilityLabel(
                      (task.completed == nil ? "Complete " : "Reopen ") + task.title
                    ).help(
                      task.historical
                        ? "Completed occurrence"
                        : task.canceled
                          ? "Canceled" : task.completed == nil ? "Complete task" : "Reopen task"
                    ).disabled(
                      !w.tasksAvailable || task.historical || task.canceled)
                    Button {
                      w.follow(EntityRef(domain: .tasks, id: task.id))
                    } label: {
                      Text(task.title.isEmpty ? "Untitled task" : task.title).lineLimit(1)
                        .strikethrough(task.completed != nil)
                    }.disabled(!w.tasksAvailable)
                  }
                  Spacer()
                }.buttonStyle(.plain)
              }
            }
          }.frame(height: min(104, CGFloat(w.previews.count) * 26))
        }
      }.disabled(row.trashed)
        .onChange(of: titleFocused) { if titleFocused { onFocus?() } }
        .onChange(of: owner.focused) { if owner.focused { onFocus?() } }
        .onChange(of: w.blockVisit) { owner.revealBlock(w, row) }
        .onChange(of: w.visitNumber) { if w.restoring == row.id { owner.restore(w, row) } }
        .onDisappear { owner.remember(w, row) }
        .onAppear {
          owner.restore(w, row)
          if w.focusTitle == row.id {
            titleFocused = true
            w.focusTitle = nil
          }
          if w.focusBody == row.id { w.focusBody = nil }
        }
    }
  }
#endif
