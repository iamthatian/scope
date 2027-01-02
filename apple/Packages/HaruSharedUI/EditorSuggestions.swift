#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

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
    if kind == "command", id == "reference", domain == .tasks { return "checkmark.circle" }
    if let descriptor = EditorCommandRegistry.byID[id], kind == "command" {
      return descriptor.symbol
    }
    if let style { return style.symbol }
    switch kind == "command" ? id : kind {
    case "collapse": return "chevron.up.chevron.down"
    case "tag", "label": return "number"
    case "destination": return "folder"
    case "person": return "at"
    case "date", "dateMention": return "calendar"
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
  private var awaitingNaturalScan = false
  private var dateMentionSession: Bool {
    session?.items.first?.kind == "dateMention"
  }

  // Called only for accepted native edits. A deletion can shorten a live
  // query, but can never start a new one by exposing old punctuation.
  func willEdit(_ range: NSRange, replacement: String) {
    guard range.location != NSNotFound else { dismiss(); return }
    awaitingNaturalScan = false
    let end = range.location + replacement.utf16.count
    if replacement == "/" {
      // Slash commands are paragraph affordances. Keeping this test here makes
      // typed input and pasted single-character input share the same boundary.
      guard isSlashBoundary(range.location) else { dismiss(); return }
      dismiss()
      token = Token(marker: replacement, start: range.location, end: end)
    } else if replacement == "#" || replacement == "@" || replacement == "~" || replacement == "[[" {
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
      if token != nil || dateMentionSession { dismiss() }
      awaitingNaturalScan = !replacement.isEmpty && !replacement.contains(where: \.isNewline)
        && dateMentionRequest != nil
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

  private func isSlashBoundary(_ location: Int) -> Bool {
    if let storage, let item = ListProjection.at(location, in: storage),
      item.preamble.location == 0, item.contentStart == location {
      return true
    }
    guard let text = textAtCaret?()?.0 ?? selection().map({ $0.0 as NSString }) else { return true }
    return EditorKeyboard.isSlashTriggerBoundary(in: text, at: location)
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
  var linkRequest: ((NSRange) -> Void)?
  var dateMentionRequest: ((String, NSRange) -> Void)?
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
    awaitingNaturalScan = false
    pending?.cancel()
    pending = nil
    queryRevision &+= 1
    session = nil
    presenter.dismiss()
  }

  func validate() {
    guard let token else {
      if dateMentionSession,
        let caret = textAtCaret?()?.1 ?? selection()?.1,
        let active = session, caret != active.caret
      {
        dismiss()
      }
      return
    }
    guard !awaitingEdit else { return }
    let caret = textAtCaret?()?.1 ?? selection()?.1
    if caret != NSRange(location: token.end, length: 0) { dismiss() }
  }

  private func valid(_ session: Session) -> Bool {
    guard !session.isStale, let (body, caret) = selection(), caret == session.caret else { return false }
    return body.utf8.elementsEqual(session.body.utf8)
  }

  func changed() {
    guard let token else {
      if awaitingNaturalScan {
        awaitingNaturalScan = false
        scanNaturalDate()
      }
      return
    }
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
      guard let (body, _) = selection() else { dismiss(); return }
      let query = rawQuery.trimmingCharacters(in: .whitespaces).lowercased()
      let start = token.start
      let merged = slashCommands(query: query, domain: domain)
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
        if rawQuery.contains(where: \.isWhitespace)
          && ["~", "#", "@", "[["].contains(activeMarker)
        {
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

  private func scanNaturalDate() {
    guard dateMentionRequest != nil else { return }
    pending?.cancel()
    pending = nil
    queryRevision &+= 1
    let revision = queryRevision
    let context: (NSString, NSRange)?
    if let textAtCaret { context = textAtCaret() }
    else { context = selection().map { ($0.0 as NSString, $0.1) } }
    guard let (text, caret) = context, caret.length == 0, caret.location > 0,
      caret.location <= text.length else {
      if dateMentionSession { dismiss() }
      return
    }
    if let storage, caret.location <= storage.length {
      let index = caret.location - 1
      if storage.attribute(RichRun.key("fence"), at: index, effectiveRange: nil) != nil ||
        storage.attribute(RichRun.key("code"), at: index, effectiveRange: nil) != nil ||
        storage.attribute(RichRun.key("url"), at: index, effectiveRange: nil) != nil
      {
        if dateMentionSession { dismiss() }
        return
      }
    }
    // Only inspect a bounded current line; avoid parsing large documents.
    let lineStart = text.lineRange(for: NSRange(location: caret.location - 1, length: 0)).location
    let lineLength = caret.location - lineStart
    guard lineLength > 0, lineLength <= 320 else {
      if dateMentionSession { dismiss() }
      return
    }
    let line = text.substring(with: NSRange(location: lineStart, length: lineLength))
    guard let last = line.unicodeScalars.last,
      CharacterSet.alphanumerics.contains(last) else {
      if dateMentionSession { dismiss() }
      return
    }
    let lineCaret = line.utf16.count
    let bodySnapshot = String(text)
    pending = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(70))
      guard !Task.isCancelled, let self, self.queryRevision == revision else { return }
      let plan = await Task.detached(priority: .userInitiated) {
        InputPlan.read(line, .tasks, "title", [], caret: lineCaret)
      }.value
      guard !Task.isCancelled, self.queryRevision == revision,
        let (body, currentCaret) = self.selection(), currentCaret == caret,
        body == bodySnapshot
      else { return }
      self.applyNaturalDate(
        plan, line: line, lineStart: lineStart, body: body, caret: caret, revision: revision)
    }
  }

  private func applyNaturalDate(
    _ plan: InputPlan?, line: String, lineStart: Int, body: String, caret: NSRange, revision: UInt64
  ) {
    guard revision == queryRevision else { return }
    let temporal = (plan?.spans ?? []).filter { $0.fields?.taskDate != nil }
    guard let last = temporal.last, last.start + last.length == line.utf16.count,
      let date = plan?.fields.taskDate, date.kind == .day
    else {
      if dateMentionSession { dismiss() }
      return
    }
    // Merge adjacent temporal spans written together (for example "tomorrow 3pm").
    var start = last.start
    let ns = line as NSString
    for span in temporal.dropLast().reversed() {
      let end = span.start + span.length
      guard end <= start else { continue }
      let gap = ns.substring(with: NSRange(location: end, length: start - end))
      guard !gap.isEmpty, gap.allSatisfy(\.isWhitespace) else { break }
      start = span.start
    }
    // Keep aggregate fields trustworthy: reject a cluster that excludes an earlier date span.
    guard temporal.first?.start == start else {
      if dateMentionSession { dismiss() }
      return
    }
    let calendar = Calendar.current
    let parts = calendar.dateComponents([.year, .month, .day], from: date.start)
    guard let year = parts.year, let month = parts.month, let day = parts.day else {
      if dateMentionSession { dismiss() }
      return
    }
    let source = String(format: "%04d-%02d-%02d", year, month, day)
    let label = date.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    let item = InputOption(
      kind: "dateMention", id: "dateMention:\(source)", name: "Date · \(label)",
      domain: domain, insert: source)
    show(
      matches: [item], start: lineStart + start, length: line.utf16.count - start,
      body: body, caret: caret, revision: revision)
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
    if item.kind == "dateMention", let source = item.insert {
      dateMentionRequest?(source, active.range)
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
      if item.id == "reference", domain == .tasks {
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
      if item.id == "link" {
        linkRequest?(active.range)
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
    let source = active.body as NSString
    let isMention = active.range.location < source.length
      && source.character(at: active.range.location) == 0x40
    if isMention, (item.kind == "tag" || item.kind == "destination"), let insert = item.insert {
      // `@` mentions insert a reference; only `#`/`~` classify the current record.
      let replacement = insert + " "
      if let insertRich {
        insertRich(active.range, nil, replacement)
      } else if let edit = Writing.edit(
        "template", text: active.body, selection: active.range, label: replacement)
      {
        apply(edit)
      }
      return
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
      presenter.onInterruption = { [weak self] in self?.dismiss() }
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

  private func slashCommands(query: String, domain: Kind) -> [InputOption] {
    let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let availableHandlers: (String) -> Bool = { [weak self] id in
      guard let self else { return false }
      switch id {
      case "media", "file": return self.attachFileRequest != nil
      case "audio": return self.recordAudioRequest != nil
      case "draw", "labels", "subtask":
        return self.extraCommands.contains { $0.id == id }
      case "link": return self.linkRequest != nil
      case "collapse", "footnote", "date", "mermaid", "latex":
        return self.insertCommand != nil
      case "task", "note", "journal": return self.record != nil && self.embedRequest != nil
      case "reference":
        if self.domain == .tasks { return self.embedRequest != nil }
        return true
      case "table", "fence", "hr", "callout", "body", "h1", "h2", "h3", "h4", "h5", "h6",
        "ul", "ol", "todo", "blockquote", "bold", "italic", "underline", "strike", "highlight", "code":
        return true
      default: return self.extraCommands.contains { $0.id == id }
      }
    }
    let descriptors = EditorCommandRegistry.candidates(for: domain).filter { descriptor in
      guard availableHandlers(descriptor.id) else { return false }
      if normalized.isEmpty && descriptor.hidesOnEmptyQuery { return false }
      return normalized.isEmpty || descriptor.matchRank(for: normalized) > 0
    }.sorted { left, right in
      if !normalized.isEmpty {
        let leftRank = left.matchRank(for: normalized)
        let rightRank = right.matchRank(for: normalized)
        if leftRank != rightRank { return leftRank > rightRank }
      }
      return left.order < right.order
    }
    var options = descriptors.map { descriptor in
      InputOption(
        kind: "command", id: descriptor.id, name: descriptor.title(in: domain),
        domain: domain, insert: descriptor.insertion)
    }
    let registered = Set(EditorCommandRegistry.descriptors.map(\.id))
    for command in extraCommands where !registered.contains(command.id) {
      guard normalized.isEmpty || command.id.lowercased().contains(normalized)
        || command.title.lowercased().contains(normalized) else { continue }
      options.append(InputOption(kind: "command", id: command.id, name: command.title, domain: domain, insert: ""))
    }
    for template in templates() where !template.body.isEmpty {
      let name = "Template: \(template.name)"
      guard normalized.isEmpty || name.lowercased().contains(normalized)
        || template.name.lowercased().contains(normalized) else { continue }
      options.append(
        InputOption(
          kind: "command", id: "template:\(template.id)", name: name,
          domain: domain, insert: template.body))
    }
    let classification = Self.classification(for: domain)
    let chooser = classification == .labels && extraCommands.contains { $0.id == "labels" }
    if record != nil, !chooser, normalized.isEmpty || (classification.command + "s").hasPrefix(normalized) {
      options.append(InputOption(
        kind: "command", id: classification.command, name: classification.title,
        domain: domain, insert: "#"))
    }
    return options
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

  static func dateMention(_ source: String) -> NSAttributedString? {
    guard let day = dayFormat.date(from: source) else { return nil }
    return Self(kind: "url", value: "", source: source).replacement(source: source, day: day)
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

#if os(iOS)
final class WritingObjectController: UIViewController, UITextViewDelegate {
  private let object: WritingObject
  private let commit: (NSAttributedString) -> Void
  private let source = UITextView()
  private let day = UIDatePicker()
  private let modes = UISegmentedControl(items: [String(localized: "Source"), String(localized: "Preview")])
  private let preview = UIImageView()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private let errorLabel = UILabel()
  private let expand = UIButton(type: .system)
  private var vector: String?
  private var render: Task<Void, Never>?

  init(_ object: WritingObject, commit: @escaping (NSAttributedString) -> Void) {
    self.object = object
    self.commit = commit
    super.init(nibName: nil, bundle: nil)
    preferredContentSize = CGSize(width: 480, height: 460)
  }

  required init?(coder: NSCoder) { nil }
  deinit { render?.cancel() }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    title = object.isDate ? String(localized: "Date") : (object.diagram ? "Mermaid" : "LaTeX")
    navigationItem.leftBarButtonItem = UIBarButtonItem(barButtonSystemItem: .cancel,
      target: self, action: #selector(cancel))
    navigationItem.rightBarButtonItem = UIBarButtonItem(barButtonSystemItem: .save,
      target: self, action: #selector(save))
    let stack = UIStackView()
    stack.axis = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    let margins = view.layoutMarginsGuide
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
      stack.topAnchor.constraint(equalTo: margins.topAnchor, constant: 8),
      stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -12),
    ])

    if object.isDate {
      day.datePickerMode = .date
      day.date = object.day
      updateCalendar()
      let today = UIButton(type: .system)
      today.setTitle(String(localized: "Today"), for: .normal)
      today.addAction(UIAction { [weak self] _ in self?.day.setDate(Date(), animated: true) }, for: .touchUpInside)
      stack.addArrangedSubview(day)
      stack.addArrangedSubview(today)
      stack.addArrangedSubview(UIView())
      registerForTraitChanges([UITraitVerticalSizeClass.self]) { (editor: WritingObjectController, _) in
        editor.updateCalendar()
      }
      return
    }

    modes.selectedSegmentIndex = 0
    modes.addTarget(self, action: #selector(changeMode), for: .valueChanged)
    stack.addArrangedSubview(modes)
    source.font = UIFontMetrics.default.scaledFont(for: .monospacedSystemFont(ofSize: 16, weight: .regular))
    source.adjustsFontForContentSizeCategory = true
    source.autocorrectionType = .no
    source.smartDashesType = .no
    source.smartQuotesType = .no
    source.smartInsertDeleteType = .no
    source.spellCheckingType = .no
    source.text = object.source
    source.delegate = self
    source.accessibilityLabel = String(localized: "Source")
    stack.addArrangedSubview(source)
    preview.contentMode = .scaleAspectFit
    preview.isAccessibilityElement = true
    preview.accessibilityLabel = String(localized: "Preview")
    preview.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    preview.isHidden = true
    stack.addArrangedSubview(preview)
    errorLabel.text = String(localized: "Preview unavailable. Check the source or save it to edit later.")
    errorLabel.numberOfLines = 0
    errorLabel.textAlignment = .center
    errorLabel.isHidden = true
    for overlay in [errorLabel, spinner] as [UIView] {
      overlay.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(overlay)
      NSLayoutConstraint.activate([
        overlay.centerXAnchor.constraint(equalTo: preview.centerXAnchor),
        overlay.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
        overlay.widthAnchor.constraint(lessThanOrEqualTo: preview.widthAnchor),
      ])
    }
    expand.configuration = .plain()
    expand.configuration?.title = String(localized: "Expand")
    expand.configuration?.image = UIImage(systemName: "arrow.up.left.and.arrow.down.right")
    expand.configuration?.imagePadding = 6
    expand.isHidden = true
    expand.addTarget(self, action: #selector(openDiagram), for: .touchUpInside)
    stack.addArrangedSubview(expand)
    registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (editor: WritingObjectController, _) in
      if editor.modes.selectedSegmentIndex == 1 { editor.changeMode() }
    }
    textViewDidChange(source)
  }

  private func updateCalendar() {
    day.preferredDatePickerStyle = traitCollection.verticalSizeClass == .compact ? .wheels : .inline
  }

  override var keyCommands: [UIKeyCommand]? {
    [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancel)),
     UIKeyCommand(input: "s", modifierFlags: .command, action: #selector(save))]
  }

  func textViewDidChange(_ textView: UITextView) {
    let text = textView.text ?? ""
    navigationItem.rightBarButtonItem?.isEnabled =
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !text.contains("\u{fffc}")
  }

  @objc private func cancel() {
    guard source.markedTextRange == nil else { return }
    render?.cancel()
    dismiss(animated: true)
  }

  @objc private func save() {
    guard source.markedTextRange == nil, navigationItem.rightBarButtonItem?.isEnabled == true else { return }
    render?.cancel()
    let replacement = object.replacement(source: source.text, day: day.date)
    dismiss(animated: true)
    commit(replacement)
  }

  @objc private func openDiagram() {
    if let vector, !vector.isEmpty { DiagramViewer.open(vector, from: self) }
  }

  @objc private func changeMode() {
    render?.cancel()
    vector = nil
    expand.isHidden = true
    errorLabel.isHidden = true
    preview.image = nil
    preview.isHidden = modes.selectedSegmentIndex == 0
    source.isHidden = !preview.isHidden
    guard !preview.isHidden else {
      spinner.stopAnimating()
      source.becomeFirstResponder()
      return
    }
    source.resignFirstResponder()
    spinner.startAnimating()
    let dark = traitCollection.userInterfaceStyle == .dark
    render = Task { [weak self, object, text = source.text ?? ""] in
      let result = await InlineRenderer.shared.image(.init(source: text, diagram: object.diagram,
        display: object.value != "1", size: 22, dark: dark))
      guard !Task.isCancelled, let self else { return }
      self.spinner.stopAnimating()
      guard let result else { self.errorLabel.isHidden = false; return }
      self.preview.image = UIImage(cgImage: result.bitmap)
      self.vector = result.vector
      self.expand.isHidden = !object.diagram || self.vector?.isEmpty != false
    }
  }
}
#endif
