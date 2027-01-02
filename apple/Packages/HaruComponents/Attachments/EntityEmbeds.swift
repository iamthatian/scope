import Combine
import Foundation
import LocalAuthentication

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
      } else if let date = todo.taskDate {
        parts.append(date.label)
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
          if let date = row.taskDate {
            sub = date.label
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

#if os(iOS)
@MainActor
final class EntityEmbedPicker: UIViewController, UITableViewDataSource, UITableViewDelegate, UITextFieldDelegate {
  private let source: EntityRef
  private let onEmbed: (EntityRef) -> Void
  private let onCancel: () -> Void
  private let store = EntityEmbedStore.shared

  private var domain: Kind
  private var query: String
  private var revisionSub: AnyCancellable?

  private enum Choice {
    case createTask(String)
    case existing(EntityEmbedCandidate)
  }

  private let tabStack = UIStackView()
  private var tabButtons: [Kind: UIButton] = [:]
  private let searchField = UITextField()
  private let tableView = UITableView(frame: .zero, style: .plain)
  private let stateStack = UIStackView()
  private let stateIcon = UIImageView()
  private let stateTitle = UILabel()
  private let stateSubtitle = UILabel()
  private let unlockButton = UIButton(type: .system)

  private var choices: [Choice] = []

  init(
    source: EntityRef,
    initialKind: Kind,
    initialQuery: String = "",
    onEmbed: @escaping (EntityRef) -> Void,
    onCancel: @escaping () -> Void
  ) {
    self.source = source
    self.domain = initialKind
    self.query = initialQuery
    self.onEmbed = onEmbed
    self.onCancel = onCancel
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  private var trimmed: String {
    query.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfaceBase

    let headerRow = UIStackView()
    headerRow.axis = .horizontal
    headerRow.alignment = .center
    headerRow.spacing = 6
    headerRow.translatesAutoresizingMaskIntoConstraints = false

    tabStack.axis = .horizontal
    tabStack.spacing = 6
    for kind in [Kind.tasks, .notes, .journal] {
      let button = UIButton(type: .system)
      var config = UIButton.Configuration.plain()
      config.title = kind.rawValue
      config.image = UIImage(systemName: kind.symbol)
      config.imagePadding = 5
      config.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
      config.cornerStyle = .capsule
      config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 12, weight: .medium)
      button.configuration = config
      button.addAction(UIAction { [weak self] _ in
        self?.selectDomain(kind)
      }, for: .touchUpInside)
      tabButtons[kind] = button
      tabStack.addArrangedSubview(button)
    }

    let closeButton = UIButton(type: .system)
    closeButton.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
    closeButton.tintColor = HaruColors.textSecondary
    closeButton.accessibilityLabel = String(localized: "Close")
    closeButton.addAction(UIAction { [weak self] _ in self?.onCancel() }, for: .touchUpInside)
    closeButton.widthAnchor.constraint(equalToConstant: 32).isActive = true
    closeButton.heightAnchor.constraint(equalToConstant: 32).isActive = true

    headerRow.addArrangedSubview(tabStack)
    headerRow.addArrangedSubview(UIView())
    headerRow.addArrangedSubview(closeButton)

    let topDivider = makeDivider()

    let searchRow = UIView()
    searchRow.translatesAutoresizingMaskIntoConstraints = false
    let searchIcon = UIImageView(image: UIImage(systemName: "magnifyingglass"))
    searchIcon.tintColor = HaruColors.textSecondary
    searchIcon.contentMode = .scaleAspectFit
    searchIcon.translatesAutoresizingMaskIntoConstraints = false

    searchField.text = query
    searchField.font = .preferredFont(forTextStyle: .body)
    searchField.textColor = HaruColors.textPrimary
    searchField.returnKeyType = .done
    searchField.clearButtonMode = .whileEditing
    searchField.delegate = self
    searchField.addTarget(self, action: #selector(queryChanged), for: .editingChanged)
    searchField.translatesAutoresizingMaskIntoConstraints = false

    searchRow.addSubview(searchIcon)
    searchRow.addSubview(searchField)

    let bottomDivider = makeDivider()

    tableView.backgroundColor = .clear
    tableView.separatorStyle = .none
    tableView.keyboardDismissMode = .onDrag
    tableView.dataSource = self
    tableView.delegate = self
    tableView.register(EntityEmbedCell.self, forCellReuseIdentifier: EntityEmbedCell.reuseID)
    tableView.translatesAutoresizingMaskIntoConstraints = false

    stateStack.axis = .vertical
    stateStack.alignment = .center
    stateStack.spacing = 8
    stateStack.translatesAutoresizingMaskIntoConstraints = false

    stateIcon.contentMode = .scaleAspectFit
    stateIcon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 24, weight: .medium)
    stateTitle.font = .preferredFont(forTextStyle: .callout)
    stateTitle.textColor = HaruColors.textPrimary
    stateTitle.textAlignment = .center
    stateSubtitle.font = .preferredFont(forTextStyle: .caption1)
    stateSubtitle.textColor = HaruColors.textSecondary
    stateSubtitle.textAlignment = .center
    stateSubtitle.numberOfLines = 0

    var unlockConfig = UIButton.Configuration.filled()
    unlockConfig.title = String(localized: "Unlock Journal")
    unlockConfig.baseBackgroundColor = Kind.journal.tint
    unlockConfig.baseForegroundColor = HaruColors.onPrimaryAction
    unlockConfig.buttonSize = .small
    unlockButton.configuration = unlockConfig
    unlockButton.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      Task { await self.store.unlockJournal() }
    }, for: .touchUpInside)

    stateStack.addArrangedSubview(stateIcon)
    stateStack.addArrangedSubview(stateTitle)
    stateStack.addArrangedSubview(stateSubtitle)
    stateStack.addArrangedSubview(unlockButton)

    view.addSubview(headerRow)
    view.addSubview(topDivider)
    view.addSubview(searchRow)
    view.addSubview(bottomDivider)
    view.addSubview(tableView)
    view.addSubview(stateStack)

    let hairline = 1.0 / max(1, traitCollection.displayScale)
    NSLayoutConstraint.activate([
      headerRow.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 10),
      headerRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
      headerRow.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

      topDivider.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 8),
      topDivider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      topDivider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      topDivider.heightAnchor.constraint(equalToConstant: hairline),

      searchRow.topAnchor.constraint(equalTo: topDivider.bottomAnchor),
      searchRow.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      searchRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),

      searchIcon.leadingAnchor.constraint(equalTo: searchRow.leadingAnchor, constant: 12),
      searchIcon.centerYAnchor.constraint(equalTo: searchRow.centerYAnchor),
      searchIcon.widthAnchor.constraint(equalToConstant: 20),
      searchIcon.heightAnchor.constraint(equalToConstant: 20),

      searchField.leadingAnchor.constraint(equalTo: searchIcon.trailingAnchor, constant: 8),
      searchField.trailingAnchor.constraint(equalTo: searchRow.trailingAnchor, constant: -12),
      searchField.topAnchor.constraint(equalTo: searchRow.topAnchor, constant: 9),
      searchField.bottomAnchor.constraint(equalTo: searchRow.bottomAnchor, constant: -9),
      searchField.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),

      bottomDivider.topAnchor.constraint(equalTo: searchRow.bottomAnchor),
      bottomDivider.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      bottomDivider.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      bottomDivider.heightAnchor.constraint(equalToConstant: hairline),

      tableView.topAnchor.constraint(equalTo: bottomDivider.bottomAnchor),
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      stateStack.topAnchor.constraint(equalTo: bottomDivider.bottomAnchor, constant: 32),
      stateStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
      stateStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
    ])

    revisionSub = store.$revision.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.reload()
    }
    reload()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    searchField.becomeFirstResponder()
  }

  private func makeDivider() -> UIView {
    let v = UIView()
    v.backgroundColor = HaruColors.divider
    v.translatesAutoresizingMaskIntoConstraints = false
    return v
  }

  private func selectDomain(_ kind: Kind) {
    domain = kind
    reload()
  }

  @objc private func queryChanged() {
    query = searchField.text ?? ""
    reload()
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    if choices.indices.contains(0) { commitChoice(choices[0]) }
    return true
  }

  private func reload() {
    for kind in [Kind.tasks, .notes, .journal] {
      guard let button = tabButtons[kind], var config = button.configuration else { continue }
      let active = domain == kind
      config.baseForegroundColor = active ? kind.tint : HaruColors.textSecondary
      config.background.backgroundColor = active ? kind.tint.withAlphaComponent(0.16) : .clear
      button.configuration = config
    }
    searchField.placeholder = domain == .tasks
      ? String(localized: "Search or create a task…")
      : domain == .notes
        ? String(localized: "Search notes…")
        : String(localized: "Search journal entries…")

    let loaded = store.candidates(for: domain, excluding: domain == source.domain ? source.id : nil)
    if loaded.locked {
      choices = []
      tableView.isHidden = true
      stateStack.isHidden = false
      stateIcon.isHidden = false
      stateIcon.image = UIImage(systemName: "lock.fill")
      stateIcon.tintColor = Kind.journal.tint
      stateTitle.text = String(localized: "Journal is locked")
      stateSubtitle.text = String(localized: "Authenticate to browse and embed journal entries.")
      stateSubtitle.isHidden = false
      unlockButton.isHidden = false
      return
    }
    if loaded.inaccessible {
      choices = []
      tableView.isHidden = true
      stateStack.isHidden = false
      stateIcon.isHidden = false
      stateIcon.image = UIImage(systemName: domain.symbol)
      stateIcon.tintColor = HaruColors.textSecondary
      stateTitle.text = String(localized: "Haru \(domain.rawValue) library unavailable")
      stateSubtitle.text = String(localized: "Open Haru \(domain.rawValue) once to prepare its local library.")
      stateSubtitle.isHidden = false
      unlockButton.isHidden = true
      return
    }

    let filtered: [EntityEmbedCandidate]
    if trimmed.isEmpty {
      filtered = Array(loaded.items.prefix(40))
    } else {
      let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
      var prefixMatches: [EntityEmbedCandidate] = []
      var otherMatches: [EntityEmbedCandidate] = []
      for item in loaded.items {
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
      filtered = Array((prefixMatches + otherMatches).prefix(40))
    }

    var list: [Choice] = []
    if domain == .tasks && !trimmed.isEmpty {
      list.append(.createTask(trimmed))
    }
    list.append(contentsOf: filtered.map(Choice.existing))
    choices = list

    if choices.isEmpty {
      tableView.isHidden = true
      stateStack.isHidden = false
      stateIcon.isHidden = true
      stateTitle.text = trimmed.isEmpty
        ? String(localized: "No \(domain.rawValue.lowercased()) yet.")
        : String(localized: "No matching items.")
      stateSubtitle.text = String(localized: "Type a title above to create and embed a new task.")
      stateSubtitle.isHidden = domain != .tasks
      unlockButton.isHidden = true
    } else {
      stateStack.isHidden = true
      tableView.isHidden = false
      tableView.reloadData()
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

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    choices.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell = tableView.dequeueReusableCell(withIdentifier: EntityEmbedCell.reuseID, for: indexPath) as! EntityEmbedCell
    let choice = choices[indexPath.row]
    let highlighted = indexPath.row == 0
    switch choice {
    case .createTask(let title):
      cell.configure(
        symbol: "plus.circle.fill",
        tint: Kind.tasks.tint,
        title: String(localized: "Create “\(title)”"),
        subtitle: String(localized: "New linked task"),
        completed: false,
        highlightTint: domain.tint,
        highlighted: highlighted
      )
    case .existing(let item):
      let symbol = item.ref.domain == .tasks
        ? (item.completed ? "checkmark.circle.fill" : "circle")
        : item.ref.domain.symbol
      cell.configure(
        symbol: symbol,
        tint: item.ref.domain.tint,
        title: item.title,
        subtitle: item.subtitle,
        completed: item.completed,
        highlightTint: domain.tint,
        highlighted: highlighted
      )
    }
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    if choices.indices.contains(indexPath.row) {
      commitChoice(choices[indexPath.row])
    }
  }
}

private final class EntityEmbedCell: UITableViewCell {
  static let reuseID = "EntityEmbedCell"
  private let card = UIView()
  private let iconView = UIImageView()
  private let titleLabel = UILabel()
  private let subtitleLabel = UILabel()

  override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
    super.init(style: style, reuseIdentifier: reuseIdentifier)
    backgroundColor = .clear
    selectionStyle = .none

    card.layer.cornerRadius = 7
    card.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(card)

    iconView.contentMode = .scaleAspectFit
    iconView.setContentHuggingPriority(.required, for: .horizontal)
    iconView.widthAnchor.constraint(equalToConstant: 20).isActive = true

    titleLabel.font = .preferredFont(forTextStyle: .callout)
    titleLabel.textColor = HaruColors.textPrimary
    titleLabel.lineBreakMode = .byTruncatingTail

    subtitleLabel.font = .preferredFont(forTextStyle: .caption1)
    subtitleLabel.textColor = HaruColors.textSecondary
    subtitleLabel.lineBreakMode = .byTruncatingTail

    let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
    textStack.axis = .vertical
    textStack.spacing = 1

    let rowStack = UIStackView(arrangedSubviews: [iconView, textStack])
    rowStack.axis = .horizontal
    rowStack.alignment = .center
    rowStack.spacing = 10
    rowStack.translatesAutoresizingMaskIntoConstraints = false
    card.addSubview(rowStack)

    NSLayoutConstraint.activate([
      card.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 2),
      card.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -2),
      card.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 6),
      card.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -6),

      rowStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 7),
      rowStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -7),
      rowStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
      rowStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
    ])
  }

  required init?(coder: NSCoder) { nil }

  func configure(
    symbol: String,
    tint: UIColor,
    title: String,
    subtitle: String,
    completed: Bool,
    highlightTint: UIColor,
    highlighted: Bool
  ) {
    iconView.image = UIImage(systemName: symbol)
    iconView.tintColor = tint
    titleLabel.attributedText = NSAttributedString(
      string: title,
      attributes: completed ? [.strikethroughStyle: NSUnderlineStyle.single.rawValue] : [:]
    )
    subtitleLabel.text = subtitle
    subtitleLabel.isHidden = subtitle.isEmpty
    card.backgroundColor = highlighted ? highlightTint.withAlphaComponent(0.16) : .clear
    accessibilityLabel = title
  }
}
#endif
