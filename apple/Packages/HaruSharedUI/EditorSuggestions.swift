import SwiftUI

// The catalog and privacy filtering live in haru-input. Resolve structural
// commands through the same actions used by the formatting controls.
private extension InputOption {
  var style: WritingAction? {
    guard kind == "command", id == "body" || insert?.isEmpty == false else { return nil }
    return WritingAction.block(alias: id, insertion: insert)
  }

  var symbol: String {
    if let style { return style.symbol }
    switch kind == "command" ? id : kind {
    case "collapse": return "chevron.up.chevron.down"
    case "tag", "label": return "number"
    case "destination": return "folder"
    case "person": return "at"
    case "date": return "calendar"
    case "prompt": return "questionmark.bubble"
    case "gratitude": return "heart"
    case "reflection": return "book"
    case "mood": return "face.smiling"
    case "task": return "checkmark.circle"
    case "note": return "doc.text"
    case "journal": return "book.closed"
    case "equation", "latex": return "function"
    case "mermaid": return "point.3.connected.trianglepath.dotted"
    case "draw": return "pencil.tip"
    case "subtask": return "list.bullet.indent"
    case "labels": return "tag"
    case "footnote": return "text.append"
    case "media": return "photo"
    case "file": return "paperclip"
    case "audio": return "waveform"
    case "template": return "doc.on.doc"
    default: return "link"
    }
  }

  func edit(_ body: String, range: NSRange) -> Writing.Edit? {
    guard let insert else { return nil }
    if let style {
      return Writing.edit("slash." + style.command, text: body, selection: range, label: style.marker)
    }
    return Writing.edit("template", text: body, selection: range, label: insert)
  }
}

@MainActor final class EditorSuggestions {
  private struct Session {
    let body: String
    let caret: NSRange
    let range: NSRange
    let items: [InputOption]
    var index = 0
  }

  private var session: Session?

  // The catalog uses "tag" as the storage kind for both labels and tags.
  // Only expose the vocabulary and actions supported by this editor.
  enum Classification {
    case labels, tags
    var command: String { self == .labels ? "label" : "tag" }
    var title: String { self == .labels ? "Label" : "Tag" }
    var symbol: String { self == .labels ? "tag" : "number" }
  }
  static func classification(for domain: Kind) -> Classification {
    switch domain {
    case .tasks: return .labels
    case .notes, .journal: return .tags
    }
  }

  private struct Token {
    let marker: String
    let start: Int
    var end: Int
  }
  private var token: Token?
  private var awaitingEdit = false

  // Called only for accepted native edits. A deletion can shorten a live
  // query, but can never start a new one by exposing old punctuation.
  func willEdit(_ range: NSRange, replacement: String) {
    guard range.location != NSNotFound else { dismiss(); return }
    let end = range.location + replacement.utf16.count
    if replacement == "/" || replacement == "#" || replacement == "@" || replacement == "~" || replacement == "[[" {
      dismiss()
      token = Token(marker: replacement, start: range.location, end: end)
    } else if replacement == "[", range.location > 0,
      let text = textAtCaret?()?.0 ?? selection().map({ $0.0 as NSString }),
      range.location <= text.length, text.character(at: range.location - 1) == 91 {
      dismiss()
      token = Token(marker: "[[", start: range.location - 1, end: end)
    } else if let active = token, NSMaxRange(range) == active.end,
      range.location >= active.start + active.marker.utf16.count,
      !replacement.contains(where: \.isWhitespace) {
      token?.end = end
    } else {
      if token != nil { dismiss() }
      return
    }
    awaitingEdit = true
  }
  private var create: ((String) -> Void)?
  private weak var layoutManager: NSTextLayoutManager?
  private var tinted: NSRange?

  func createTask() {
    guard let (body, range) = selection(), range.length > 0,
      NSMaxRange(range) <= body.utf16.count else { return }
    let title = (body as NSString).substring(with: range)
      .replacingOccurrences(of: "\u{fffc}", with: "")
      .split(whereSeparator: { $0.isNewline }).joined(separator: " ")
      .trimmingCharacters(in: .whitespaces)
    if !title.isEmpty { create?(title) }
  }

  // Rendering attributes never enter the document, typing style or undo history.
  private func tint(_ next: NSRange?, in layout: NSTextLayoutManager?) {
    guard next != tinted || layoutManager !== layout else { return }
    func paint(_ range: NSRange, _ manager: NSTextLayoutManager?, add: Bool) {
      guard let manager, let content = manager.textContentManager,
        let start = content.location(content.documentRange.location, offsetBy: range.location),
        let end = content.location(start, offsetBy: min(range.length, content.offset(from: start, to: content.documentRange.endLocation))),
        let text = NSTextRange(location: start, end: end) else { return }
      if add {
        manager.addRenderingAttribute(.foregroundColor, value: PlatformColor.systemBlue, for: text)
        manager.addRenderingAttribute(.backgroundColor, value: PlatformColor.systemBlue.withAlphaComponent(0.10), for: text)
      } else {
        manager.removeRenderingAttribute(.foregroundColor, for: text)
        manager.removeRenderingAttribute(.backgroundColor, for: text)
      }
    }
    if let tinted { paint(tinted, layoutManager, add: false) }
    layoutManager = layout
    tinted = next
    if let next { paint(next, layout, add: true) }
  }
  private var record: UUID?
  private var domain = Kind.notes
  private var candidates: (Bool) -> [InputOption] = { _ in [] }
  private var templates: () -> [CollectionRecord] = { [] }
  private var current: (String) -> Bool = { _ in false }
  private var classify: (InputOption, NSRange) -> Void = { _, _ in }
  var selection: () -> (String, NSRange)? = { nil }
  var textAtCaret: (() -> (NSString, NSRange)?)?
  weak var storage: NSTextStorage?
  var apply: (Writing.Edit) -> Void = { _ in }
  var removeRange: ((NSRange) -> Void)?
  var embedRequest: ((Kind, NSRange) -> Void)?
  var insertRich: ((NSRange, WritingAction?, String) -> Void)?
  var insertCommand: ((String, NSRange) -> Void)?
  var attachFileRequest: ((NSRange) -> Void)?
  var recordAudioRequest: ((NSRange) -> Void)?
  var extraCommands: [(id: String, title: String, perform: () -> Void)] = []
  var position: (() -> Void)?
  private var pending: Task<Void, Never>?
  #if os(macOS)
    var hasVisibleSuggestions: Bool { session != nil }
    private var panel: SuggestionPanel?
  #endif
  private var host: SuggestionSurface?

  func configure<R: Entity>(_ library: Library<R>, id: UUID?) {
    if record != id || domain != library.kind { dismiss() }
    record = id
    domain = library.kind
    create = { [weak library] title in
      guard let library, let libraryModel = library as? AppModel,
        let row = libraryModel.item(id), !row.trashed else { return }
      #if TASKS
        _ = libraryModel.commitInlineSubtask(title, under: row)
      #else
        guard libraryModel.tasksAvailable else {
          libraryModel.error = "Open Haru Tasks to enable linked tasks."
          return
        }
        libraryModel.linkTask(title, from: row)
      #endif
    }
    candidates = { [weak library] in library?.inputOptions(excluding: id, references: $0) ?? [] }
    templates = { [weak library] in library?.catalog.groups(.template) ?? [] }
    // Project descriptions have no task row. valid(_:) checks the live editor text.
    guard let id else {
      current = { _ in true }
      return
    }
    current = { [weak library] body in
      guard let row = library?.item(id), !row.trashed else { return false }
      return row.body.utf8.elementsEqual(body.utf8)
    }
    classify = { [weak library] item, _ in
      guard let library, var row = library.item(id), !row.trashed else { return }
      if item.kind == "tag" {
        row.tagIDs = Array(Set((row.tagIDs ?? []) + [item.id])).sorted()
      } else {
        row.collectionID = item.id
        row.clearLegacyGroup()
      }
      library.save(row)
    }
  }

  func dismiss() {
    token = nil
    awaitingEdit = false
    pending?.cancel()
    pending = nil
    session = nil
    tint(nil, in: nil)
    #if os(macOS)
      if let panel {
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
      }
      panel = nil
    #else
      host?.removeFromSuperview()
    #endif
    host = nil
  }

  func validate() {
    guard let token, !awaitingEdit else { return }
    let caret = textAtCaret?()?.1 ?? selection()?.1
    if caret != NSRange(location: token.end, length: 0) { dismiss() }
  }

  private func valid(_ session: Session) -> Bool {
    guard let (body, caret) = selection(), caret == session.caret else { return false }
    return body.utf8.elementsEqual(session.body.utf8)
  }

  func changed() {
    guard let token else { return }
    guard awaitingEdit else { dismiss(); return }
    awaitingEdit = false
    pending?.cancel()
    pending = nil
    // Check the native backing string before bridging a full document to
    // Swift or reading the library. Only a live trigger needs a snapshot.
    let context: (NSString, NSRange)?
    if let textAtCaret { context = textAtCaret() }
    else { context = selection().map { ($0.0 as NSString, $0.1) } }
    guard let (text, caret) = context, caret.length == 0, caret.location > 0,
      caret.location <= text.length else { dismiss(); return }
    let length = token.end - token.start
    guard caret.location == token.end, length <= 256 else { dismiss(); return }
    let fragment = text.substring(with: NSRange(location: token.start, length: length))
    guard fragment.hasPrefix(token.marker), !fragment.contains(where: \.isWhitespace) else { dismiss(); return }
    if let storage, caret.location <= storage.length {
      let index = caret.location - 1
      if storage.attribute(RichRun.key("fence"), at: index, effectiveRange: nil) != nil ||
        storage.attribute(RichRun.key("code"), at: index, effectiveRange: nil) != nil ||
        storage.attribute(RichRun.key("url"), at: index, effectiveRange: nil) != nil {
        dismiss()
        return
      }
    }
    let domain = domain
    if token.marker == "/" {
      let prefixStart = max(0, token.start - 256)
      let prefix = text.substring(with: NSRange(location: prefixStart, length: token.start - prefixStart))
      let word = prefix.reversed().prefix { !$0.isWhitespace }
      guard !String(word.reversed()).contains(":/"), word.first != ":",
        let (body, _) = selection() else { dismiss(); return }
      let query = fragment.dropFirst().lowercased()
      // Ask the catalog about the token alone. The surrounding paragraph can
      // contain rich headings, links, emoji or an unrelated earlier slash.
      let basePlan = InputPlan.read("/" + query, domain, "body", [])
      let start = token.start
      let merged = augmentSlashCommands(basePlan?.matches ?? [], query: query, domain: domain)
      if merged.isEmpty {
        dismiss()
      } else {
        show(matches: merged, start: start, length: length, body: body, caret: caret)
      }
    } else {
      if token.marker == "#" && record == nil { dismiss(); return }
      if session != nil {
        session = nil
        #if os(macOS)
        panel?.orderOut(nil)
        #else
        host?.isHidden = true
        #endif
      }
      tint(NSRange(location: token.start, length: length), in: layoutManager)
      pending = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(20))
        guard !Task.isCancelled, let (body, currentCaret) = self?.selection(), currentCaret == caret,
          let options = self?.candidates(token.marker == "@" || token.marker == "[[") else { return }
        let work = Task.detached(priority: .userInitiated) {
          InputPlan.read(body, domain, "body", options, caret: caret.location)
        }
        let plan = await work.value
        guard !Task.isCancelled else { return }
        if let plan, plan.start == token.start, plan.length == length, !plan.matches.isEmpty {
          self?.show(plan, body, caret)
        } else {
          self?.dismiss()
        }
      }
    }
  }

  private func show(_ plan: InputPlan?, _ body: String, _ caret: NSRange) {
    guard let plan, !plan.matches.isEmpty, let start = plan.start, let length = plan.length else { return }
    show(matches: plan.matches, start: start, length: length, body: body, caret: caret)
  }

  private func show(matches: [InputOption], start: Int, length: Int, body: String, caret: NSRange) {
    let matches = record == nil ? matches.filter { item in
      item.kind != "tag" && item.kind != "destination"
        && !(item.kind == "command" && ["file", "audio", "task", "note", "journal", "label"].contains(item.id))
    } : matches
    guard !matches.isEmpty else { dismiss(); return }
    let next = Session(body: body, caret: caret, range: NSRange(location: start, length: length), items: matches)
    guard valid(next) else { dismiss(); return }
    session = next
    host?.isHidden = false
    position?()
  }

  func handle(_ key: SuggestionKey) -> Bool {
    if case .cancel = key, token != nil {
      dismiss()
      return true
    }
    guard let active = session else { return false }
    guard valid(active) else { dismiss(); return false }
    switch key {
    case .cancel: dismiss()
    case .accept: commit(active.index)
    case .up, .down:
      let count = active.items.count
      session?.index = (active.index + (key == .up ? count - 1 : 1)) % count
      position?()
    }
    return true
  }

  private func commit(_ index: Int) {
    guard let active = session, valid(active),
      active.items.indices.contains(index) else { dismiss(); return }
    let item = active.items[index]
    dismiss()
    if item.kind == "command" {
      if let action = extraCommands.first(where: { $0.id == item.id }) {
        removeRange?(active.range)
        action.perform()
        return
      }
      if item.id == "task" {
        embedRequest?(.tasks, active.range)
        return
      }
      if item.id == "note" {
        embedRequest?(.notes, active.range)
        return
      }
      if item.id == "journal" {
        embedRequest?(.journal, active.range)
        return
      }
      if item.id == "file" || item.id == "media" {
        attachFileRequest?(active.range)
        return
      }
      if item.id == "audio" {
        recordAudioRequest?(active.range)
        return
      }
      if ["equation", "latex", "mermaid", "date"].contains(item.id) {
        insertCommand?(item.id == "equation" ? "latex" : item.id, active.range)
        return
      }
      if item.id == "footnote" || item.id == "collapse" {
        insertCommand?(item.id, active.range)
        return
      }
    }
    if item.kind == "tag" || item.kind == "destination" {
      // Remove trigger text through the editor's semantic transaction so richRuns
      // and embed offsets remain exact, then apply the metadata classification.
      removeRange?(active.range)
      classify(item, active.range)
    } else if let insertRich, let insert = item.insert {
      insertRich(active.range, item.style, insert)
    } else if let edit = item.edit(active.body, range: active.range) {
      apply(edit)
    } else { return }
    if item.kind == "command", ["reference", "label", "tag"].contains(item.id), let insert = item.insert {
      willEdit(active.range, replacement: insert)
      changed()
    }
  }

  #if os(macOS)
    func present(_ view: NSTextView, caretRect: @autoclosure () -> NSRect?) {
      guard session != nil, let window = view.window, let parent = window.contentView else { return }
      tint(session?.range, in: view.textLayoutManager)
      // Read the editor's insertion segment directly. Asking the input method
      // for a screen rect during textDidChange can trigger another layout.
      guard let rect = caretRect() else { dismiss(); return }
      let caret = parent.convert(rect, from: view)
      guard parent.convert(view.visibleRect, from: view).intersects(caret.insetBy(dx: -1, dy: 0))
      else { dismiss(); return }
      layout(caret, in: parent.bounds, flipped: parent.isFlipped) { menu, frame in
        let windowRect = parent.convert(frame, to: nil)
        let screenRect = window.convertToScreen(windowRect)
        if let panel, let host {
          if panel.frame != screenRect { panel.setFrame(screenRect, display: false) }
          host.update(menu)
          if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
          }
          if !panel.isVisible { panel.orderFront(nil) }
        } else {
          let overlay = SuggestionSurface(frame: CGRect(origin: .zero, size: frame.size))
          overlay.update(menu)
          let floating = SuggestionPanel(
            contentRect: screenRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
          floating.isOpaque = false
          floating.backgroundColor = .clear
          floating.hasShadow = true
          floating.level = .popUpMenu
          floating.isReleasedWhenClosed = false
          floating.hidesOnDeactivate = true
          floating.contentView = overlay
          window.addChildWindow(floating, ordered: .above)
          floating.orderFront(nil)
          host = overlay
          panel = floating
        }
      }
    }
  #else
    func present(_ view: UITextView) {
      guard session != nil, let window = view.window, let range = view.selectedTextRange else { return }
      tint(session?.range, in: view.textLayoutManager)
      let caret = view.caretRect(for: range.start)
      guard view.bounds.intersects(caret) else { dismiss(); return }
      var bounds = window.safeAreaLayoutGuide.layoutFrame
      let top = window.keyboardLayoutGuide.layoutFrame.minY
      if top > bounds.minY { bounds.size.height = min(bounds.height, top - bounds.minY) }
      layout(view.convert(caret, to: window), in: bounds, flipped: true) { menu, frame in
        let overlay = host ?? SuggestionSurface(frame: frame)
        if overlay.superview !== window { window.addSubview(overlay) }
        overlay.frame = frame
        overlay.update(menu)
        host = overlay
      }
    }
  #endif

  private func augmentSlashCommands(_ existing: [InputOption], query: String, domain: Kind) -> [InputOption] {
    let seen = Set(existing.map(\.id))
    var extra: [InputOption] = [
      InputOption(kind: "command", id: "table", name: "Table", domain: domain, insert: "| Heading | Heading |\n| --- | --- |\n|   |   |"),
      InputOption(kind: "command", id: "fence", name: "Code block", domain: domain, insert: "```\n\n```"),
      InputOption(kind: "command", id: "latex", name: "LaTeX equation", domain: domain, insert: "$$"),
      InputOption(kind: "command", id: "mermaid", name: "Mermaid diagram", domain: domain, insert: "```mermaid"),
      InputOption(kind: "command", id: "callout", name: "Callout", domain: domain, insert: "> [!NOTE] "),
      InputOption(kind: "command", id: "footnote", name: "Footnote", domain: domain, insert: "[^1]"),
      InputOption(kind: "command", id: "media", name: "Insert media", domain: domain, insert: ""),
      InputOption(kind: "command", id: "file", name: "Attach file", domain: domain, insert: ""),
      InputOption(kind: "command", id: "audio", name: "Record audio", domain: domain, insert: ""),
    ]
    #if os(macOS)
    extra.append(InputOption(kind: "command", id: "collapse", name: "Collapsible section", domain: domain, insert: ""))
    #endif
    for command in extraCommands {
      extra.append(InputOption(kind: "command", id: command.id, name: command.title, domain: domain, insert: ""))
    }
    for template in templates() where !template.body.isEmpty {
      extra.append(
        InputOption(
          kind: "command",
          id: "template:\(template.id)",
          name: "Template: \(template.name)",
          domain: domain,
          insert: template.body))
    }
    let filtered = extra.filter { option in
      guard !seen.contains(option.id) else { return false }
      if option.id == "audio", recordAudioRequest == nil { return false }
      if option.id == "file" || option.id == "media" {
        guard attachFileRequest != nil else { return false }
        if option.id == "media", ["image", "photo", "screenshot", "svg"].contains(query) { return true }
      }
      if query.isEmpty { return true }
      return option.name.lowercased().contains(query) || option.id.lowercased().contains(query)
    }
    let classification = Self.classification(for: domain)
    let chooser = classification == .labels && extraCommands.contains { $0.id == "labels" }
    var options = (existing + filtered).filter { item in
      switch item.id {
      case "label", "tag": return false
      case "labels": return chooser
      default: return true
      }
    }
    if record != nil, !chooser, query.isEmpty || (classification.command + "s").hasPrefix(query) {
      options.append(InputOption(kind: "command", id: classification.command, name: classification.title,
        domain: domain, insert: "#"))
    }
    if domain == .tasks {
      options.removeAll { $0.id == "reference" }
      if "reference".hasPrefix(query), !options.contains(where: { $0.id == "task" }) {
        options.append(InputOption(kind: "command", id: "task", name: "Task", domain: domain, insert: ""))
      }
    }
    let order = ["body","h1","h2","h3","ul","ol","todo","media","draw","file","audio","blockquote","callout","collapse","fence","table","hr","date","mermaid","latex","task","note","journal","labels","subtask"]
    return options.sorted { left, right in
      if !query.isEmpty { return left.id == query && right.id != query }
      return (order.firstIndex(of: left.id) ?? order.count) < (order.firstIndex(of: right.id) ?? order.count)
    }
  }

  private func layout(_ caret: CGRect, in bounds: CGRect, flipped: Bool,
                      display: (SuggestionMenu, CGRect) -> Void) {
    guard let active = session else { return }
    let area = bounds.insetBy(dx: 8, dy: 8)
    let low = caret.minY - area.minY - 5
    let high = area.maxY - caret.maxY - 5
    let footerHeight = SuggestionMenu.footerHeight
    let desired = CGFloat(min(13, active.items.count)) * SuggestionMenu.rowHeight + 8 + footerHeight
    let height = min(desired, max(low, high))
    guard area.width > 0, height >= SuggestionMenu.rowHeight, area.intersects(caret.insetBy(dx: -1, dy: -1))
    else { dismiss(); return }
    let width = min(area.width, 244)
    let x = max(area.minX, min(caret.minX, area.maxX - width))
    // Filtering changes the number of rows. Keep the menu on the side
    // with more space so narrowing a query does not flip it across the caret.
    let useHigh = high == low ? flipped : high > low
    let y = useHigh ? caret.maxY + 5 : caret.minY - height - 5
    let shortcuts = ["h1":"#", "h2":"##", "h3":"###", "ul":"-", "ol":"1.", "todo":"[]", "blockquote":">", "callout":"!!", "collapse":">>>", "fence":"```", "table":"|--", "hr":"---", "latex":"$$", "equation":"$$"]
    let rows = active.items.enumerated().map { index, item in
      let template = item.id.hasPrefix("template:")
      let symbol = item.kind == "tag" || (item.kind == "command" && ["tag", "label"].contains(item.id))
        ? Self.classification(for: domain).symbol : item.symbol
      return SuggestionMenu.Row(name: item.id == "task" && item.kind == "command" ? "Task" : item.name, symbol: template ? "doc.on.doc" : symbol,
        command: item.kind == "command" && !template ? shortcuts[item.id] : nil,
        beginsGroup: index > 0 && item.kind == "command" && ["media", "blockquote", "task"].contains(item.id))
    }
    let menu = SuggestionMenu(items: rows, selected: active.index) { [weak self] index in
      guard let self, self.session?.caret == active.caret, self.session?.body == active.body else { return }
      self.commit(index)
    }
    display(menu, CGRect(x: x, y: y, width: width, height: height))
  }
}

#if os(macOS)
  private final class SuggestionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
  }
#endif

// Keep editable source in the same payload format as pasted Markdown. A
// preview is disposable and never replaces the source in the saved document.
struct WritingObject: Equatable {
  let kind: String
  let value: String
  let source: String
  var isDate: Bool { kind == "url" }
  var diagram: Bool { value == "mermaid" }
  private static var dayFormat: DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter
  }
  var day: Date { Self.dayFormat.date(from: source) ?? Date() }

  static func new(_ command: String) -> Self? {
    switch command {
    case "date": return Self(kind: "url", value: "", source: dayFormat.string(from: Date()))
    case "latex": return Self(kind: "math", value: "2", source: #"\frac{a}{b}"#)
    case "mermaid": return Self(kind: "fence", value: "mermaid", source: "flowchart LR\n    A[Start] --> B[End]")
    default: return nil
    }
  }

  static func read(_ storage: NSAttributedString, at index: Int) -> (Self, NSRange)? {
    guard index >= 0, index < storage.length else { return nil }
    var range = NSRange()
    let prefix = "haru-date://day/"
    if let target = storage.attribute(RichRun.key("url"), at: index, longestEffectiveRange: &range,
      in: NSRange(location: 0, length: storage.length)) as? String, target.hasPrefix(prefix) {
      return (Self(kind: "url", value: target, source: String(target.dropFirst(prefix.count))), range)
    }
    guard (storage.string as NSString).character(at: index) == 0xfffc,
      let raw = storage.attribute(RichRun.key("payload"), at: index, effectiveRange: nil) as? String,
      let source = try? JSONDecoder().decode(String.self, from: Data(raw.utf8)) else { return nil }
    for kind in ["math", "fence"] {
      if let value = storage.attribute(RichRun.key(kind), at: index, effectiveRange: nil) as? String,
        kind == "math" || RichDocument.rendersFence(value) {
        return (Self(kind: kind, value: value, source: source), NSRange(location: index, length: 1))
      }
    }
    return nil
  }

  func replacement(source: String, day: Date) -> NSAttributedString {
    if isDate {
      let label = day.formatted(date: .abbreviated, time: .omitted)
      return NSAttributedString(string: " " + label + " ",
        attributes: [RichRun.key("url"): "haru-date://day/" + Self.dayFormat.string(from: day)])
    }
    return RichDocument(body: source, runs: [
      RichRun(kind: kind, start: 0, length: source.utf16.count, value: value)
    ], embeds: []).attributed()
  }
}

struct WritingObjectEditor: View {
  let object: WritingObject
  let expand: (String) -> Void
  let finish: (NSAttributedString?) -> Void
  @SwiftUI.State private var source: String
  @SwiftUI.State private var day: Date
  @SwiftUI.State private var preview = false
  @SwiftUI.State private var image: CGImage?
  @SwiftUI.State private var vector: String?
  @SwiftUI.State private var failed = false
  @Environment(\.colorScheme) private var scheme

  init(_ object: WritingObject, expand: @escaping (String) -> Void, finish: @escaping (NSAttributedString?) -> Void) {
    self.object = object
    self.expand = expand
    self.finish = finish
    _source = SwiftUI.State(initialValue: object.source)
    _day = SwiftUI.State(initialValue: object.day)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if object.isDate {
        HaruEmbeddedCalendar(selection: $day, fixedWeeks: true)
      } else {
        HStack {
          Text(object.diagram ? "Mermaid" : "LaTeX").font(.headline)
          Spacer()
          HaruSegmentedControl(segments: [
            .init(false, title: String(localized: "Source")),
            .init(true, title: String(localized: "Preview"))
          ], selection: $preview)
        }
        Group {
          if preview {
            if let image {
              Image(decorative: image, scale: 1).resizable().scaledToFit()
            } else if failed {
              Text("Preview unavailable. Check the source or save it to edit later.")
            } else { ProgressView() }
          } else {
            TextEditor(text: $source).font(.system(.body, design: .monospaced))
              .autocorrectionDisabled()
          }
        }
        .frame(maxWidth: .infinity, minHeight: 175, maxHeight: 300)
        .task(id: preview) {
          image = nil
          vector = nil
          failed = false
          guard preview else { return }
          let result = await InlineRenderer.shared.image(.init(source: source, diagram: object.diagram,
            display: object.value != "1", size: 22, dark: scheme == .dark))
          guard !Task.isCancelled else { return }
          image = result?.bitmap
          vector = result?.vector
          failed = result == nil
        }
      }
      HStack {
        if object.isDate { Button("Today") { day = Date() } }
        if preview, object.diagram, let vector, !vector.isEmpty {
          Button("Expand", systemImage: "arrow.up.left.and.arrow.down.right") { expand(vector) }
        }
        Spacer()
        Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
        Button("Save") { finish(object.replacement(source: source, day: day)) }
          .disabled(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || source.contains("\u{fffc}"))
          .buttonStyle(.borderedProminent)
      }
    }.padding()
    #if os(macOS)
      .frame(width: object.isDate ? 320 : 460, height: object.isDate ? nil : 390)
    #endif
  }
}
