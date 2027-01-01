import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

private typealias ComposerState<Value> = SwiftUI.State<Value>
@MainActor struct CaptureComposer<Record: Entity>: View {
  @ObservedObject var w: Library<Record>
  let open: (Record) -> Void
  var close: (() -> Void)? = nil
  @ObservedObject private var privacy = Privacy.shared
  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL
  @Environment(\.scenePhase) private var scene
  @FocusState private var focused: Bool
  @ComposerState private var draft = CaptureDraft()
  @ComposerState private var saved: CaptureDraft?
  @ComposerState private var current: CaptureRow?
  @ComposerState private var rows = [CaptureRow]()
  @ComposerState private var inbox = [CaptureRow]()
  @ComposerState private var incoming = [CaptureRow]()
  @ComposerState private var problem: String?
  @ComposerState private var importing = false
  @ComposerState private var confirm = false
  @ComposerState private var started = false
  @ComposerState private var preview: CapturePlan?
  @ComposerState private var recognized = [String]()
  @StateObject private var completion = InputCompletionController()

  private var editing: CaptureQueue { .init(kind: w.kind, name: "editing") }
  private var pending: CaptureQueue {
    .init(kind: w.kind == .journal ? .journal : .tasks, name: "inbox")
  }
  private var routed: CaptureQueue { .init(kind: .tasks, name: w.kind.rawValue) }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      writer
      suggestions
      details
      actions
    }.padding(18)
      #if os(macOS)
        .frame(width: 510, height: 450)
      #endif
      .dropDestination(for: String.self) { strings, _ in
        guard !strings.isEmpty else { return false }
        draft.body += strings.joined(separator: "\n")
        return true
      }
      .interactiveDismissDisabled(!draft.empty && saved != draft)
      .onAppear {
        completion.configure(
          domain: w.kind, surface: w.kind == .tasks ? "capture" : "body"
        ) { references in
          w.inputOptions(references: references)
        }
        guard !started else { return }
        started = true
        start()
        focused = true
      }
      .onChange(of: draft.files) { _, files in if !files.isEmpty { draft.batch = nil } }
      .onChange(of: draft.body) { _, value in
        if !value.contains("\n") { draft.batch = nil }
      }
      .onChange(of: privacy.locked) { _, locked in
        if locked {
          attempt { try persist() }
          finish()
        }
      }
      .onChange(of: scene) { _, phase in
        if phase != .active { attempt { try persist() } } else { refresh() }
      }
      .onDisappear {
        completion.dismiss()
        do { try persist() } catch { w.error = error.localizedDescription }
      }
      .task(id: draft) {
        guard started else { return }
        do { try await Task.sleep(for: .milliseconds(240)) } catch { return }
        preview =
          w.kind != .journal && draft.destination == nil && !draft.body.isEmpty
          ? try? CapturePlan.preview(draft.body) : nil
        let line = String(draft.body.prefix { !$0.isNewline })
        if w.kind == .tasks && draft.destination == .tasks {
          recognized =
            InputPlan.read(
              line, .tasks, "capture", w.inputOptions(references: line.contains("/blocked:")))?
            .spans.map(\.text) ?? []
        } else {
          recognized = []
        }
        attempt { try persist() }
      }
      .confirmationDialog("Discard this draft?", isPresented: $confirm) {
        Button("Discard", role: .destructive) { attempt { try clear() } }
      }
      .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
        attempt {
          let file = try result.get()
          let scoped = file.startAccessingSecurityScopedResource()
          defer { if scoped { file.stopAccessingSecurityScopedResource() } }
          let handle = try FileHandle(forReadingFrom: file)
          defer { try? handle.close() }
          try draft.attach(
            try handle.read(upToCount: 32 * 1024 * 1024 + 1) ?? Data(), file.lastPathComponent)
        }
      }
  }
  @ViewBuilder private var header: some View {
    HStack {
      HaruButton("Close") {
        attempt {
          try persist()
          finish()
        }
      }.keyboardShortcut(.cancelAction)
      Spacer()
      if current != nil && saved == draft {
        Text("Draft saved").font(.caption).foregroundStyle(.secondary)
      }
      HaruActionPopover {
        Section("Unfinished") { entries(rows, editing) }
        Section(w.kind == .journal ? "Private inbox" : "Inbox") { entries(inbox, pending) }
        Section("Sent to " + w.kind.rawValue) { entries(incoming, routed) }
        if !draft.empty { HaruButton("Discard draft", role: .destructive) { confirm = true } }
      } label: {
        Label("Drafts (\(rows.count+inbox.count+incoming.count))", systemImage: "tray")
      }
      .haruTooltip(String(localized: "Drafts (\(rows.count+inbox.count+incoming.count))"))
    }
    HaruSegmentedControl<Kind?>(
      segments: [.init(nil, title: w.kind == .journal ? "Private inbox" : "Inbox")]
        + (w.kind == .journal ? [] : [.init(Kind.tasks, title: "Task"), .init(Kind.notes, title: "Note")])
        + [.init(Kind.journal, title: "Journal")],
      selection: $draft.destination,
      expand: true
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel("Save to")
    .onChange(of: draft.destination) { _, target in
      if target != w.kind {
        draft.append = nil
        draft.revision = nil
      }
      if target != .tasks {
        draft.parse = false
        draft.batch = nil
      }
    }
  }
  @ViewBuilder private var writer: some View {
    CaptureBodyEditor(text: $draft.body, completion: completion)
      .accessibilityLabel("Text to capture")
      .frame(minHeight: 92)
      .overlay(alignment: .topLeading) {
        if draft.body.isEmpty {
          Text("What’s on your mind?").foregroundStyle(.secondary).padding(6).allowsHitTesting(
            false)
        }
      }
  }
  @ViewBuilder private var suggestions: some View {
    if let preview, w.kind != .journal, draft.destination == nil {
      HaruButton(verbatim: "Suggested · " + preview.suggestion.rawValue) {
        draft.destination = preview.suggestion
      }.font(.caption)
    }
    if draft.destination == w.kind && draft.append == nil && draft.batch != true
      && draft.title.isEmpty
    {
      if w.kind == .tasks && (!recognized.isEmpty || draft.parse) {
        Toggle("Apply task details", isOn: $draft.parse).font(.callout)
      }
    }
    if draft.destination != nil && draft.destination != w.kind {
      Text(
        "Continue in Haru " + (draft.destination?.rawValue ?? "")
          + ". This draft stays in shared storage until received."
      ).font(.caption).foregroundStyle(.secondary)
    }
  }
  @ViewBuilder private var details: some View {
    if !draft.files.isEmpty {
      ScrollView(.horizontal) {
        HStack {
          ForEach(draft.files.keys.sorted(), id: \.self) { name in
            HaruActionPopover {
              HaruButton("Extract text") { extract(name) }
              HaruButton("Remove", role: .destructive) { draft.files[name] = nil }
            } label: {
              Label(name, systemImage: "paperclip")
            }
            .haruTooltip(name)
          }
        }
      }.fixedSize(horizontal: false, vertical: true)
    }
    DisclosureGroup("Details") {
      if draft.destination == .tasks && draft.append == nil && draft.files.isEmpty
        && draft.title.isEmpty && draft.body.contains("\n")
      {
        Toggle(
          "One task per line",
          isOn: Binding(
            get: { draft.batch == true },
            set: {
              draft.batch = $0
              draft.parse = false
            }))
      }
      if draft.destination == w.kind {
        let appendOptions: [HaruSelectionOption<UUID?>] =
          [HaruSelectionOption(id: nil, title: "New " + w.kind.singular, systemImage: "plus")]
          + w.items.filter { !$0.trashed }.map { item in
            let snippet = String(item.body.prefix(22)).trimmingCharacters(in: .whitespacesAndNewlines)
            return HaruSelectionOption(
              id: Optional(item.id),
              title: item.name.isEmpty ? "Untitled" : item.name,
              subtitle: snippet.isEmpty ? nil : snippet
            )
          }
        HaruPropertyRow(label: "Append to", labelWidth: 80) {
          HaruSelect(
            label: "Append to",
            selection: draft.append,
            options: appendOptions,
            variant: .subtle,
            scale: .compact,
            searchable: appendOptions.count > 6,
            popoverID: "capture-append-to",
            expand: true
          ) { id in
            draft.append = id
            draft.revision = w.item(id)?.revision
            if id != nil {
              draft.parse = false
              draft.batch = nil
            } else {
              draft.prepend = nil
            }
          }
        }
      }
      if draft.append != nil {
        Toggle(
          "Insert at beginning",
          isOn: Binding(get: { draft.prepend == true }, set: { draft.prepend = $0 }))
      }
      if draft.append == nil && draft.destination != .journal && !draft.parse && draft.batch != true
      {
        TextField("Optional title", text: $draft.title)
      }
      TextField("Source URL", text: $draft.url)
    }
    if let problem { Text(problem).foregroundStyle(HaruColors.validationError).font(.caption).textSelection(.enabled) }
  }
  @ViewBuilder private var actions: some View {
    HStack {
      VoiceAttachment { bytes, transcript in
        try draft.attach(bytes, "Voice.m4a")
        if !transcript.isEmpty { draft.body += (draft.body.isEmpty ? "" : "\n") + transcript }
      }.labelStyle(.iconOnly)
      HaruButton("Attach", systemImage: "paperclip") { importing = true }.labelStyle(.iconOnly)
      #if os(iOS)
        MobileCapture(
          insert: { data, name in attempt { try draft.attach(data, name) } },
          failed: { problem = $0 }
        ).labelStyle(.iconOnly)
      #endif
      HaruActionPopover {
        HaruButton("Quick thought") { draft.destination = nil }
        HaruButton("New draft") {
          attempt {
            try persist()
            try clear(remove: false)
          }
        }
        HaruButton("Meeting notes") {
          draft.destination = w.kind == .journal ? .journal : .notes
          draft.body += "Meeting\n\nDecisions\n\nNext steps\n"
        }
        if w.kind != .journal {
          HaruButton("Follow up tomorrow") {
            draft.destination = .tasks
            draft.body += "Tomorrow "
            draft.parse = true
          }
        }
        if w.kind == .journal {
          HaruButton("Add a moment today") {
            let today = w.items.compactMap { $0 as? Entry }.filter {
              !$0.trashed && Calendar.current.isDateInToday($0.date)
            }.max { $0.modified < $1.modified }
            draft.destination = .journal
            draft.append = today?.id
            draft.revision = today?.revision
            draft.body = Date().formatted(date: .omitted, time: .shortened) + "  " + draft.body
          }
        }
        HaruButton("Reflection") {
          draft.destination = .journal
          draft.body += "What stood out today?\n"
        }
        #if os(macOS)
          HaruButton("Insert clipboard text") {
            if let text = NSPasteboard.general.string(forType: .string) { draft.body += text }
          }
        #endif
      } label: {
        Label("Presets", systemImage: "wand.and.stars").labelStyle(.iconOnly)
      }
      .haruTooltip(String(localized: "Presets"))
      Spacer()
      HaruButton("Save & New", systemImage: "plus.square.on.square") { save(true) }
        #if os(iOS)
          .labelStyle(.iconOnly)
        #endif
        .keyboardShortcut(.return, modifiers: [.command, .shift])
        .disabled(!draft.valid)
      HaruButton(
        draft.destination != nil && draft.destination != w.kind
          ? "Continue" : draft.append == nil ? "Save" : "Append"
      ) { save(false) }
      .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent).disabled(
        !draft.valid)
    }
  }
  private func entries(_ items: [CaptureRow], _ queue: CaptureQueue) -> some View {
    ForEach(items) { item in
      HaruButton(verbatim: item.preview.isEmpty ? "Attachment or untitled draft" : item.preview) {
        attempt { try load(item, queue) }
      }
    }
  }
  private func finish() { if let close { close() } else { dismiss() } }
  private func attempt(_ work: () throws -> Void) {
    do { try work() } catch { problem = error.localizedDescription }
  }
  private func refresh() {
    attempt { rows = try editing.list() }
    attempt { inbox = try pending.list() }
    attempt { incoming = try routed.list() }
  }
  private func start() {
    guard !privacy.locked else { return }
    draft.destination = w.kind
    #if HARU_APP_GROUPS && !HARU_LIVE_TEST
      if let queue = ShareInbox(app: w.kind.rawValue) {
        attempt {
          for file in try queue.pending() {
            guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else {
              continue
            }
            if !(try editing.list()).contains(where: { $0.id == id }) {
              let content=try queue.read(file)
              let shared = CaptureDraft(id:id,body:content.text,url:content.source,files:content.files,destination:w.kind)
              _ = try editing.save(shared)
            }
            try FileManager.default.removeItem(at: file)
          }
        }
      }
    #endif
    refresh()
    if let first = incoming.first {
      attempt { try load(first, routed) }
    } else if let first = rows.first {
      attempt { try load(first, editing) }
    }
  }
  private func load(_ item: CaptureRow, _ source: CaptureQueue) throws {
    if source == editing && current?.id == item.id { return }
    try persist()
    var value = try source.read(item)
    if source == routed {
      value.destination = w.kind
      if w.kind == .journal && !value.title.isEmpty {
        value.body = value.title + "\n" + value.body
        value.title = ""
      }
    }
    if source == editing {
      current = item
    } else if source.store == editing.store {
      current = try editing.save(value, replacing: item)
    } else {
      let local: CaptureRow
      if let existing = try editing.list().first(where: { $0.id == value.id }) {
        guard try editing.read(existing) == value else {
          throw LibraryProtection.Failure(
            "Another copy was edited. Review the unfinished draft first.")
        }
        local = existing
      } else {
        local = try editing.save(value)
      }
      current = local
      draft = value
      saved = value
      try source.remove(item)
    }
    draft = value
    saved = value
    problem = nil
    focused = true
    refresh()
  }
  private func persist() throws {
    guard saved != draft else { return }
    if draft.empty {
      if let current {
        try editing.remove(current)
        self.current = nil
      }
      saved = nil
      return
    }
    current = try editing.save(draft, replacing: current)
    saved = draft
    rows = try editing.list()
  }
  private func clear(remove: Bool = true) throws {
    if remove, let current { try editing.remove(current) }
    current = nil
    saved = nil
    draft = CaptureDraft(destination: w.kind)
    preview = nil
    problem = nil
    focused = true
    refresh()
  }
  private func save(_ more: Bool) {
    problem = nil
    attempt {
      guard !privacy.locked else { throw CocoaError(.fileWriteNoPermission) }
      try persist()
      if draft.destination == w.kind {
        guard !w.hasDrafts else {
          throw LibraryProtection.Failure("Finish saving your current edits before capturing.")
        }
        let item = try draft.commit(w.kind, as: Record.self)
        try clear()
        w.reload()
        if !more {
          finish()
          open(item)
        }
      } else {
        guard w.kind != .journal || draft.destination == nil else {
          throw CocoaError(.fileWriteNoPermission)
        }
        let target = draft.destination
        if let target, !target.isInstalled {
          throw LibraryProtection.Failure(
            "Haru " + target.rawValue + " is unavailable. Your draft is saved here.")
        }
        let queue = target.map { CaptureQueue(kind: .tasks, name: $0.rawValue) } ?? pending
        let moving = queue.store == editing.store
        if !moving, let prior = try queue.list().first(where: { $0.id == draft.id }) {
          guard try queue.read(prior) == draft else {
            throw LibraryProtection.Failure(
              "A different version is queued. Review that draft first.")
          }
        } else {
          _ = try queue.save(draft, replacing: moving ? current : nil)
        }
        try clear(remove: !moving)
        if !more, let target, let url = URL(string: target.scheme + "://capture") {
          openURL(url) { success in
            if !success {
              w.error =
                "Draft queued. Open Quick Capture in Haru " + target.rawValue + " to finish."
            }
          }
        }
        if !more { finish() }
      }
    }
  }
  private func extract(_ name: String) {
    guard let data = draft.files[name] else { return }
    let id = draft.id
    Task {
      do {
        let text = try await Task.detached { try TextRecognition.extract(data) }.value
        guard draft.id == id, !privacy.locked else { return }
        draft.body += (draft.body.isEmpty ? "" : "\n") + text
      } catch { problem = error.localizedDescription }
    }
  }
}

#if os(macOS)
private struct CaptureBodyEditor: NSViewRepresentable {
  @Binding var text: String
  let completion: InputCompletionController

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.borderType = .noBorder
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = false
    scroll.autohidesScrollers = true
    let view = NSTextView()
    view.delegate = context.coordinator
    view.isRichText = false
    view.importsGraphics = false
    view.allowsUndo = true
    view.drawsBackground = false
    view.font = .systemFont(ofSize: NSFont.systemFontSize)
    view.textColor = .labelColor
    view.textContainerInset = NSSize(width: 0, height: 6)
    view.isVerticallyResizable = true
    view.isHorizontallyResizable = false
    view.autoresizingMask = [.width]
    view.minSize = .zero
    view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    view.textContainer?.widthTracksTextView = true
    view.textContainer?.containerSize = NSSize(width: max(1, scroll.contentSize.width), height: .greatestFiniteMagnitude)
    view.string = text
    scroll.documentView = view
    context.coordinator.textView = view
    return scroll
  }

  func updateNSView(_ scroll: NSScrollView, context: Context) {
    context.coordinator.parent = self
    guard let view = scroll.documentView as? NSTextView else { return }
    if view.string != text && !view.hasMarkedText() {
      view.string = text
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
    guard let width = proposal.width, width > 0,
      let view = nsView.documentView as? NSTextView,
      let layout = view.layoutManager, let container = view.textContainer
    else { return nil }
    container.containerSize = NSSize(width: max(1, width - view.textContainerInset.width * 2),
      height: .greatestFiniteMagnitude)
    layout.ensureLayout(for: container)
    let used = layout.usedRect(for: container)
    let height = ceil(used.height + view.textContainerInset.height * 2 + 2)
    return CGSize(width: width, height: max(92, min(220, height)))
  }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: CaptureBodyEditor
    weak var textView: NSTextView?
    private var observers: [NSObjectProtocol] = []

    init(_ parent: CaptureBodyEditor) { self.parent = parent }

    deinit {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func adapter() -> TaskTitleEditorAdapter {
      TaskTitleEditorAdapter(
        snapshot: { [weak self] in
          guard let view = self?.textView else { return nil }
          return TaskTitleEditorSnapshot(
            text: view.string, selection: view.selectedRange(), isComposing: view.hasMarkedText())
        },
        replace: { [weak self] range, replacement in
          guard let self, let view = self.textView, let storage = view.textStorage,
            range.location != NSNotFound, NSMaxRange(range) <= storage.length,
            view.shouldChangeText(in: range, replacementString: replacement)
          else { return false }
          storage.replaceCharacters(in: range, with: replacement)
          view.didChangeText()
          view.setSelectedRange(NSRange(location: range.location + (replacement as NSString).length, length: 0))
          self.parent.text = view.string
          return true
        },
        undoManager: { [weak self] in self?.textView?.undoManager }
      )
    }

    private func notifyViewport(_ view: NSTextView) {
      parent.completion.titleFieldViewportDidChange(
        anchorRect: TaskTitleField.caretAnchorRect(in: view), in: view)
    }

    private func installObservers(for view: NSTextView) {
      guard view.window != nil, observers.isEmpty else { return }
      let center = NotificationCenter.default
      if let window = view.window {
        observers.append(
          center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) {
            [weak self, weak view] _ in
            MainActor.assumeIsolated {
              guard let self, let view else { return }
              self.notifyViewport(view)
            }
          })
      }
      var seen = Set<ObjectIdentifier>()
      var ancestor: NSView? = view
      while let current = ancestor {
        ancestor = current.superview
        guard let clip = (current as? NSScrollView)?.contentView ?? (current as? NSClipView),
          seen.insert(ObjectIdentifier(clip)).inserted else { continue }
        clip.postsBoundsChangedNotifications = true
        observers.append(
          center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) {
            [weak self, weak view] _ in
            MainActor.assumeIsolated {
              guard let self, let view else { return }
              self.notifyViewport(view)
            }
          })
      }
      view.postsFrameChangedNotifications = true
      observers.append(
        center.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main) {
          [weak self, weak view] _ in
          MainActor.assumeIsolated {
            guard let self, let view else { return }
            self.notifyViewport(view)
          }
        })
    }

    private func removeObservers() {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
      observers.removeAll()
    }

    func textDidBeginEditing(_ notification: Notification) {
      if let view = notification.object as? NSTextView {
        textView = view
        installObservers(for: view)
      }
    }

    func textDidEndEditing(_ notification: Notification) {
      removeObservers()
      parent.completion.titleFieldDidEndEditing()
    }

    func textDidChange(_ notification: Notification) {
      guard let view = notification.object as? NSTextView else { return }
      textView = view
      installObservers(for: view)
      let composing = view.hasMarkedText()
      if !composing { parent.text = view.string }
      parent.completion.titleFieldDidChange(
        text: view.string,
        selection: view.selectedRange(),
        isComposing: composing,
        anchorRect: TaskTitleField.caretAnchorRect(in: view),
        in: view,
        editor: adapter()
      )
    }

    func textViewDidChangeSelection(_ notification: Notification) {
      guard let view = notification.object as? NSTextView else { return }
      parent.completion.titleFieldSelectionDidChange(
        text: view.string, selection: view.selectedRange(), isComposing: view.hasMarkedText())
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch commandSelector {
      case #selector(NSResponder.moveUp(_:)):
        return parent.completion.titleFieldHandleKey(.up)
      case #selector(NSResponder.moveDown(_:)):
        return parent.completion.titleFieldHandleKey(.down)
      case #selector(NSResponder.insertTab(_:)):
        return parent.completion.titleFieldHandleKey(.tab)
      case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)):
        return parent.completion.titleFieldHandleKey(.enter)
      case #selector(NSResponder.cancelOperation(_:)):
        return parent.completion.titleFieldHandleKey(.escape)
      default:
        return false
      }
    }
  }
}
#else
private struct CaptureBodyEditor: UIViewRepresentable {
  @Binding var text: String
  let completion: InputCompletionController

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.delegate = context.coordinator
    view.backgroundColor = .clear
    view.font = .preferredFont(forTextStyle: .body)
    view.textColor = .label
    view.isScrollEnabled = true
    view.textContainerInset = UIEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)
    view.text = text
    return view
  }

  func updateUIView(_ view: UITextView, context: Context) {
    context.coordinator.parent = self
    if view.markedTextRange == nil && view.text != text {
      view.text = text
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
    guard let width = proposal.width, width > 0 else { return nil }
    let height = ceil(uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
    return CGSize(width: width, height: max(92, min(220, height)))
  }

  @MainActor final class Coordinator: NSObject, UITextViewDelegate {
    var parent: CaptureBodyEditor
    private var observers: [NSObjectProtocol] = []

    init(_ parent: CaptureBodyEditor) { self.parent = parent }

    deinit {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func adapter(for view: UITextView) -> TaskTitleEditorAdapter {
      TaskTitleEditorAdapter(
        snapshot: { [weak view] in
          guard let view else { return nil }
          return TaskTitleEditorSnapshot(
            text: view.text ?? "", selection: view.selectedRange,
            isComposing: view.markedTextRange != nil)
        },
        replace: { [weak self, weak view] range, replacement in
          guard let self, let view, let current = view.text as NSString?,
            range.location != NSNotFound, NSMaxRange(range) <= current.length else { return false }
          if let start = view.position(from: view.beginningOfDocument, offset: range.location),
            let end = view.position(from: start, offset: range.length),
            let textRange = view.textRange(from: start, to: end)
          {
            view.replace(textRange, withText: replacement)
          } else {
            view.text = current.replacingCharacters(in: range, with: replacement)
          }
          view.selectedRange = NSRange(
            location: range.location + (replacement as NSString).length, length: 0)
          self.parent.text = view.text
          return true
        },
        undoManager: { [weak view] in view?.undoManager }
      )
    }

    private func notifyViewport(_ view: UITextView) {
      let caret = view.selectedTextRange.map { view.caretRect(for: $0.start) }
        ?? CGRect(x: 0, y: 0, width: 1, height: 24)
      parent.completion.titleFieldViewportDidChange(anchorRect: caret, in: view)
    }

    private func installObservers(for view: UITextView) {
      removeObservers()
      let center = NotificationCenter.default
      observers.append(
        center.addObserver(forName: UIResponder.keyboardDidChangeFrameNotification, object: nil, queue: .main) {
          [weak self, weak view] _ in
          MainActor.assumeIsolated {
            guard let self, let view else { return }
            self.notifyViewport(view)
          }
        })
      observers.append(
        center.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) {
          [weak self, weak view] _ in
          MainActor.assumeIsolated {
            guard let self, let view else { return }
            self.notifyViewport(view)
          }
        })
    }

    private func removeObservers() {
      for observer in observers { NotificationCenter.default.removeObserver(observer) }
      observers.removeAll()
    }

    func textViewDidBeginEditing(_ view: UITextView) {
      installObservers(for: view)
    }

    func textViewDidEndEditing(_ view: UITextView) {
      removeObservers()
      parent.completion.titleFieldDidEndEditing()
    }

    func textViewDidChange(_ view: UITextView) {
      let composing = view.markedTextRange != nil
      if !composing { parent.text = view.text }
      let caret = view.selectedTextRange.map { view.caretRect(for: $0.start) }
        ?? CGRect(x: 0, y: 0, width: 1, height: 24)
      parent.completion.titleFieldDidChange(
        text: view.text, selection: view.selectedRange, isComposing: composing,
        anchorRect: caret, in: view, editor: adapter(for: view))
    }

    func textView(_ view: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
      guard view.markedTextRange == nil else { return true }
      if text == "\n", parent.completion.titleFieldHandleKey(.enter) { return false }
      if text == "\t", parent.completion.titleFieldHandleKey(.tab) { return false }
      return true
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
      guard let view = scrollView as? UITextView else { return }
      notifyViewport(view)
    }

    func textViewDidChangeSelection(_ view: UITextView) {
      parent.completion.titleFieldSelectionDidChange(
        text: view.text, selection: view.selectedRange,
        isComposing: view.markedTextRange != nil)
    }
  }
}
#endif
