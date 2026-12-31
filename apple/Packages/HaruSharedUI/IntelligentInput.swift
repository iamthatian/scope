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

extension Library {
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
    var replace: (NSRange, String) -> Void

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
  private var onAction: ((TaskCompletionAction) -> Bool)?

  var isActive: Bool { session != nil }

  func configure(
    library: TaskList,
    excludingTaskID: UUID? = nil,
    enableDuplicates: Bool = false,
    onAction: @escaping (TaskCompletionAction) -> Bool
  ) {
    if self.excludingTaskID != excludingTaskID {
      dismiss()
      duplicateMatches = []
    }
    self.taskList = library
    self.excludingTaskID = excludingTaskID
    self.enableDuplicates = enableDuplicates
    self.onAction = onAction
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
    if let active = session, active.caret != selection || active.text != text {
      dismiss()
    }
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
    replace: @escaping (NSRange, String) -> Void
  ) {
    lastHostView = hostView
    lastAnchorRect = anchorRect
    pending?.cancel()
    pending = nil
    queryRevision &+= 1
    let currentRevision = queryRevision

    guard !isComposing, selection.length == 0, !text.isEmpty, let library = taskList else {
      dismiss()
      duplicateMatches = []
      return
    }

    // Mark any existing menu stale while async query runs to avoid flickering.
    session?.isStale = true

    let caret = selection.location
    let excludedID = excludingTaskID
    let needsReferences = text.contains("@") || text.contains("[[") || text.contains("/blocked:")
    let options = library.inputOptions(excluding: excludedID, references: needsReferences)

    pending = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(20))
      guard !Task.isCancelled, let self, self.queryRevision == currentRevision else { return }
      let plan = await Task.detached(priority: .userInitiated) {
        InputPlan.read(text, .tasks, "capture", options, caret: caret)
      }.value
      guard !Task.isCancelled, self.queryRevision == currentRevision, let library = self.taskList else { return }
      self.apply(
        plan: plan,
        text: text,
        selection: selection,
        revision: currentRevision,
        library: library,
        anchorRect: anchorRect,
        in: hostView,
        replace: replace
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
      replace: { _, _ in }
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
      in: editor
    ) { [weak field, weak editor] range, replacement in
      guard let editor, let storage = editor.textStorage,
        range.location != NSNotFound, NSMaxRange(range) <= storage.length else { return }
      if editor.shouldChangeText(in: range, replacementString: replacement) {
        storage.replaceCharacters(in: range, with: replacement)
        editor.didChangeText()
        let newCaret = NSRange(location: range.location + (replacement as NSString).length, length: 0)
        editor.setSelectedRange(newCaret)
        if let field { onReplaced?(field.stringValue) }
      }
    }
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
      duplicateMatches = []
      return
    }
    duplicateTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(320))
      guard !Task.isCancelled, let self, self.session == nil else { return }
      let lowered = trimmed.lowercased()
      let tokens = Set(lowered.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { $0.count >= 3 })
      guard !tokens.isEmpty else {
        self.duplicateMatches = []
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
      self.duplicateMatches = ranked.sorted { $0.0 > $1.0 }.prefix(4).map(\.1)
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
    replace: @escaping (NSRange, String) -> Void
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
      let tasksByLink = Dictionary(
        library.items.filter { !$0.trashed }.map { ($0.referenceText, $0) },
        uniquingKeysWith: { first, _ in first }
      )

      for item in plan.matches {
        if let candidate = makeExplicitCandidate(
          from: item,
          range: range,
          groupsByID: groupsByID,
          tasksByLink: tasksByLink,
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
        if let candidate = makeImplicitCandidate(for: span, range: range, fields: plan.fields) {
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
    duplicateMatches = []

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
      replace: replace
    )
    session = next
    if !presenter.present(buildMenu(for: next), anchorRect: anchorRect, in: hostView) {
      dismiss()
    }
  }

  private func makeExplicitCandidate(
    from item: InputOption,
    range: NSRange,
    groupsByID: [String: CollectionRecord],
    tasksByLink: [String: Todo],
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
        symbol: level == 0 ? "flag.slash" : "flag.fill",
        tint: tint,
        replacementRange: range,
        action: .setPriority(level)
      )
    case "blocked":
      let rawID = item.id.split(separator: "/").last.map(String.init) ?? item.id
      let task = tasksByLink[item.id]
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
      let task = tasksByLink[item.id]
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
        action: .insertText(insert)
      )
    }
  }

  private func makeImplicitCandidate(
    for span: InputPlan.Span,
    range: NSRange,
    fields: InputPlan.Fields
  ) -> TaskCompletionCandidate? {
    switch span.kind {
    case "taskDate", "date", "due", "schedule":
      guard let date = fields.taskDate else { return nil }
      let formatted = date.start.formatted(.dateTime.month(.abbreviated).day())
      return TaskCompletionCandidate(
        id: "date:\(span.start):\(span.length)",
        title: "Due \(span.text)",
        secondaryText: formatted,
        symbol: "calendar",
        tint: nil,
        replacementRange: range,
        action: .setTaskDate(date)
      )
    case "estimate":
      guard let minutes = fields.estimate, minutes > 0 else { return nil }
      return TaskCompletionCandidate(
        id: "estimate:\(minutes)",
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
        id: "recurrence:\(span.start)",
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
        id: "reminder:\(span.start)",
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

  private func buildMenu(for active: Session) -> SuggestionMenu {
    let rows = active.candidates.map { candidate in
      SuggestionMenu.Row(
        id: candidate.id,
        name: candidate.title,
        symbol: candidate.symbol,
        tint: candidate.tint,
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

    if case .insertText(let text) = candidate.action {
      active.replace(candidate.replacementRange, text)
      return
    }
    if case .openTask = candidate.action {
      _ = onAction?(candidate.action)
      return
    }
    // Validate and commit the domain mutation BEFORE removing the trigger range so
    // failed/stale actions never consume the user's typed text.
    guard onAction?(candidate.action) == true else { return }
    let adjusted = expandedRemovalRange(candidate.replacementRange, in: active.text)
    active.replace(adjusted, "")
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
  /// Applies a typed `TaskCompletionAction` directly to a task after validating against `library`.
  @MainActor static func applyCompletionAction(
    _ action: TaskCompletionAction,
    to taskID: UUID,
    in library: TaskList
  ) -> Bool {
    guard var task = library.item(taskID), !task.trashed else { return false }
    switch action {
    case .setDestination(let id):
      guard library.catalog.records.contains(where: { $0.id == id && $0.removed != true }) else { return false }
      task.collectionID = id
      task.project = ""
    case .addLabel(let id):
      guard library.catalog.records.contains(where: { $0.id == id && $0.removed != true }) else { return false }
      let existing = Set(task.tagIDs ?? [])
      if !existing.contains(id) {
        task.tagIDs = Array(existing.union([id])).sorted()
      }
    case .setPriority(let level):
      task.priority = level == 0 ? nil : level
    case .setTaskDate(let date):
      task.taskDate = date
    case .setEstimate(let minutes):
      task.estimate = minutes
    case .setRecurrence(let rule):
      task.recurrence = rule
    case .setReminder(let reminder):
      task.reminder = reminder
    case .addDependency(let depID):
      let existing = Set(task.dependencies ?? [])
      if !existing.contains(depID) {
        task.dependencies = Array(existing.union([depID])).sorted()
      }
    case .insertText, .openTask:
      return true
    }
    library.save(task)
    return true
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
