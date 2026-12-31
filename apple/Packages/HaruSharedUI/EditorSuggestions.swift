import SwiftUI

// The catalog and privacy filtering live in haru-input. Resolve structural
// commands through the same actions used by the formatting controls.
private extension InputOption {
  var style: WritingAction? {
    guard kind == "command", id == "body" || insert?.isEmpty == false else { return nil }
    return WritingAction.block(alias: id, insertion: insert)
  }

  var candidateKey: String {
    "\(kind):\(id)"
  }

  var symbol: String? {
    if kind == "emoji" { return nil }
    if let descriptor = EditorCommandRegistry.byID[id], kind == "command" {
      return descriptor.symbol
    }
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
    case "reference":
      switch domain {
      case .tasks: return "checkmark.circle"
      case .notes: return "doc.text"
      case .journal: return "book.closed"
      }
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
    let revision: UInt64
    let body: String
    let caret: NSRange
    let range: NSRange
    let items: [InputOption]
    var selection: HaruSelectionState<String>
    var isStale = false

    var options: [HaruSelectionOption<String>] {
      items.map { HaruSelectionOption(id: $0.candidateKey, title: $0.name) }
    }

    var selectedIndex: Int {
      guard let highlighted = selection.highlightedID,
        let index = items.firstIndex(where: { $0.candidateKey == highlighted })
      else { return 0 }
      return index
    }
  }

  private var session: Session?
  private var queryRevision: UInt64 = 0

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
    } else if replacement == ":",
      range.location == 0 || isBoundaryBefore(range.location) {
      dismiss()
      token = Token(marker: ":", start: range.location, end: end)
    } else if replacement == "[", range.location > 0,
      let text = textAtCaret?()?.0 ?? selection().map({ $0.0 as NSString }),
      range.location <= text.length, text.character(at: range.location - 1) == 91 {
      dismiss()
      token = Token(marker: "[[", start: range.location - 1, end: end)
    } else if let active = token, NSMaxRange(range) == active.end,
      range.location >= active.start + active.marker.utf16.count,
      !replacement.contains(where: \.isNewline) {
      let queryLengthBefore = active.end - (active.start + active.marker.utf16.count)
      // A space immediately after a bare marker ("/ ", "# ", "~ ", "@ ") or inside an emoji shortcode dismisses.
      if replacement.contains(where: \.isWhitespace) {
        if active.marker == ":" || queryLengthBefore == 0 {
          dismiss()
          return
        }
      }
      token?.end = end
    } else {
      if token != nil { dismiss() }
      return
    }
    awaitingEdit = true
  }

  private func isBoundaryBefore(_ location: Int) -> Bool {
    guard location > 0,
      let text = textAtCaret?()?.0 ?? selection().map({ $0.0 as NSString }),
      location <= text.length
    else { return true }
    let ch = text.character(at: location - 1)
    return ch == 32 || ch == 9 || ch == 10 || ch == 13 || ch == 40
  }

  private var create: ((String) -> Void)?

  func createTask() {
    guard let (body, range) = selection(), range.length > 0,
      NSMaxRange(range) <= body.utf16.count else { return }
    let title = (body as NSString).substring(with: range)
      .replacingOccurrences(of: "\u{fffc}", with: "")
      .split(whereSeparator: { $0.isNewline }).joined(separator: " ")
      .trimmingCharacters(in: .whitespaces)
    if !title.isEmpty { create?(title) }
  }

  private var record: UUID?
  private var domain = Kind.notes
  private var candidates: (Bool) -> [InputOption] = { _ in [] }
  private var templates: () -> [CollectionRecord] = { [] }
  private var current: (String) -> Bool = { _ in false }
  private var classify: (InputOption, NSRange) -> Bool = { _, _ in false }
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
  private let presenter = SuggestionPresenter()
  #if os(macOS)
    var hasVisibleSuggestions: Bool { session != nil }
  #endif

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
      guard let library, var row = library.item(id), !row.trashed else { return false }
      if item.kind == "tag" {
        guard library.catalog.records.contains(where: { $0.id == item.id && $0.removed != true }) else {
          return false
        }
        let existing = Set(row.tagIDs ?? [])
        if !existing.contains(item.id) {
          row.tagIDs = Array(existing.union([item.id])).sorted()
          library.save(row)
        }
        return true
      } else {
        guard library.catalog.records.contains(where: { $0.id == item.id && $0.removed != true }) else {
          return false
        }
        row.collectionID = item.id
        row.clearLegacyGroup()
        library.save(row)
        return true
      }
    }
  }

  func dismiss() {
    token = nil
    awaitingEdit = false
    pending?.cancel()
    pending = nil
    queryRevision &+= 1
    session = nil
    presenter.dismiss()
  }

  func validate() {
    guard let token, !awaitingEdit else { return }
    let caret = textAtCaret?()?.1 ?? selection()?.1
    if caret != NSRange(location: token.end, length: 0) { dismiss() }
  }

  private func valid(_ session: Session) -> Bool {
    guard !session.isStale, let (body, caret) = selection(), caret == session.caret else { return false }
    return body.utf8.elementsEqual(session.body.utf8)
  }

  func changed() {
    guard let token else { return }
    guard awaitingEdit else { dismiss(); return }
    awaitingEdit = false
    pending?.cancel()
    pending = nil
    queryRevision &+= 1
    let currentRevision = queryRevision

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
    guard fragment.hasPrefix(token.marker), !fragment.contains(where: \.isNewline) else { dismiss(); return }

    // Reject a lone space immediately after the marker (e.g. "/ ").
    let rawQuery = String(fragment.dropFirst(token.marker.count))
    if rawQuery.first?.isWhitespace == true { dismiss(); return }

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
    if token.marker == ":" {
      guard rawQuery.count >= 2, !rawQuery.contains(where: \.isWhitespace),
        let (body, _) = selection() else {
        session = nil
        presenter.dismiss()
        return
      }
      let emojis = EmojiCompletionCatalog.search(rawQuery)
      if emojis.isEmpty {
        dismiss()
      } else {
        let items = emojis.map {
          InputOption(kind: "emoji", id: $0.shortcode, name: $0.shortcode, domain: domain, insert: $0.glyph)
        }
        show(matches: items, start: token.start, length: length, body: body, caret: caret, revision: currentRevision)
      }
    } else if token.marker == "/" {
      let prefixStart = max(0, token.start - 256)
      let prefix = text.substring(with: NSRange(location: prefixStart, length: token.start - prefixStart))
      let word = prefix.reversed().prefix { !$0.isWhitespace }
      guard !String(word.reversed()).contains(":/"), word.first != ":",
        let (body, _) = selection() else { dismiss(); return }
      let query = rawQuery.trimmingCharacters(in: .whitespaces).lowercased()
      // Ask the catalog about the token alone. The surrounding paragraph can
      // contain rich headings, links, emoji or an unrelated earlier slash.
      let basePlan = query.contains(where: \.isWhitespace) ? nil : InputPlan.read("/" + query, domain, "body", [])
      let start = token.start
      let merged = augmentSlashCommands(basePlan?.matches ?? [], query: query, domain: domain)
      if merged.isEmpty {
        dismiss()
      } else {
        show(matches: merged, start: start, length: length, body: body, caret: caret, revision: currentRevision)
      }
    } else {
      if token.marker == "#" && record == nil { dismiss(); return }
      // Keep any currently visible surface in place to avoid flicker while async results arrive,
      // but mark the existing session stale so Enter/Tab cannot commit outdated candidates.
      session?.isStale = true
      let activeMarker = token.marker
      let tokenStart = token.start
      pending = Task { [weak self] in
        try? await Task.sleep(for: .milliseconds(20))
        guard !Task.isCancelled, let self, self.queryRevision == currentRevision,
          let (body, currentCaret) = self.selection(), currentCaret == caret else { return }
        let options = self.candidates(activeMarker == "@" || activeMarker == "[[")
        let queryBody: String
        let queryCaret: Int
        if rawQuery.contains(where: \.isWhitespace) && (activeMarker == "~" || activeMarker == "#" || activeMarker == "@") {
          // Wrap multiword query in quotes for haru-input's tokenizer.
          let quoted = activeMarker + "\"" + rawQuery + "\""
          queryBody = quoted
          queryCaret = quoted.utf16.count
        } else {
          queryBody = body
          queryCaret = caret.location
        }
        let work = Task.detached(priority: .userInitiated) {
          InputPlan.read(queryBody, domain, "body", options, caret: queryCaret)
        }
        let plan = await work.value
        guard !Task.isCancelled, self.queryRevision == currentRevision else { return }
        if let plan, !plan.matches.isEmpty {
          let expectedStart = queryBody == body ? tokenStart : 0
          let expectedLength = queryBody == body ? length : queryBody.utf16.count
          if plan.start == expectedStart && plan.length == expectedLength {
            self.show(matches: plan.matches, start: tokenStart, length: length, body: body, caret: caret, revision: currentRevision)
            return
          }
        }
        self.dismiss()
      }
    }
  }

  private func show(
    matches: [InputOption], start: Int, length: Int, body: String, caret: NSRange, revision: UInt64
  ) {
    guard revision == queryRevision else { return }
    let matches = record == nil ? matches.filter { item in
      item.kind != "tag" && item.kind != "destination"
        && !(item.kind == "command" && ["file", "audio", "task", "note", "journal", "label"].contains(item.id))
    } : matches
    guard !matches.isEmpty else { dismiss(); return }
    var nextSelection = HaruSelectionState<String>(highlightedID: session?.selection.highlightedID)
    let nextOptions = matches.map { HaruSelectionOption(id: $0.candidateKey, title: $0.name) }
    nextSelection.reconcileHighlight(in: nextOptions)
    let next = Session(
      revision: revision,
      body: body,
      caret: caret,
      range: NSRange(location: start, length: length),
      items: matches,
      selection: nextSelection,
      isStale: false
    )
    guard valid(next) else { dismiss(); return }
    session = next
    position?()
  }

  func handle(_ key: SuggestionKey) -> Bool {
    if case .cancel = key, token != nil {
      dismiss()
      return true
    }
    guard var active = session else { return false }
    guard valid(active) else {
      if active.isStale { return false }
      dismiss()
      return false
    }
    switch key {
    case .cancel:
      dismiss()
    case .accept:
      commit(active.selectedIndex)
    case .up, .down:
      active.selection.moveHighlight(by: key == .up ? -1 : 1, in: active.options)
      session = active
      if presenter.isVisible {
        presenter.updateInPlace(buildMenu(for: active))
      } else {
        position?()
      }
    }
    return true
  }

  private func commit(_ index: Int) {
    guard let active = session, valid(active),
      active.items.indices.contains(index) else { dismiss(); return }
    let item = active.items[index]
    dismiss()
    if item.kind == "emoji", let glyph = item.insert {
      if let insertRich {
        insertRich(active.range, nil, glyph)
      } else if let edit = item.edit(active.body, range: active.range) {
        apply(edit)
      }
      return
    }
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
      // Validate and apply classification before consuming the trigger token so a deleted
      // or invalid candidate never silently erases the user's text.
      if classify(item, active.range) {
        removeRange?(active.range)
      }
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

  private func buildMenu(for active: Session) -> SuggestionMenu {
    let rows = active.items.map { item -> SuggestionMenu.Row in
      let template = item.id.hasPrefix("template:")
      if item.kind == "emoji" {
        return SuggestionMenu.Row(
          id: item.candidateKey,
          name: item.name,
          glyph: item.insert,
          command: nil,
          isShortcut: false
        )
      }
      let symbol: String? = item.kind == "tag" || (item.kind == "command" && ["tag", "label"].contains(item.id))
        ? Self.classification(for: domain).symbol
        : (template ? "doc.on.doc" : item.symbol)
      let displayName = item.id == "task" && item.kind == "command" ? "Task" : item.name
      let trailing: String?
      let isShortcut: Bool
      if item.kind == "command" && !template {
        trailing = EditorCommandRegistry.shortcut(for: item.id)
        isShortcut = true
      } else if item.kind == "reference" {
        trailing = item.domain.singular.capitalized
        isShortcut = false
      } else {
        trailing = nil
        isShortcut = false
      }
      return SuggestionMenu.Row(
        id: item.candidateKey,
        name: displayName,
        symbol: symbol,
        command: trailing,
        isShortcut: isShortcut
      )
    }
    return SuggestionMenu(
      items: rows,
      selected: active.selectedIndex,
      onHover: { [weak self] row in
        guard let self, var current = self.session,
          current.revision == active.revision,
          current.items.indices.contains(row) else { return }
        let hoveredID = current.items[row].candidateKey
        guard current.selection.highlightedID != hoveredID else { return }
        current.selection.source = .pointer
        current.selection.highlightedID = hoveredID
        self.session = current
        self.presenter.updateInPlace(self.buildMenu(for: current))
      },
      choose: { [weak self] index in
        guard let self, self.session?.caret == active.caret, self.session?.body == active.body else { return }
        self.commit(index)
      }
    )
  }

  #if os(macOS)
    func present(_ view: NSTextView, caretRect: @autoclosure () -> NSRect?) {
      guard let active = session, !active.isStale else { return }
      // Read the editor's insertion segment directly. Asking the input method
      // for a screen rect during textDidChange can trigger another layout.
      guard let rect = caretRect() else { dismiss(); return }
      let menu = buildMenu(for: active)
      if !presenter.present(menu, anchorRect: rect, in: view) {
        dismiss()
      }
    }
  #else
    func present(_ view: UITextView) {
      guard let active = session, !active.isStale, let range = view.selectedTextRange else { return }
      let caret = view.caretRect(for: range.start)
      let menu = buildMenu(for: active)
      if !presenter.present(menu, anchorRect: caret, in: view) {
        dismiss()
      }
    }
  #endif

  private func augmentSlashCommands(_ existing: [InputOption], query: String, domain: Kind) -> [InputOption] {
    let seen = Set(existing.map(\.id))
    var extra: [InputOption] = [
      InputOption(kind: "command", id: "table", name: "Table", domain: domain, insert: "| Heading | Heading |\n| --- | --- |\n|   |   |"),
      InputOption(kind: "command", id: "fence", name: "Code block", domain: domain, insert: "```\n\n```"),
      InputOption(kind: "command", id: "latex", name: "Equation", domain: domain, insert: "$$"),
      InputOption(kind: "command", id: "mermaid", name: "Mermaid diagram", domain: domain, insert: "```mermaid"),
      InputOption(kind: "command", id: "callout", name: "Callout", domain: domain, insert: "> [!NOTE] "),
      InputOption(kind: "command", id: "collapse", name: "Collapsible section", domain: domain, insert: ""),
      InputOption(kind: "command", id: "footnote", name: "Footnote", domain: domain, insert: "[^1]"),
      InputOption(kind: "command", id: "media", name: "Insert media", domain: domain, insert: ""),
      InputOption(kind: "command", id: "file", name: "Attach file", domain: domain, insert: ""),
      InputOption(kind: "command", id: "audio", name: "Record audio", domain: domain, insert: ""),
      InputOption(kind: "command", id: "bold", name: "Bold", domain: domain, insert: "****"),
      InputOption(kind: "command", id: "italic", name: "Italic", domain: domain, insert: "**"),
      InputOption(kind: "command", id: "underline", name: "Underline", domain: domain, insert: "++++"),
      InputOption(kind: "command", id: "strike", name: "Strikethrough", domain: domain, insert: "~~~~"),
      InputOption(kind: "command", id: "highlight", name: "Highlight", domain: domain, insert: "===="),
      InputOption(kind: "command", id: "code", name: "Inline code", domain: domain, insert: "``"),
    ]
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
      }
      if query.isEmpty {
        // Keep the empty `/` menu focused on structural blocks; inline formatting is discoverable by typing.
        return !["bold", "italic", "underline", "strike", "highlight", "code"].contains(option.id)
      }
      if let descriptor = EditorCommandRegistry.byID[option.id] {
        return descriptor.matchRank(for: query) > 0
      }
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
    return options.sorted { left, right in
      if !query.isEmpty {
        let leftRank = EditorCommandRegistry.byID[left.id]?.matchRank(for: query)
          ?? (left.id.lowercased() == query ? 6 : (left.name.lowercased().hasPrefix(query) ? 4 : 2))
        let rightRank = EditorCommandRegistry.byID[right.id]?.matchRank(for: query)
          ?? (right.id.lowercased() == query ? 6 : (right.name.lowercased().hasPrefix(query) ? 4 : 2))
        if leftRank != rightRank { return leftRank > rightRank }
      }
      return EditorCommandRegistry.orderIndex(for: left.id) < EditorCommandRegistry.orderIndex(for: right.id)
    }
  }
}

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
