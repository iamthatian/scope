import LocalAuthentication
import SwiftUI

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

extension EntityRef {
  var embedID: String {
    let prefix: String
    switch domain {
    case .tasks: prefix = "task_"
    case .notes: prefix = "note_"
    case .journal: prefix = "journal_"
    }
    return prefix + id.uuidString
  }

  static func fromEmbedID(_ raw: String) -> EntityRef? {
    let domain: Kind
    let rest: Substring
    if raw.hasPrefix("task_") {
      domain = .tasks
      rest = raw.dropFirst(5)
    } else if raw.hasPrefix("note_") {
      domain = .notes
      rest = raw.dropFirst(5)
    } else if raw.hasPrefix("journal_") {
      domain = .journal
      rest = raw.dropFirst(8)
    } else {
      return nil
    }
    guard let uuid = UUID(uuidString: String(rest)) else { return nil }
    return EntityRef(domain: domain, id: uuid)
  }
}

struct EntityEmbedSnapshot: Equatable {
  let ref: EntityRef
  let title: String
  let subtitle: String
  var completed = false
  var canceled = false
  var trashed = false
  var locked = false
  var unavailable = false
}

struct EntityEmbedCandidate: Identifiable, Hashable {
  let ref: EntityRef
  let title: String
  let subtitle: String
  var completed = false
  var identifiers: [String] = []
  var id: String { ref.embedID }
}

@MainActor final class EntityEmbedStore: ObservableObject {
  static let shared = EntityEmbedStore()

  @Published private(set) var revision = 0
  @Published private(set) var journalUnlocked = false
  @Published var error: String?

  private var taskCatalog = Catalog()
  private var tasksCache: [UUID: Todo]?
  private var notesCache: [UUID: Note]?
  private var journalCache: [UUID: Entry]?
  private var inaccessible = Set<Kind>()
  private var notifyTokens: [Int32] = []
  private var authenticating = false

  private init() {
    for kind in Kind.allCases {
      var token: Int32 = 0
      notify_register_dispatch(kind.scheme + ".changed", &token, .main) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.invalidate(kind)
        }
      }
      if token != 0 { notifyTokens.append(token) }
    }
    #if os(macOS)
      NotificationCenter.default.addObserver(
        forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          guard let self, !self.authenticating else { return }
          self.lockJournalSession()
        }
      }
    #else
      NotificationCenter.default.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { [weak self] _ in
        Task { @MainActor [weak self] in
          self?.lockJournalSession()
        }
      }
    #endif
  }

  var isJournalLocked: Bool {
    #if JOURNAL
      return Privacy.shared.locked
    #else
      return Privacy.isJournalLockEnabled && !journalUnlocked
    #endif
  }

  func lockJournalSession() {
    guard journalUnlocked else { return }
    journalUnlocked = false
    journalCache = nil
    revision += 1
  }

  func unlockJournal() async {
    guard isJournalLocked, !authenticating else { return }
    authenticating = true
    defer { authenticating = false }
    #if JOURNAL
      await Privacy.shared.authenticate()
      revision += 1
    #else
      let auth = LAContext()
      do {
        let ok = try await auth.evaluatePolicy(
          .deviceOwnerAuthentication,
          localizedReason: "Unlock embedded journal entry")
        if ok {
          journalUnlocked = true
          journalCache = nil
          inaccessible.remove(.journal)
          error = nil
          revision += 1
        }
      } catch {
        self.error = error.localizedDescription
      }
    #endif
  }

  func invalidate(_ kind: Kind? = nil) {
    if let kind {
      switch kind {
      case .tasks: tasksCache = nil
      case .notes: notesCache = nil
      case .journal: journalCache = nil
      }
      inaccessible.remove(kind)
    } else {
      tasksCache = nil
      notesCache = nil
      journalCache = nil
      inaccessible.removeAll()
    }
    revision += 1
  }

  private func loadTasks(force: Bool = false) -> [UUID: Todo]? {
    if !force, let tasksCache { return tasksCache }
    if !force, inaccessible.contains(.tasks) { return nil }
    do {
      let req = try Storage.Request(.tasks, .load(version: nil))
      let reply = try Storage.perform(req, as: Todo.self)
      taskCatalog = Catalog(records: reply.groups ?? [])
      let rows = reply.rows ?? []
      let map = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
      tasksCache = map
      return map
    } catch {
      inaccessible.insert(.tasks)
      return nil
    }
  }

  private func loadNotes(force: Bool = false) -> [UUID: Note]? {
    if !force, let notesCache { return notesCache }
    if !force, inaccessible.contains(.notes) { return nil }
    do {
      let req = try Storage.Request(.notes, .load(version: nil))
      let rows = try Storage.perform(req, as: Note.self).rows ?? []
      let map = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
      notesCache = map
      return map
    } catch {
      inaccessible.insert(.notes)
      return nil
    }
  }

  private func loadJournal(force: Bool = false) -> [UUID: Entry]? {
    guard !isJournalLocked else { return nil }
    if !force, let journalCache { return journalCache }
    if !force, inaccessible.contains(.journal) { return nil }
    do {
      let req = try Storage.Request(.journal, .load(version: nil))
      let rows = try Storage.perform(req, as: Entry.self).rows ?? []
      let map = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
      journalCache = map
      return map
    } catch {
      inaccessible.insert(.journal)
      return nil
    }
  }

  func snapshot(for ref: EntityRef) -> EntityEmbedSnapshot {
    switch ref.domain {
    case .tasks:
      guard let map = loadTasks() else {
        return EntityEmbedSnapshot(
          ref: ref, title: "Task", subtitle: "Open in Haru Tasks")
      }
      guard let todo = map[ref.id] else {
        return EntityEmbedSnapshot(
          ref: ref, title: "Task unavailable", subtitle: "Removed or not yet synced",
          unavailable: true)
      }
      if todo.trashed {
        return EntityEmbedSnapshot(
          ref: ref, title: todo.title.isEmpty ? "Untitled task" : todo.title,
          subtitle: "In Trash", trashed: true)
      }
      var parts = [taskCatalog.identifier(for: todo)].compactMap { $0 }
      if todo.canceled != nil {
        parts.append("Canceled")
      } else if let done = todo.completed {
        parts.append("Done " + done.formatted(date: .abbreviated, time: .omitted))
      } else if let planned = todo.planned {
        parts.append("Planned " + planned.formatted(date: .abbreviated, time: .omitted))
      } else if let due = todo.date {
        parts.append("Due " + due.formatted(date: .abbreviated, time: .omitted))
      } else {
        parts.append("Haru Tasks")
      }
      return EntityEmbedSnapshot(
        ref: ref,
        title: todo.title.isEmpty ? "Untitled task" : todo.title,
        subtitle: parts.joined(separator: " · "),
        completed: todo.completed != nil,
        canceled: todo.canceled != nil)

    case .notes:
      guard let map = loadNotes() else {
        return EntityEmbedSnapshot(
          ref: ref, title: "Note", subtitle: "Open in Haru Notes")
      }
      guard let note = map[ref.id] else {
        return EntityEmbedSnapshot(
          ref: ref, title: "Note unavailable", subtitle: "Removed or not yet synced",
          unavailable: true)
      }
      if note.trashed {
        return EntityEmbedSnapshot(
          ref: ref, title: note.name, subtitle: "In Trash", trashed: true)
      }
      let snippet = firstLineSnippet(note.body)
      let subtitle =
        snippet.isEmpty
        ? "Updated " + note.modified.formatted(date: .abbreviated, time: .omitted)
        : snippet
      return EntityEmbedSnapshot(ref: ref, title: note.name, subtitle: subtitle)

    case .journal:
      if isJournalLocked {
        return EntityEmbedSnapshot(
          ref: ref,
          title: "Locked Journal Entry",
          subtitle: "Authenticate to view",
          locked: true)
      }
      guard let map = loadJournal() else {
        return EntityEmbedSnapshot(
          ref: ref, title: "Journal entry", subtitle: "Open in Haru Journal")
      }
      guard let entry = map[ref.id] else {
        return EntityEmbedSnapshot(
          ref: ref, title: "Entry unavailable", subtitle: "Removed or not yet synced",
          unavailable: true)
      }
      if entry.trashed {
        return EntityEmbedSnapshot(
          ref: ref,
          title: entry.date.formatted(date: .abbreviated, time: .omitted),
          subtitle: "In Trash", trashed: true)
      }
      let title = entry.date.formatted(date: .long, time: .omitted)
      let snippet = firstLineSnippet(entry.body)
      return EntityEmbedSnapshot(
        ref: ref,
        title: title,
        subtitle: snippet.isEmpty ? "Haru Journal" : snippet)
    }
  }

  func candidates(for kind: Kind, excluding: UUID? = nil)
    -> (items: [EntityEmbedCandidate], locked: Bool, inaccessible: Bool)
  {
    switch kind {
    case .tasks:
      guard let map = loadTasks(force: true) else { return ([], false, true) }
      let rows = map.values
        .filter { !$0.trashed && $0.canceled == nil && $0.id != excluding }
        .sorted { a, b in
          if (a.completed == nil) != (b.completed == nil) { return a.completed == nil }
          return a.modified > b.modified
        }
      return (
        rows.map { row in
          let sub: String
          if let planned = row.planned {
            sub = planned.formatted(date: .abbreviated, time: .omitted)
          } else if let due = row.date {
            sub = "Due " + due.formatted(date: .abbreviated, time: .omitted)
          } else {
            sub = row.completed != nil ? "Completed" : "Task"
          }
          return EntityEmbedCandidate(
            ref: row.ref,
            title: row.title.isEmpty ? "Untitled task" : row.title,
            subtitle: [taskCatalog.identifier(for: row), sub].compactMap { $0 }.joined(separator: " · "),
            completed: row.completed != nil, identifiers: taskCatalog.taskIdentifiers(for: row))
        }, false, false
      )

    case .notes:
      guard let map = loadNotes(force: true) else { return ([], false, true) }
      let rows = map.values
        .filter { !$0.trashed && $0.id != excluding }
        .sorted { $0.modified > $1.modified }
      return (
        rows.map { row in
          let snippet = firstLineSnippet(row.body)
          return EntityEmbedCandidate(
            ref: row.ref,
            title: row.name,
            subtitle: snippet.isEmpty
              ? row.modified.formatted(date: .abbreviated, time: .omitted) : snippet)
        }, false, false
      )

    case .journal:
      if isJournalLocked { return ([], true, false) }
      guard let map = loadJournal(force: true) else { return ([], false, true) }
      let rows = map.values
        .filter { !$0.trashed && $0.id != excluding }
        .sorted { $0.date > $1.date }
      return (
        rows.map { row in
          let snippet = firstLineSnippet(row.body)
          return EntityEmbedCandidate(
            ref: row.ref,
            title: row.date.formatted(date: .long, time: .omitted),
            subtitle: snippet.isEmpty ? "Journal entry" : snippet)
        }, false, false
      )
    }
  }

  func toggleTask(_ id: UUID) {
    guard let map = loadTasks(force: true), let todo = map[id], !todo.trashed, todo.canceled == nil
    else { return }
    do {
      _ = try TaskAccess.change([todo], "toggle", nil)
      invalidate(.tasks)
    } catch {
      self.error = error.localizedDescription
    }
  }

  @discardableResult
  func createTask(title: String, linkedTo source: EntityRef) throws -> Todo {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    var task = Todo(title: String(trimmed.prefix(180)), revision: 1)
    if source.domain != .tasks {
      task.links = [EntityLink(source: task.ref, target: source)]
    }
    try TaskAccess.create([task])
    invalidate(.tasks)
    return task
  }

  private func firstLineSnippet(_ body: String) -> String {
    let cleaned = body.replacingOccurrences(of: "\u{fffc}", with: "")
    for line in cleaned.split(whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
        .trimmingCharacters(in: CharacterSet(charactersIn: "#>*- "))
        .trimmingCharacters(in: .whitespaces)
      if !trimmed.isEmpty { return String(trimmed.prefix(90)) }
    }
    return ""
  }
}

struct EntityEmbedCard: View {
  let attachment: HaruEmbedAttachment
  let ref: EntityRef
  @ObservedObject private var store = EntityEmbedStore.shared
  @State private var selected = false

  private var fontSize: CGFloat { attachment.fontSize }

  var body: some View {
    let _ = store.revision
    let snap = store.snapshot(for: ref)
    HStack(spacing: 4) {
      leadingIcon(snap)
      Text(snap.title)
        .font(.system(size: fontSize))
        .strikethrough(snap.completed && !snap.locked)
        .foregroundStyle(snap.trashed || snap.unavailable ? Color.secondary : ref.domain.tint)
        .lineLimit(1)
    }
    .padding(.horizontal, 4)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .background(
      ref.domain.tint.opacity(selected ? 0.18 : 0.08),
      in: RoundedRectangle(cornerRadius: 4)
    )
    .contentShape(Rectangle())
    .onTapGesture {
      if snap.locked {
        Task { await store.unlockJournal() }
      } else if !snap.unavailable {
        attachment.onPreview?()
      } else {
        attachment.onSelect?()
      }
    }
    .onAppear {
      selected = attachment.isSelected
      attachment.onSelectionChanged = { isSel in
        DispatchQueue.main.async { selected = isSel }
      }
    }
    .haruContextMenu {
      if snap.locked {
        HaruButton("Unlock Journal", systemImage: "lock.open") {
          Task { await store.unlockJournal() }
        }
      } else if !snap.unavailable {
        HaruButton(verbatim: "Open in Haru " + ref.domain.rawValue, systemImage: "arrow.up.right") {
          attachment.onPreview?()
        }
      }
      Divider()
      HaruButton("Remove", systemImage: "trash", role: .destructive) {
        attachment.onRemoveEmbed?()
      }
    }
  }

  @ViewBuilder
  private func leadingIcon(_ snap: EntityEmbedSnapshot) -> some View {
    let iconSize = fontSize * 0.85
    if snap.locked {
      Image(systemName: "lock.fill")
        .font(.system(size: iconSize, weight: .medium))
        .foregroundStyle(Kind.journal.tint)
    } else if snap.trashed {
      Image(systemName: "trash")
        .font(.system(size: iconSize, weight: .medium))
        .foregroundStyle(.secondary)
    } else if snap.unavailable {
      Image(systemName: "exclamationmark.triangle")
        .font(.system(size: iconSize, weight: .medium))
        .foregroundStyle(.secondary)
    } else if ref.domain == .tasks {
      Button {
        store.toggleTask(ref.id)
      } label: {
        Image(
          systemName: snap.canceled
            ? "xmark.circle"
            : snap.completed ? "checkmark.circle.fill" : "circle"
        )
        .font(.system(size: iconSize, weight: .medium))
        .foregroundStyle(Kind.tasks.tint)
      }
      .buttonStyle(.plain)
      .disabled(snap.canceled)
      .haruTooltip(snap.completed ? "Reopen task" : "Complete task")
      .accessibilityLabel((snap.completed ? "Reopen " : "Complete ") + snap.title)
    } else {
      Image(systemName: ref.domain.symbol)
        .font(.system(size: iconSize, weight: .medium))
        .foregroundStyle(ref.domain.tint)
    }
  }
}

struct EntityEmbedPicker: View {
  let source: EntityRef
  let initialKind: Kind
  var initialQuery: String = ""
  let onEmbed: (EntityRef) -> Void
  let onCancel: () -> Void

  @ObservedObject private var store = EntityEmbedStore.shared
  @State private var domain: Kind
  @State private var query: String
  @State private var selectedIndex = 0
  @FocusState private var focused: Bool

  init(
    source: EntityRef,
    initialKind: Kind,
    initialQuery: String = "",
    onEmbed: @escaping (EntityRef) -> Void,
    onCancel: @escaping () -> Void
  ) {
    self.source = source
    self.initialKind = initialKind
    self.initialQuery = initialQuery
    self.onEmbed = onEmbed
    self.onCancel = onCancel
    _domain = State(initialValue: initialKind)
    _query = State(initialValue: initialQuery)
  }

  private enum Choice: Identifiable {
    case createTask(String)
    case existing(EntityEmbedCandidate)

    var id: String {
      switch self {
      case .createTask(let title): return "create:" + title
      case .existing(let item): return item.id
      }
    }
  }

  private var trimmed: String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private var loaded: (items: [EntityEmbedCandidate], locked: Bool, inaccessible: Bool) {
    let _ = store.revision
    return store.candidates(for: domain, excluding: domain == source.domain ? source.id : nil)
  }

  private var filtered: [EntityEmbedCandidate] {
    let items = loaded.items
    guard !trimmed.isEmpty else { return Array(items.prefix(40)) }
    let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
    var prefixMatches: [EntityEmbedCandidate] = []
    var otherMatches: [EntityEmbedCandidate] = []
    for item in items {
      let matches = tokens.allSatisfy { token in
        item.title.localizedCaseInsensitiveContains(token)
          || item.subtitle.localizedCaseInsensitiveContains(token)
          || item.identifiers.contains { $0.caseInsensitiveCompare(token) == .orderedSame }
      }
      guard matches else { continue }
      if item.title.localizedCaseInsensitiveHasPrefix(trimmed) {
        prefixMatches.append(item)
      } else {
        otherMatches.append(item)
      }
    }
    return Array((prefixMatches + otherMatches).prefix(40))
  }

  private var choices: [Choice] {
    var list: [Choice] = []
    if domain == .tasks && !trimmed.isEmpty {
      list.append(.createTask(trimmed))
    }
    list.append(contentsOf: filtered.map(Choice.existing))
    return list
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        ForEach([Kind.tasks, .notes, .journal], id: \.self) { kind in
          let active = domain == kind
          Button {
            domain = kind
            selectedIndex = 0
          } label: {
            Label(kind.rawValue, systemImage: kind.symbol)
              .font(.caption.weight(active ? .semibold : .regular))
              .padding(.horizontal, 10)
              .padding(.vertical, 5)
              .background(active ? kind.tint.opacity(0.16) : Color.clear, in: Capsule())
              .foregroundStyle(active ? kind.tint : .secondary)
          }
          .buttonStyle(.plain)
          .haruTooltip(kind.rawValue)
        }
        Spacer(minLength: 0)
        Button {
          onCancel()
        } label: {
          Image(systemName: "xmark")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .haruTooltip(String(localized: "Close"))
        .accessibilityLabel("Close")
      }
      .padding(.horizontal, 12)
      .padding(.top, 10)
      .padding(.bottom, 8)

      Divider()

      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass")
          .foregroundStyle(.secondary)
        TextField(
          domain == .tasks
            ? "Search or create a task…"
            : domain == .notes ? "Search notes…" : "Search journal entries…",
          text: $query
        )
        .textFieldStyle(.plain)
        .focused($focused)
        .onSubmit { commit(selectedIndex) }
        if !query.isEmpty {
          Button {
            query = ""
          } label: {
            Image(systemName: "xmark.circle.fill")
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .haruTooltip(String(localized: "Clear"))
          .accessibilityLabel("Clear")
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)

      Divider()

      let state = loaded
      if state.locked {
        VStack(spacing: 10) {
          Image(systemName: "lock.fill")
            .font(.title2)
            .foregroundStyle(Kind.journal.tint)
          Text("Journal is locked")
            .font(.callout.weight(.medium))
          Text("Authenticate to browse and embed journal entries.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
          HaruButton("Unlock Journal") {
            Task { await store.unlockJournal() }
          }
          .buttonStyle(.borderedProminent)
          .tint(Kind.journal.tint)
          .controlSize(.small)
        }
        .frame(maxWidth: .infinity, minHeight: 160)
        .padding(16)
      } else if state.inaccessible {
        VStack(spacing: 8) {
          Image(systemName: domain.symbol)
            .font(.title2)
            .foregroundStyle(.secondary)
          Text("Haru \(domain.rawValue) library unavailable")
            .font(.callout.weight(.medium))
          Text("Open Haru \(domain.rawValue) once to prepare its local library.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, minHeight: 140)
        .padding(16)
      } else if choices.isEmpty {
        VStack(spacing: 6) {
          Text(trimmed.isEmpty ? "No \(domain.rawValue.lowercased()) yet." : "No matching items.")
            .font(.callout.weight(.medium))
          if domain == .tasks {
            Text("Type a title above to create and embed a new task.")
              .font(.caption)
              .foregroundStyle(.secondary)
              .multilineTextAlignment(.center)
          }
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .padding(16)
      } else {
        ScrollViewReader { proxy in
          ScrollView {
            LazyVStack(spacing: 2) {
              ForEach(choices.indices, id: \.self) { index in
                let choice = choices[index]
                let isSelected = index == selectedIndex
                Button {
                  commitChoice(choice)
                } label: {
                  row(for: choice, selected: isSelected)
                }
                .buttonStyle(.plain)
                .haruTooltip(String(localized: "Insert embed"))
                .id(index)
              }
            }
            .padding(6)
          }
          .onChange(of: selectedIndex) {
            proxy.scrollTo(selectedIndex)
          }
        }
      }
    }
    #if os(macOS)
      .frame(width: 340, height: 310)
      .onKeyPress(.downArrow) {
        move(1)
        return .handled
      }
      .onKeyPress(.upArrow) {
        move(-1)
        return .handled
      }
      .onKeyPress(.escape) {
        onCancel()
        return .handled
      }
    #endif
    .onChange(of: query) { selectedIndex = 0 }
    .onAppear { focused = true }
  }

  @ViewBuilder
  private func row(for choice: Choice, selected: Bool) -> some View {
    HStack(spacing: 10) {
      switch choice {
      case .createTask(let title):
        Image(systemName: "plus.circle.fill")
          .frame(width: 20)
          .foregroundStyle(Kind.tasks.tint)
        VStack(alignment: .leading, spacing: 1) {
          Text("Create “\(title)”")
            .font(.callout.weight(.medium))
            .lineLimit(1)
          Text("New linked task")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      case .existing(let item):
        Image(
          systemName: item.ref.domain == .tasks
            ? (item.completed ? "checkmark.circle.fill" : "circle") : item.ref.domain.symbol
        )
        .frame(width: 20)
        .foregroundStyle(item.ref.domain.tint)
        VStack(alignment: .leading, spacing: 1) {
          Text(item.title)
            .font(.callout)
            .strikethrough(item.completed)
            .lineLimit(1)
          Text(item.subtitle)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 7)
    .contentShape(Rectangle())
    .background(domain.tint.opacity(selected ? 0.16 : 0), in: .rect(cornerRadius: 7))
  }

  private func move(_ delta: Int) {
    let count = choices.count
    guard count > 0 else { return }
    selectedIndex = (selectedIndex + delta + count) % count
  }

  private func commit(_ index: Int) {
    let current = choices
    if current.indices.contains(index) {
      commitChoice(current[index])
    }
  }

  private func commitChoice(_ choice: Choice) {
    switch choice {
    case .createTask(let title):
      if let created = try? store.createTask(title: title, linkedTo: source) {
        onEmbed(created.ref)
      }
    case .existing(let item):
      onEmbed(item.ref)
    }
  }
}
