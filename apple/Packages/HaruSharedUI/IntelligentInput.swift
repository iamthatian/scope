import SwiftUI

private typealias CaptureState<Value> = SwiftUI.State<Value>

struct InputPlan: Decodable, Sendable {
  struct Fields: Decodable, Sendable {
    var collectionID: String?
    var tagIDs, dependencies: [String]?
    var priority, estimate: Int?
    var taskDate: TaskDate?
    var reminder, start, end: Date?
    var recurrence: RepeatRule?
    var filesOnly: Bool?
  }
  struct Span: Decodable, Sendable {
    let start, length: Int
    let text, kind: String
    let fields: Fields?
  }
  let fields: Fields
  let title: String
  let matches, suggestions: [InputOption]
  let spans: [Span]
  let start, length: Int?

  static func read(
    _ body: String, _ domain: Kind, _ surface: String,
    _ candidates: [InputOption], caret: Int? = nil, dismissed: [Int] = []
  ) -> Self? {
    let context = HaruContext(domain: domain.rawValue, path: "", index: nil, now: nil)
    let operation = HaruOperation.input(locale: Locale.current.identifier, body: body, surface: surface,
      caret: caret.map { UInt32(clamping: $0) }, marked: nil, zone: TimeZone.current.identifier,
      candidates: try? JSONEncoder().encode(candidates), dismissed: dismissed.map { UInt32(clamping: $0) })
    return try? JSONDecoder().decode(Self.self, from: haruExecute(operation: operation, context: context, key: nil))
  }

  func apply(to task: inout Todo) {
    guard !title.isEmpty else { return }
    task.title = title
    if let id = fields.collectionID {
      task.collectionID = id
      task.project = ""
    }
    if let tags = fields.tagIDs { task.tagIDs = Array(Set((task.tagIDs ?? []) + tags)).sorted() }
    if let priority = fields.priority { task.priority = priority == 0 ? nil : priority }
    if let ids = fields.dependencies {
      task.dependencies = Array(Set((task.dependencies ?? []) + ids)).sorted()
    }
    task.estimate = fields.estimate ?? task.estimate
    task.taskDate = fields.taskDate ?? task.taskDate
    task.reminder = fields.reminder ?? task.reminder
    task.recurrence = fields.recurrence ?? task.recurrence
  }
}

struct InputOptionSnapshot: Sendable {
  struct Reference: Sendable {
    let id: UUID
    let name: String
    let tags: [String]?
    let destination: String?
    let links: [Link]
  }
  struct Link: Sendable {
    let domain: Kind
    let id: UUID
  }
  let base: [InputOption]
  let references: [Reference]
  let domain: Kind
}

nonisolated func resolveInputOptions(_ snapshot: InputOptionSnapshot) -> [InputOption] {
  var options = snapshot.base
  options.reserveCapacity(snapshot.base.count + snapshot.references.count)
  var seen = Set<String>()
  for item in snapshot.references {
    options.append(
      InputOption(
        kind: "reference", id: snapshot.domain.entityURL(item.id).absoluteString, name: item.name,
        domain: snapshot.domain, tags: item.tags, destination: item.destination))
    if snapshot.domain != .journal {
      for link in item.links {
        let address = link.domain.entityURL(link.id).absoluteString
        if seen.insert(address).inserted {
          options.append(
            InputOption(
              kind: "reference", id: address,
              name: link.domain.singular.capitalized + " " + link.id.uuidString.prefix(8),
              domain: link.domain))
        }
      }
    }
  }
  return options
}

extension Library {
  func cachedInputOptions(excluding id: UUID?) -> [InputOption]? {
    guard let cache = completionCache, cache.excluded == id else { return nil }
    return cache.options
  }

  func inputOptionSnapshot(excluding id: UUID? = nil) -> InputOptionSnapshot {
    let primary = kind.primary
    let base = catalog.records.compactMap { group -> InputOption? in
      guard group.removed != true, group.retired != true, group.mergedInto == nil,
        group.kind == .tag || group.kind == primary
      else { return nil }
      return InputOption(
        kind: group.kind == .tag ? "tag" : "destination", id: group.id,
        name: group.name, domain: kind)
    }
    var references: [InputOptionSnapshot.Reference] = []
    references.reserveCapacity(items.count)
    for item in items where !item.trashed && item.id != id {
      var links: [InputOptionSnapshot.Link] = []
      if kind != .journal {
        for link in item.links where link.target.domain != .journal && link.target.domain != kind {
          links.append(.init(domain: link.target.domain, id: link.target.id))
        }
      }
      references.append(
        .init(
          id: item.id, name: item.name, tags: item.tagIDs, destination: item.collectionID,
          links: links))
    }
    return InputOptionSnapshot(base: base, references: references, domain: kind)
  }

  func inputOptions(excluding id: UUID? = nil, references: Bool = false) -> [InputOption] {
    if references, let cache = completionCache, cache.excluded == id { return cache.options }
    let primary = kind.primary
    var options = catalog.records.compactMap { group -> InputOption? in
      guard group.removed != true, group.retired != true, group.mergedInto == nil,
        group.kind == .tag || group.kind == primary
      else { return nil }
      return InputOption(
        kind: group.kind == .tag ? "tag" : "destination", id: group.id,
        name: group.name, domain: kind)
    }
    if references {
      var seen = Set<String>()
      for item in items where !item.trashed && item.id != id {
        options.append(
          InputOption(
            kind: "reference", id: item.referenceText, name: item.name,
            domain: kind, tags: item.tagIDs, destination: item.collectionID))
        if kind != .journal {
          for link in item.links where link.target.domain != .journal && link.target.domain != kind
          {
            let target = link.target
            if seen.insert(target.address).inserted {
              options.append(
                InputOption(
                  kind: "reference", id: target.address,
                  name: target.domain.singular.capitalized + " " + target.id.uuidString.prefix(8),
                  domain: target.domain))
            }
          }
        }
      }
    }
    if references && kind != .journal { completionCache = (id, options) }
    return options
  }
}

/// Explicit-token completion for generic capture and editor surfaces.
@MainActor final class InputCompletionController: ObservableObject, TaskTitleCompletionDelegate {
  private struct Session {
    let revision: UInt64
    let text: String
    let caret: NSRange
    let range: NSRange
    let items: [InputOption]
    var selection: HaruSelectionState<String>
    var isStale = false
    let editor: TaskTitleEditorAdapter

    var options: [HaruSelectionOption<String>] {
      items.map { HaruSelectionOption(id: Self.key($0), title: $0.name) }
    }

    var selectedIndex: Int {
      guard let highlighted = selection.highlightedID,
        let index = items.firstIndex(where: { Self.key($0) == highlighted })
      else { return 0 }
      return index
    }

    static func key(_ item: InputOption) -> String { "\(item.kind):\(item.id)" }
  }

  private let presenter = SuggestionPresenter()
  private var session: Session?
  private var queryRevision: UInt64 = 0
  private var pending: Task<Void, Never>?
  private var domain: Kind = .notes
  private var surface = "capture"
  private var candidates: (Bool) -> [InputOption] = { _ in [] }

  var isActive: Bool { session != nil }

  func configure(domain: Kind, surface: String, candidates: @escaping (Bool) -> [InputOption]) {
    if self.domain != domain || self.surface != surface { dismiss() }
    self.domain = domain
    self.surface = surface
    self.candidates = candidates
  }

  func dismiss() {
    pending?.cancel()
    pending = nil
    queryRevision &+= 1
    session = nil
    presenter.dismiss()
  }

  func titleFieldDidEndEditing() { dismiss() }

  func titleFieldSelectionDidChange(text: String, selection: NSRange, isComposing: Bool) {
    if isComposing {
      dismiss()
    } else if let active = session, active.text == text, active.caret != selection {
      dismiss()
    }
  }

  func titleFieldViewportDidChange(anchorRect: CGRect, in hostView: TitleCompletionHostView) {
    guard let active = session, !active.isStale else { return }
    _ = presenter.present(buildMenu(for: active), anchorRect: anchorRect, in: hostView, reposition: true)
  }

  func titleFieldHandleKey(_ key: TitleCompletionKey) -> Bool {
    guard var active = session else { return false }
    if active.isStale {
      if key == .escape {
        dismiss()
        return true
      }
      return false
    }
    switch key {
    case .escape:
      dismiss()
      return true
    case .up, .down:
      active.selection.moveHighlight(by: key == .up ? -1 : 1, in: active.options)
      session = active
      presenter.updateInPlace(buildMenu(for: active))
      return true
    case .tab, .enter:
      accept(active.selectedIndex)
      return true
    }
  }

  func titleFieldDidChange(
    text: String,
    selection: NSRange,
    isComposing: Bool,
    anchorRect: CGRect,
    in hostView: TitleCompletionHostView,
    editor: TaskTitleEditorAdapter
  ) {
    pending?.cancel()
    pending = nil
    queryRevision &+= 1
    let currentRevision = queryRevision
    guard !isComposing, selection.length == 0, !text.isEmpty else {
      dismiss()
      return
    }
    session?.isStale = true
    let caret = selection.location
    let domain = domain
    let surface = surface
    let references = text.contains("@") || text.contains("[[") || text.contains("/blocked:")
      || surface == "capture"
    let options = candidates(references)
    pending = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(20))
      guard !Task.isCancelled, let self, self.queryRevision == currentRevision else { return }
      let plan = await Task.detached(priority: .userInitiated) {
        InputPlan.read(text, domain, surface, options, caret: caret)
      }.value
      guard !Task.isCancelled, self.queryRevision == currentRevision else { return }
      self.apply(plan: plan, text: text, selection: selection, revision: currentRevision,
        anchorRect: anchorRect, in: hostView, editor: editor)
    }
  }

  private func apply(
    plan: InputPlan?,
    text: String,
    selection: NSRange,
    revision: UInt64,
    anchorRect: CGRect,
    in hostView: TitleCompletionHostView,
    editor: TaskTitleEditorAdapter
  ) {
    guard revision == queryRevision, let plan, !plan.matches.isEmpty,
      let start = plan.start, let length = plan.length
    else {
      dismiss()
      return
    }
    let range = NSRange(location: start, length: length)
    let items = plan.matches
    var nextSelection = HaruSelectionState<String>(highlightedID: session?.selection.highlightedID)
    nextSelection.reconcileHighlight(in: items.map { HaruSelectionOption(id: Session.key($0), title: $0.name) })
    let next = Session(
      revision: revision,
      text: text,
      caret: selection,
      range: range,
      items: items,
      selection: nextSelection,
      isStale: false,
      editor: editor
    )
    session = next
    if !presenter.present(buildMenu(for: next), anchorRect: anchorRect, in: hostView) {
      dismiss()
    }
  }

  private func accept(_ index: Int) {
    guard let active = session, !active.isStale, active.items.indices.contains(index) else {
      dismiss()
      return
    }
    let item = active.items[index]
    dismiss()
    guard let snapshot = active.editor.snapshot(), !snapshot.isComposing,
      snapshot.text == active.text, snapshot.selection == active.caret
    else { return }
    let ns = snapshot.text as NSString
    guard active.range.location != NSNotFound, NSMaxRange(active.range) <= ns.length,
      let insert = item.insert
    else { return }
    let replacement = insert + (item.kind == "command" ? "" : " ")
    _ = active.editor.replace(active.range, replacement)
  }

  private func buildMenu(for active: Session) -> SuggestionMenu {
    let rows = active.items.map { item in
      SuggestionMenu.Row(
        id: Session.key(item),
        name: item.name,
        symbol: inputCompletionSymbol(item),
        command: nil,
        isShortcut: false
      )
    }
    return SuggestionMenu(
      items: rows,
      selected: active.selectedIndex,
      onHover: { [weak self] row in
        guard let self, var current = self.session, current.revision == active.revision,
          current.items.indices.contains(row) else { return }
        let id = Session.key(current.items[row])
        guard current.selection.highlightedID != id else { return }
        current.selection.source = .pointer
        current.selection.highlightedID = id
        self.session = current
        self.presenter.updateInPlace(self.buildMenu(for: current))
      },
      choose: { [weak self] index in self?.accept(index) }
    )
  }

  private func inputCompletionSymbol(_ item: InputOption) -> String? {
    if let descriptor = EditorCommandRegistry.byID[item.id], item.kind == "command" {
      return descriptor.symbol
    }
    switch item.kind {
    case "tag", "label": return "tag"
    case "destination": return "folder"
    case "priority": return "flag"
    case "blocked": return "hand.raised"
    case "reference":
      switch item.domain {
      case .tasks: return "checkmark.circle"
      case .notes: return "doc.text"
      case .journal: return "book.closed"
      }
    case "date": return "calendar"
    case "person": return "at"
    default: return item.kind == "command" ? "link" : nil
    }
  }
}

#if TASKS
enum CompletionActivation: Equatable {
  case explicit
  case implicit
  case advisory
}

enum TaskCompletionAction: Equatable {
  case setDestination(String)
  case addLabel(String)
  case setPriority(Int)
  case setTaskDate(TaskDate)
  case setEstimate(Int)
  case setRecurrence(RepeatRule)
  case setReminder(Date)
  case addDependency(String)
  case insertText(String)
  case openTask(UUID)
}

struct TaskCompletionCandidate: Identifiable, Equatable {
  let id: String
  let title: String
  let secondaryText: String?
  let symbol: String?
  let tint: SuggestionTintColor?
  let replacementRange: NSRange
  let action: TaskCompletionAction
  var priorityGlyph: TaskPriorityGlyph? = nil
}

/// A validated, reversible domain mutation committed with the matching editor edit.
@MainActor struct TaskCompletionMutation {
  let apply: () -> Bool
  let revert: () -> Void
}

@MainActor private final class TaskCompletionUndo {
  private let mutation: TaskCompletionMutation

  init(_ mutation: TaskCompletionMutation) {
    self.mutation = mutation
  }

  func undo(_ manager: UndoManager?) {
    mutation.revert()
    if let manager {
      manager.registerUndo(withTarget: self) { $0.redo(manager) }
    }
  }

  func redo(_ manager: UndoManager?) {
    _ = mutation.apply()
    if let manager {
      manager.registerUndo(withTarget: self) { $0.undo(manager) }
    }
  }
}

/// `UndoManager` holds its target unowned; retain tokens until their actions are cleared.
@MainActor private enum TaskCompletionUndoStore {
  private final class Entry {
    weak var manager: UndoManager?
    var tokens: [TaskCompletionUndo] = []
    init(manager: UndoManager) { self.manager = manager }
  }

  private static var entries: [ObjectIdentifier: Entry] = [:]

  static func retain(_ token: TaskCompletionUndo, for manager: UndoManager) {
    prune()
    let key = ObjectIdentifier(manager)
    let entry = entries[key] ?? Entry(manager: manager)
    entry.tokens.append(token)
    entries[key] = entry
  }

  private static func prune() {
    entries = entries.filter { _, entry in
      guard let manager = entry.manager else { return false }
      return manager.canUndo || manager.canRedo
    }
  }
}

/// Shared native completion controller for task title editors, quick capture,
/// task composer, and inline creation surfaces. Uses `SuggestionPresenter`
/// and `HaruSelectionState` for candidate-only native presentation.
@MainActor final class TaskCompletionController: ObservableObject, TaskTitleCompletionDelegate {
  private struct Session {
    let revision: UInt64
    let text: String
    let caret: NSRange
    let activation: CompletionActivation
    let candidates: [TaskCompletionCandidate]
    var selection: HaruSelectionState<String>
    var isStale = false
    var editor: TaskTitleEditorAdapter

    var options: [HaruSelectionOption<String>] {
      candidates.map { HaruSelectionOption(id: $0.id, title: $0.title) }
    }

    var selectedIndex: Int {
      guard let highlighted = selection.highlightedID,
        let index = candidates.firstIndex(where: { $0.id == highlighted })
      else { return 0 }
      return index
    }
  }

  @Published private(set) var duplicateMatches: [Todo] = []

  private let presenter = SuggestionPresenter()
  private var session: Session?
  private var queryRevision: UInt64 = 0
  private var pending: Task<Void, Never>?
  private var duplicateTask: Task<Void, Never>?
  private weak var lastHostView: TitleCompletionHostView?
  private var lastAnchorRect: CGRect = .zero

  private weak var taskList: TaskList?
  private var excludingTaskID: UUID?
  private var enableDuplicates = false
  private var onAction: ((TaskCompletionAction) -> TaskCompletionMutation?)?
  private var referencePrewarm: Task<Void, Never>?

  var isActive: Bool { session != nil }

  func prepare() {
    presenter.prepare()
  }

  // The detail view owns this controller. Keep its stored callback independent
  // of the view and its state objects, including the controller itself.
  func configureTitle(for id: UUID, in library: TaskList) {
    configure(library: library, excludingTaskID: id) { [weak library] action in
      guard let library else { return nil }
      return Todo.prepareCompletionAction(action, to: id, in: library)
    }
  }

  func configure(
    library: TaskList,
    excludingTaskID: UUID? = nil,
    enableDuplicates: Bool = false,
    onAction: @escaping (TaskCompletionAction) -> TaskCompletionMutation?
  ) {
    if self.excludingTaskID != excludingTaskID {
      dismiss()
      if !duplicateMatches.isEmpty { duplicateMatches = [] }
    }
    self.taskList = library
    self.excludingTaskID = excludingTaskID
    self.enableDuplicates = enableDuplicates
    self.onAction = onAction
    prewarmReferenceOptions(library: library, excluding: excludingTaskID)
  }

  private func prewarmReferenceOptions(library: TaskList, excluding id: UUID?) {
    guard library.kind != .journal, library.cachedInputOptions(excluding: id) == nil else { return }
    referencePrewarm?.cancel()
    let snapshot = library.inputOptionSnapshot(excluding: id)
    let revision = library.libraryRevision
    referencePrewarm = Task { [weak library] in
      let options = await Task.detached(priority: .utility) {
        resolveInputOptions(snapshot)
      }.value
      guard !Task.isCancelled, let library, library.libraryRevision == revision,
        library.cachedInputOptions(excluding: id) == nil
      else { return }
      library.completionCache = (id, options)
    }
  }

  func dismiss() {
    pending?.cancel()
    pending = nil
    queryRevision &+= 1
    session = nil
    presenter.dismiss()
  }

  func titleFieldDidEndEditing() {
    dismiss()
    duplicateTask?.cancel()
    duplicateTask = nil
  }

  func titleFieldSelectionDidChange(text: String, selection: NSRange, isComposing: Bool) {
    if isComposing {
      dismiss()
      return
    }
    if let active = session, active.text == text, active.caret != selection {
      dismiss()
    }
  }

  func titleFieldViewportDidChange(anchorRect: CGRect, in hostView: TitleCompletionHostView) {
    guard let active = session, !active.isStale else { return }
    lastAnchorRect = anchorRect
    lastHostView = hostView
    _ = presenter.present(buildMenu(for: active), anchorRect: anchorRect, in: hostView, reposition: true)
  }

  func titleFieldHandleKey(_ key: TitleCompletionKey) -> Bool {
    guard var active = session else { return false }
    if active.isStale {
      if key == .escape {
        dismiss()
        return true
      }
      return false
    }
    switch key {
    case .escape:
      dismiss()
      return true
    case .up, .down:
      active.selection.moveHighlight(by: key == .up ? -1 : 1, in: active.options)
      session = active
      presenter.updateInPlace(buildMenu(for: active))
      return true
    case .tab:
      accept(index: active.selectedIndex)
      return true
    case .enter:
      // Implicit recognition never intercepts Enter so normal submission/editing works.
      guard active.activation == .explicit || active.activation == .advisory else {
        dismiss()
        return false
      }
      accept(index: active.selectedIndex)
      return true
    }
  }

  func titleFieldDidChange(
    text: String,
    selection: NSRange,
    isComposing: Bool,
    anchorRect: CGRect,
    in hostView: TitleCompletionHostView,
    editor: TaskTitleEditorAdapter
  ) {
    lastHostView = hostView
    lastAnchorRect = anchorRect
    pending?.cancel()
    pending = nil
    queryRevision &+= 1
    let currentRevision = queryRevision

    guard !isComposing, selection.length == 0, !text.isEmpty, let library = taskList else {
      dismiss()
      if !duplicateMatches.isEmpty { duplicateMatches = [] }
      return
    }

    // Mark any existing menu stale while async query runs to avoid flickering.
    session?.isStale = true

    let caret = selection.location
    let excludedID = excludingTaskID
    let needsReferences = text.contains("@") || text.contains("[[") || text.contains("/blocked:")
    let cached = needsReferences ? library.cachedInputOptions(excluding: excludedID) : nil
    let options = cached ?? (needsReferences ? [] : library.inputOptions(excluding: excludedID, references: false))
    let referenceSnapshot = needsReferences && cached == nil
      ? library.inputOptionSnapshot(excluding: excludedID) : nil
    let libraryRevision = library.libraryRevision

    pending = Task { [weak self, referenceSnapshot] in
      try? await Task.sleep(for: .milliseconds(20))
      guard !Task.isCancelled, let self, self.queryRevision == currentRevision else { return }
      let result = await Task.detached(priority: .userInitiated) {
        let options = referenceSnapshot.map(resolveInputOptions) ?? options
        return (InputPlan.read(text, .tasks, "capture", options, caret: caret), options)
      }.value
      guard !Task.isCancelled, self.queryRevision == currentRevision, let library = self.taskList else { return }
      if referenceSnapshot != nil, library.libraryRevision == libraryRevision, library.kind != .journal {
        library.completionCache = (excludedID, result.1)
      }
      self.apply(
        plan: result.0,
        text: text,
        selection: selection,
        revision: currentRevision,
        library: library,
        anchorRect: anchorRect,
        in: hostView,
        editor: editor
      )
    }

    if enableDuplicates {
      scheduleDuplicateCheck(text: text, library: library, excluding: excludedID)
    }
  }

  /// Presents duplicate advisory matches using the same shared `SuggestionPresenter`.
  func presentDuplicates(from anchorRect: CGRect, in hostView: TitleCompletionHostView) {
    guard !duplicateMatches.isEmpty, let library = taskList else { return }
    dismiss()
    queryRevision &+= 1
    let currentRevision = queryRevision
    let candidates = duplicateMatches.map { task -> TaskCompletionCandidate in
      let projectName = task.collectionID.flatMap { pid in
        library.catalog.records.first(where: { $0.id == pid && $0.removed != true })?.name
      }
      return TaskCompletionCandidate(
        id: "dup:\(task.id.uuidString)",
        title: task.title,
        secondaryText: projectName ?? "Inbox",
        symbol: task.completed != nil ? "checkmark.circle.fill" : "circle",
        tint: nil,
        replacementRange: NSRange(location: 0, length: 0),
        action: .openTask(task.id)
      )
    }
    var sel = HaruSelectionState<String>()
    sel.reconcileHighlight(in: candidates.map { HaruSelectionOption(id: $0.id, title: $0.title) })
    let next = Session(
      revision: currentRevision,
      text: "",
      caret: NSRange(location: 0, length: 0),
      activation: .advisory,
      candidates: candidates,
      selection: sel,
      isStale: false,
      editor: TaskTitleEditorAdapter(snapshot: { nil }, replace: { _, _ in false }, undoManager: { nil })
    )
    session = next
    _ = presenter.present(buildMenu(for: next), anchorRect: anchorRect, in: hostView)
  }

  /// Presents duplicate matches anchored to the most recent active title field.
  func presentDuplicatesFromLastAnchor() {
    guard let hostView = lastHostView else { return }
    presentDuplicates(from: lastAnchorRect, in: hostView)
  }

  #if os(macOS)
  /// Reusable `NSTextFieldDelegate.controlTextDidChange` hook for inline AppKit creation fields.
  func handleTextFieldChange(_ field: NSTextField, onReplaced: ((String) -> Void)? = nil) {
    guard let editor = field.currentEditor() as? NSTextView else { return }
    let composing = editor.hasMarkedText()
    let selection = editor.selectedRange()
    let anchor = TaskTitleField.caretAnchorRect(in: editor)
    titleFieldDidChange(
      text: editor.string,
      selection: selection,
      isComposing: composing,
      anchorRect: anchor,
      in: editor,
      editor: TaskTitleField.editorAdapter(for: field, editor: editor, onReplaced: onReplaced)
    )
  }

  /// Reusable `NSTextFieldDelegate.control(_:textView:doCommandBy:)` hook for inline AppKit fields.
  func handleTextFieldCommand(_ selector: Selector, textView: NSTextView) -> Bool {
    guard !textView.hasMarkedText() else { return false }
    switch selector {
    case #selector(NSResponder.moveUp(_:)):
      return titleFieldHandleKey(.up)
    case #selector(NSResponder.moveDown(_:)):
      return titleFieldHandleKey(.down)
    case #selector(NSResponder.insertTab(_:)):
      return titleFieldHandleKey(.tab)
    case #selector(NSResponder.cancelOperation(_:)):
      return titleFieldHandleKey(.escape)
    case #selector(NSResponder.insertNewline(_:)):
      return titleFieldHandleKey(.enter)
    default:
      return false
    }
  }
  #endif

  /// Prepares a validated, reversible mutation for an inline creation context.
  static func prepareAction(
    _ action: TaskCompletionAction,
    from context: TaskCreationContext,
    apply: @escaping (TaskCreationContext) -> Void,
    in library: TaskList
  ) -> TaskCompletionMutation? {
    if case .openTask(let id) = action {
      guard library.item(id) != nil else { return nil }
      return TaskCompletionMutation(
        apply: { library.selected = id; return true },
        revert: {})
    }
    var next = context
    guard applyAction(action, to: &next, in: library) else { return nil }
    let previous = context
    return TaskCompletionMutation(
      apply: { apply(next); return true },
      revert: { apply(previous) })
  }

  /// Accumulates an accepted completion action into a `TaskCreationContext` for inline creation rows.
  static func applyAction(
    _ action: TaskCompletionAction,
    to context: inout TaskCreationContext,
    in library: TaskList
  ) -> Bool {
    switch action {
    case .setDestination(let id):
      guard library.catalog.records.contains(where: { $0.id == id && $0.removed != true }) else { return false }
      context.projectId = id
      return true
    case .addLabel(let id):
      guard library.catalog.records.contains(where: { $0.id == id && $0.removed != true }) else { return false }
      if !context.labelIds.contains(id) { context.labelIds.append(id) }
      return true
    case .setPriority(let level):
      context.priority = level == 0 ? nil : level
      return true
    case .setTaskDate(let date):
      context.taskDate = date
      return true
    case .setEstimate(let minutes):
      context.estimate = minutes
      return true
    case .insertText:
      return true
    case .openTask(let id):
      library.selected = id
      return true
    case .setRecurrence, .setReminder, .addDependency:
      return false
    }
  }

  private func scheduleDuplicateCheck(text: String, library: TaskList, excluding: UUID?) {
    duplicateTask?.cancel()
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    // Suppress very short or generic titles.
    guard trimmed.count >= 5 else {
      if !duplicateMatches.isEmpty { duplicateMatches = [] }
      return
    }
    duplicateTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(320))
      guard !Task.isCancelled, let self, self.session == nil else { return }
      let lowered = trimmed.lowercased()
      let tokens = Set(lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 })
      guard !tokens.isEmpty else {
        if !duplicateMatches.isEmpty { self.duplicateMatches = [] }
        return
      }
      let ranked: [(Int, Todo)] = library.items.compactMap { item in
        guard !item.trashed, item.id != excluding else { return nil }
        let candidateTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !candidateTitle.isEmpty else { return nil }
        let isCompleted = item.completed != nil || item.canceled != nil
        if candidateTitle == lowered {
          return (isCompleted ? 50 : 100, item)
        }
        guard !isCompleted else { return nil }
        let itemTokens = Set(candidateTitle.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 })
        let overlap = tokens.intersection(itemTokens).count
        let ratio = Double(overlap) / Double(max(tokens.count, itemTokens.count))
        guard overlap >= 2 && ratio >= 0.6 else { return nil }
        return (Int(ratio * 80), item)
      }
      let matches = ranked.sorted { $0.0 > $1.0 }.prefix(4).map(\.1)
      if duplicateMatches != matches { self.duplicateMatches = matches }
    }
  }

  private func apply(
    plan: InputPlan?,
    text: String,
    selection: NSRange,
    revision: UInt64,
    library: TaskList,
    anchorRect: CGRect,
    in hostView: TitleCompletionHostView,
    editor: TaskTitleEditorAdapter
  ) {
    guard revision == queryRevision, let plan else {
      dismiss()
      return
    }

    var built: [TaskCompletionCandidate] = []
    let activation: CompletionActivation

    if !plan.matches.isEmpty, let start = plan.start, let length = plan.length {
      activation = .explicit
      let range = NSRange(location: start, length: length)
      let groupsByID = Dictionary(uniqueKeysWithValues: library.catalog.records.map { ($0.id, $0) })

      let trigger = (text as NSString).substring(with: range)
      for item in plan.matches {
        if let candidate = makeExplicitCandidate(
          from: item,
          range: range,
          trigger: trigger,
          groupsByID: groupsByID,
          library: library
        ) {
          built.append(candidate)
        }
      }
    } else if !plan.spans.isEmpty {
      // Conservative implicit recognition: only surface scheduling/duration/recurrence/reminder
      // spans that touch or immediately precede the caret.
      let caret = selection.location
      let relevantSpans = plan.spans.filter { span in
        let spanEnd = span.start + span.length
        return caret >= span.start && caret <= spanEnd + 1
      }
      activation = .implicit
      for span in relevantSpans {
        let range = NSRange(location: span.start, length: span.length)
        if let candidate = makeImplicitCandidate(for: span, range: range) {
          built.append(candidate)
        }
      }
    } else {
      dismiss()
      return
    }

    guard !built.isEmpty else {
      dismiss()
      return
    }

    // Hide duplicate advisory while token completion is active.
    if !duplicateMatches.isEmpty { duplicateMatches = [] }

    var nextSelection = HaruSelectionState<String>(highlightedID: session?.selection.highlightedID)
    let nextOptions = built.map { HaruSelectionOption(id: $0.id, title: $0.title) }
    nextSelection.reconcileHighlight(in: nextOptions)

    let next = Session(
      revision: revision,
      text: text,
      caret: selection,
      activation: activation,
      candidates: built,
      selection: nextSelection,
      isStale: false,
      editor: editor
    )
    session = next
    if !presenter.present(buildMenu(for: next), anchorRect: anchorRect, in: hostView) {
      dismiss()
    }
  }

  private func linkedTask(_ reference: String, in library: TaskList) -> Todo? {
    guard let url = URL(string: reference), let id = Kind.tasks.entityID(url) else { return nil }
    return library.item(id)
  }

  private func makeExplicitCandidate(
    from item: InputOption,
    range: NSRange,
    trigger: String,
    groupsByID: [String: CollectionRecord],
    library: TaskList
  ) -> TaskCompletionCandidate? {
    switch item.kind {
    case "destination":
      let record = groupsByID[item.id]
      let tint: SuggestionTintColor? = record.map {
        #if os(macOS)
        NSColor($0.listTintColor)
        #else
        UIColor($0.listTintColor)
        #endif
      }
      if trigger.hasPrefix("@") {
        // Explicit mentions insert a reference instead of classifying the current task.
        let insert = item.insert ?? "@\(item.name)"
        return TaskCompletionCandidate(
          id: "mention:\(item.id)",
          title: item.name,
          secondaryText: nil,
          symbol: record?.listIconName ?? "folder",
          tint: tint,
          replacementRange: range,
          action: .insertText(insert + " ")
        )
      }
      return TaskCompletionCandidate(
        id: "dest:\(item.id)",
        title: item.name,
        secondaryText: nil,
        symbol: record?.listIconName ?? "folder",
        tint: tint,
        replacementRange: range,
        action: .setDestination(item.id)
      )
    case "tag":
      let record = groupsByID[item.id]
      let tint: SuggestionTintColor? = record.map {
        #if os(macOS)
        NSColor($0.listTintColor)
        #else
        UIColor($0.listTintColor)
        #endif
      }
      return TaskCompletionCandidate(
        id: "tag:\(item.id)",
        title: item.name,
        secondaryText: nil,
        symbol: "tag",
        tint: tint,
        replacementRange: range,
        action: .addLabel(item.id)
      )
    case "priority":
      let level: Int
      switch item.id.lowercased() {
      case "high", "3": level = 3
      case "medium", "2": level = 2
      case "low", "1": level = 1
      default: level = 0
      }
      let glyph = TaskPriorityGlyph(priority: level)
      let tint: SuggestionTintColor = {
        #if os(macOS)
        glyph.nsColor
        #else
        UIColor(glyph.color)
        #endif
      }()
      return TaskCompletionCandidate(
        id: "priority:\(level)",
        title: glyph.title,
        secondaryText: nil,
        symbol: nil,
        tint: tint,
        replacementRange: range,
        action: .setPriority(level),
        priorityGlyph: glyph
      )
    case "blocked":
      let rawID = item.id.split(separator: "/").last.map(String.init) ?? item.id
      let task = linkedTask(item.id, in: library)
      let identifier = task.flatMap { library.catalog.identifier(for: $0) }
      return TaskCompletionCandidate(
        id: "blocked:\(rawID)",
        title: item.name,
        secondaryText: identifier,
        symbol: "hand.raised",
        tint: nil,
        replacementRange: range,
        action: .addDependency(rawID)
      )
    case "reference":
      guard let insert = item.insert else { return nil }
      let task = linkedTask(item.id, in: library)
      let identifier = task.flatMap { library.catalog.identifier(for: $0) } ?? item.domain.singular.capitalized
      return TaskCompletionCandidate(
        id: "ref:\(item.id)",
        title: item.name,
        secondaryText: identifier,
        symbol: item.domain == .tasks ? "checkmark.circle" : "doc.text",
        tint: nil,
        replacementRange: range,
        action: .insertText(insert + " ")
      )
    default:
      guard let insert = item.insert else { return nil }
      return TaskCompletionCandidate(
        id: "\(item.kind):\(item.id)",
        title: item.name,
        secondaryText: nil,
        symbol: nil,
        tint: nil,
        replacementRange: range,
        action: .insertText(item.kind == "person" ? insert + " " : insert)
      )
    }
  }

  private func makeImplicitCandidate(
    for span: InputPlan.Span,
    range: NSRange
  ) -> TaskCompletionCandidate? {
    // Only accept a span using its own parse; aggregate fields mix sibling spans.
    guard let fields = span.fields else { return nil }
    switch span.kind {
    case "taskDate", "time", "date", "due", "schedule":
      guard let date = fields.taskDate else { return nil }
      let (title, source) = datePresentation(date, source: span.text)
      return TaskCompletionCandidate(
        id: "date:\(span.start):\(span.length)",
        title: title,
        secondaryText: source,
        symbol: "calendar",
        tint: nil,
        replacementRange: range,
        action: .setTaskDate(date)
      )
    case "estimate":
      guard let minutes = fields.estimate, minutes > 0 else { return nil }
      return TaskCompletionCandidate(
        id: "estimate:\(span.start):\(span.length)",
        title: "Estimate \(span.text)",
        secondaryText: "\(minutes)m",
        symbol: "clock",
        tint: nil,
        replacementRange: range,
        action: .setEstimate(minutes)
      )
    case "recurrence":
      guard let rule = fields.recurrence else { return nil }
      return TaskCompletionCandidate(
        id: "recurrence:\(span.start):\(span.length)",
        title: "Repeat \(span.text)",
        secondaryText: nil,
        symbol: "repeat",
        tint: nil,
        replacementRange: range,
        action: .setRecurrence(rule)
      )
    case "reminder":
      guard let reminder = fields.reminder else { return nil }
      let formatted = reminder.formatted(date: .abbreviated, time: .shortened)
      return TaskCompletionCandidate(
        id: "reminder:\(span.start):\(span.length)",
        title: "Remind \(span.text)",
        secondaryText: formatted,
        symbol: "bell",
        tint: nil,
        replacementRange: range,
        action: .setReminder(reminder)
      )
    default:
      return nil
    }
  }

  private func datePresentation(_ date: TaskDate, source: String) -> (String, String) {
    let day = Date.FormatStyle.dateTime.month(.abbreviated).day()
    let dayTime = Date.FormatStyle.dateTime.month(.abbreviated).day().hour().minute()
    let time = Date.FormatStyle.dateTime.hour().minute()
    switch date.kind {
    case .day:
      return ("Due \(date.start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))", source)
    case .instant:
      return ("Due \(date.start.formatted(dayTime))", source)
    case .dayRange:
      let end = date.end ?? date.start
      return ("Due \(date.start.formatted(day)) – \(end.formatted(day))", source)
    case .timeRange:
      let end = date.end ?? date.start
      if Calendar.current.isDate(date.start, inSameDayAs: end) {
        return ("Due \(date.start.formatted(day)) \(date.start.formatted(time))–\(end.formatted(time))", source)
      }
      return ("Due \(date.start.formatted(dayTime)) – \(end.formatted(dayTime))", source)
    }
  }

  private func buildMenu(for active: Session) -> SuggestionMenu {
    let rows = active.candidates.map { candidate in
      SuggestionMenu.Row(
        id: candidate.id,
        name: candidate.title,
        symbol: candidate.symbol,
        tint: candidate.tint,
        taskPriorityGlyph: candidate.priorityGlyph,
        command: candidate.secondaryText,
        isShortcut: false
      )
    }
    return SuggestionMenu(
      items: rows,
      selected: active.selectedIndex,
      onHover: { [weak self] row in
        guard let self, var current = self.session,
          current.revision == active.revision,
          current.candidates.indices.contains(row) else { return }
        let hoveredID = current.candidates[row].id
        guard current.selection.highlightedID != hoveredID else { return }
        current.selection.source = .pointer
        current.selection.highlightedID = hoveredID
        self.session = current
        self.presenter.updateInPlace(self.buildMenu(for: current))
      },
      choose: { [weak self] index in
        self?.accept(index: index)
      }
    )
  }

  private func accept(index: Int) {
    guard let active = session, !active.isStale, active.candidates.indices.contains(index) else {
      dismiss()
      return
    }
    let candidate = active.candidates[index]
    dismiss()

    if case .openTask = candidate.action {
      if let mutation = onAction?(candidate.action) { _ = mutation.apply() }
      return
    }
    // Independently validate the live editor immediately before committing. A stale
    // replacement range or a moved caret must never mutate task properties.
    guard let snapshot = active.editor.snapshot(), !snapshot.isComposing,
      snapshot.text == active.text, snapshot.selection == active.caret
    else { return }
    let ns = snapshot.text as NSString
    guard candidate.replacementRange.location != NSNotFound,
      NSMaxRange(candidate.replacementRange) <= ns.length
    else { return }

    if case .insertText(let text) = candidate.action {
      _ = active.editor.replace(candidate.replacementRange, text)
      return
    }
    let adjusted = expandedRemovalRange(candidate.replacementRange, in: snapshot.text)
    guard NSMaxRange(adjusted) <= ns.length else { return }
    guard let mutation = onAction?(candidate.action) else { return }

    // One undo group covers both the property mutation and the matching trigger removal.
    let manager = active.editor.undoManager()
    let grouped = manager != nil
    if grouped { manager?.beginUndoGrouping() }
    guard mutation.apply() else {
      if grouped { manager?.endUndoGrouping() }
      return
    }
    if active.editor.replace(adjusted, "") {
      if let manager {
        let token = TaskCompletionUndo(mutation)
        TaskCompletionUndoStore.retain(token, for: manager)
        manager.registerUndo(withTarget: token) { token in token.undo(manager) }
        manager.setActionName(String(localized: "Accept completion"))
      }
    } else {
      mutation.revert()
    }
    if grouped { manager?.endUndoGrouping() }
  }

  /// Trims one adjacent space when removing a token so "Review ~har" becomes "Review" cleanly.
  private func expandedRemovalRange(_ range: NSRange, in text: String) -> NSRange {
    let ns = text as NSString
    guard range.location != NSNotFound, NSMaxRange(range) <= ns.length else { return range }
    if range.location > 0 && ns.character(at: range.location - 1) == 32 {
      return NSRange(location: range.location - 1, length: range.length + 1)
    }
    if NSMaxRange(range) < ns.length && ns.character(at: NSMaxRange(range)) == 32 {
      return NSRange(location: range.location, length: range.length + 1)
    }
    return range
  }
}

extension Todo {
  /// Validates and prepares a reversible `TaskCompletionAction` without mutating the library yet.
  @MainActor static func prepareCompletionAction(
    _ action: TaskCompletionAction,
    to taskID: UUID,
    in library: TaskList
  ) -> TaskCompletionMutation? {
    guard let previous = library.item(taskID), !previous.trashed else { return nil }
    if case .openTask(let id) = action {
      guard library.item(id) != nil else { return nil }
      return TaskCompletionMutation(
        apply: { library.selected = id; return true },
        revert: {})
    }
    var next = previous
    switch action {
    case .setDestination(let id):
      guard library.catalog.records.contains(where: { $0.id == id && $0.removed != true }) else { return nil }
      next.collectionID = id
      next.project = ""
    case .addLabel(let id):
      guard library.catalog.records.contains(where: { $0.id == id && $0.removed != true }) else { return nil }
      let existing = Set(next.tagIDs ?? [])
      if !existing.contains(id) {
        next.tagIDs = Array(existing.union([id])).sorted()
      }
    case .setPriority(let level):
      next.priority = level == 0 ? nil : level
    case .setTaskDate(let date):
      next.taskDate = date
    case .setEstimate(let minutes):
      next.estimate = minutes
    case .setRecurrence(let rule):
      next.recurrence = rule
    case .setReminder(let reminder):
      next.reminder = reminder
    case .addDependency(let depID):
      let existing = Set(next.dependencies ?? [])
      if !existing.contains(depID) {
        next.dependencies = Array(existing.union([depID])).sorted()
      }
    case .insertText, .openTask:
      return TaskCompletionMutation(apply: { true }, revert: {})
    }
    func applyChange(_ target: inout Todo, forward: Bool) {
      let source = forward ? next : previous
      switch action {
      case .setDestination:
        target.collectionID = source.collectionID
        target.project = source.project
      case .addLabel:
        target.tagIDs = source.tagIDs
      case .setPriority:
        target.priority = source.priority
      case .setTaskDate:
        target.taskDate = source.taskDate
      case .setEstimate:
        target.estimate = source.estimate
      case .setRecurrence:
        target.recurrence = source.recurrence
      case .setReminder:
        target.reminder = source.reminder
      case .addDependency:
        target.dependencies = source.dependencies
      case .insertText, .openTask:
        break
      }
    }
    return TaskCompletionMutation(
      apply: {
        guard var current = library.item(taskID), !current.trashed else { return false }
        applyChange(&current, forward: true)
        library.save(current)
        return true
      },
      revert: {
        guard var current = library.item(taskID), !current.trashed else { return }
        applyChange(&current, forward: false)
        library.save(current)
      })
  }
}
#endif

#if DEBUG && TASKS
extension InputPlan {
  // Exercise the real bridge without creating tasks or scheduling notifications.
  static func calendarProbe() -> String {
    let calendars = [
      "hijri", "이슬람력", "ヒジュラ暦", "回历", "hégira", "hégira", "hégire",
      "islamischer kalender", "egira", "islamitische kalender", "хиджра", "هجري",
      "हिजरी", "hồi lịch", "ฮิจเราะห์", "hicri", "hijriah"
    ]
    var checks = calendars.map { ($0 + " 1448-10-01", "2027-03-09") }
    checks += [
      ("음력 2027년 1월 1일", "2027-02-07"), ("农历2027年1月1日", "2027-02-06"),
      ("令和9年1月1日", "2027-01-01"), ("설날 2027", "2027-02-07"),
      ("christmas 2027", "2027-12-25"), ("พ.ศ. ๒๕๗๐-๐๑-๐๑", "2027-01-01")
    ]
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    for (index, check) in checks.enumerated() {
      let date = check.1.split(separator: "-").compactMap { Int($0) }
      let expected = calendar.date(from: DateComponents(
        year: date[0], month: date[1], day: date[2], hour: 15, minute: 30))
      guard let plan = read("Review " + check.0 + " 15:30 10분 전 알림", .tasks, "capture", []),
        plan.title == "Review", let start = plan.fields.taskDate?.start, start == expected,
        plan.fields.reminder == start.addingTimeInterval(-600)
      else { return "FAIL calendar case \(index)" }
    }
    guard let next = read("Review US: next business day", .tasks, "capture", []),
      next.title == "Review", let work = next.fields.taskDate?.start,
      (2...6).contains(calendar.component(.weekday, from: work)),
      let half = read("Review 반 시간 후", .tasks, "capture", []),
      let planned = half.fields.taskDate?.start, abs(planned.timeIntervalSinceNow - 1800) < 10
    else { return "FAIL business day or relative time" }
    return "PASS calendar cases=\(checks.count + 2)"
  }
}
#endif
