import Foundation
import Combine

enum Scope { case all, trash }
@MainActor final class Notebook: Library<Note> {
  @Published var scope = Scope.all { didSet { invalidateRows() } }
  @Published var group = "" { didSet { invalidateRows() } }
  @Published var splitID: UUID?
  @Published var wide = false
  @Published var inspecting: Note?
  @Published var focusMode = false
  @Published var openBoardTarget: Note?
  @Published var openGraphTarget: UUID?
  struct NoteDisplay: Codable {
    var sort = "recent"
    var gallery = false
  }
  @Published private var display = NoteDisplay()
  @Published private var boards: [UUID: Bool] = [:]
  var viewKey: String {
    namedView ?? (scope == .trash ? "trash" : group.isEmpty ? "all" : "folder." + group)
  }
  var sort: String {
    get { display.sort }
    set {
      display.sort = newValue
      views.write(display, to: viewKey)
      recordsChanged()
    }
  }
  var gallery: Bool {
    get { scope != .trash && display.gallery }
    set {
      display.gallery = newValue
      views.write(display, to: viewKey)
    }
  }
  func showsBoard(_ id: UUID) -> Bool {
    boards[id] ?? views.read("board." + id.uuidString) ?? false
  }
  func openBoard(_ note: Note) {
    guard !note.trashed, note.revision > 0 else { return }
    if splitID != nil || selected != note.id {
      openBoardTarget = note
    } else {
      focusMode = false
      if !showsBoard(note.id) { toggleBoard(note.id) }
    }
  }
  func toggleBoard(_ id: UUID) {
    let show = !showsBoard(id)
    boards[id] = show
    views.write(show, to: "board." + id.uuidString)
  }
  /// Toggles the secondary editor pane for the current note (split editor).
  func toggleSplit() {
    if let splitID {
      if selected == nil { selected = splitID }
      self.splitID = nil
    } else if let row = item(selected), row.revision > 0, !row.trashed {
      splitID = row.id
    }
  }
  func useViewAsDefault() { views.write(display, to: "default.notes") }
  func resetView() {
    views.reset(viewKey)
    restoreDisplay()
  }
  private func restoreDisplay() {
    let previousSort = sort
    display = views.read(viewKey) ?? views.read("default.notes")
      ?? NoteDisplay(sort: UserDefaults.standard.string(forKey: "NoteSort") ?? "recent")
    // The order covers the full library. Changing only the folder or the
    // presentation must not serialize and sort every note again.
    if sort != previousSort { recordsChanged() }
  }
  // Pinned alone is a field lookup. Combined filters still use storage search.
  override var filtersLocally: Bool { filter == SearchFilter(starred: true) }
  private var order = [UUID]()
  private var allNotes: [Note]?
  private var folderRows: (id: String, notes: [Note])?
  private var visibleCache: [Note]?
  override func invalidateRows() { visibleCache = nil }

  override func recordsChanged() {
    allNotes = nil
    folderRows = nil
    invalidateRows()
    // Sorting compact keys avoids encoding the entire library and decoding
    // thousands of IDs for a two-note sync. Keep title normalization and
    // manual ranks in the shared Rust implementation.
    if sort == "recent" || sort == "oldest" {
      order = Self.chronologicalOrder(items, oldest: sort == "oldest")
      return
    }
    do { order = try Storage.noteOrder(items, mode: sort) } catch {
      self.error = error.localizedDescription
      order = items.map(\.id)
    }
  }

  static func chronologicalOrder(_ rows: [Note], oldest: Bool) -> [UUID] {
    let keys = rows.map { (pinned: $0.pinned, modified: $0.modified, id: $0.id) }
    return keys.sorted { a, b in
      if a.pinned != b.pinned { return a.pinned }
      if a.modified != b.modified {
        return oldest ? a.modified < b.modified : a.modified > b.modified
      }
      return a.id.uuidString < b.id.uuidString
    }.map(\.id)
  }

  func move(_ row: Note, _ by: Int) {
    var notes = visible.filter { $0.pinned == row.pinned }
    guard let i = notes.firstIndex(where: { $0.id == row.id }), notes.indices.contains(i + by)
    else { return }
    notes.swapAt(i, i + by)
    if organize(notes, "manual") { sort = "manual" }
  }
  func extract(_ row: Note, selection: NSRange) {
    guard !hasDrafts else {
      error = "Save drafts before extracting."
      return
    }
    do {
      let id = UUID()
      let request = try Storage.Request(.notes, .extract(id: row.id.uuidString, revision: Int64(row.revision), location: UInt32(clamping: selection.location), length: UInt32(clamping: selection.length), destination: id.uuidString), now: Date())
      _ = try Storage.perform(request, as: Note.self)
      notify_post(kind.scheme + ".changed")
      reload()
      if let next = item(id) {
        splitID = row.id
        reveal(next)
      }
    } catch { self.error = error.localizedDescription }
  }
  func reveal(_ row: Note) {
    if !visible.contains(where: { $0.id == row.id }) { browse(.all) }
    selected = row.id
  }
  @Published var hiddenIndex = false
  override init() {
    super.init()
    restoreDisplay()
    selected = visible.first?.id
  }
  var groups: [String] { catalog.groups(.folder).map(\.id) }
  var folderRecords: [CollectionRecord] { catalog.groups(.folder) }

  @discardableResult func createFolder(named name: String) -> CollectionRecord? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let record = CollectionRecord(kind: .folder, name: trimmed)
    return saveGroup(record) ? record : nil
  }

  @discardableResult func renameFolder(_ record: CollectionRecord, to newName: String) -> Bool {
    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    var updated = record
    updated.name = trimmed
    return saveGroup(updated)
  }

  @discardableResult func deleteFolder(_ record: CollectionRecord) -> Bool {
    guard trashCollection(record) else { return false }
    if group == record.id {
      browse()
    }
    return true
  }
  override var visible: [Note] {
    if let visibleCache { return visibleCache }
    let tag = filter.descendants == true ? nil : filter.tag
    let pinnedOnly = filtersLocally
    let checkText = !pinnedOnly && (filter.advanced || !query.isEmpty)
    let hasViewSearch = !viewSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let folder = group
    let base: [Note]
    if scope == .trash {
      base = orderedItems(order).filter { $0.trashed && (folder.isEmpty || $0.collectionID == folder) }
    } else {
      let active = allNotes ?? orderedItems(order).filter { !$0.trashed }
      allNotes = active
      if folder.isEmpty {
        base = active
      } else if let folderRows, folderRows.id == folder {
        base = folderRows.notes
      } else {
        base = active.filter { $0.collectionID == folder }
        folderRows = (folder, base)
      }
    }
    let result = tag == nil && !checkText && !pinnedOnly && !hasViewSearch ? base : ranked(base.filter { row in
      (!pinnedOnly || row.pinned)
        && (tag.map { row.tagIDs?.contains($0) == true } ?? true)
        && (!checkText || matchesText(row, fields: [row.name, row.body]))
        && (!hasViewSearch || matchesViewSearch(row, fields: [row.name, row.body]))
    })
    visibleCache = result
    return result
  }
  override func route() -> () -> Void {
    { [weak self, scope, group, display, hiddenIndex, wide, splitID] in
      self?.scope = scope
      self?.group = group
      self?.display = display
      self?.recordsChanged()
      self?.hiddenIndex = hiddenIndex
      self?.wide = wide
      self?.splitID = splitID
    }
  }
  override func clearViewFilters() {
    if namedView != nil { browse() }
    else { filter = SearchFilter() }
  }

  override func openNamedView(_ key: String, criteria: SearchFilter) {
    browse(named: key, criteria: criteria)
  }
  func browse(_ filter: Scope = .all, group: String = "", named: String? = nil,
              criteria: SearchFilter = SearchFilter()) {
    closeViewSearch()
    checkpoint()
    rememberPlace(viewKey)
    endSelection()
    scope = filter
    if filter == .trash { splitID = nil }
    self.group = group
    namedView = named
    self.filter = criteria
    restoreDisplay()
    restorePlace(viewKey, rows: visible, selectFirst: true)
  }
  func receive(_ url: URL) {
    if (url.scheme == Kind.notes.scheme || url.scheme == "haru-notes"), url.host == "new" {
      let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let title =
        params.first(where: { $0.name == "title" })?.value?
        .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      let taskID = params.first(where: { $0.name == "task" })?.value.flatMap(UUID.init)
      checkpoint()
      if scope != .all { browse() }
      self.filter = SearchFilter()
      var note = Note(title: title, collectionID: group.isEmpty ? nil : group)
      note.tagIDs = tagFilter.map { [$0] }
      if let taskID {
        note.links = [
          EntityLink(
            source: note.ref,
            target: EntityRef(domain: .tasks, id: taskID),
            relation: .related
          )
        ]
      }
      endSelection()
      if !title.isEmpty || taskID != nil {
        save(note)
      } else {
        blankPage = note
      }
      selected = note.id
      focusBody = note.id
      return
    }
    guard let row = resolve(url) else { return }
    browse(row.trashed ? .trash : .all)
    selected = row.id
  }
  func refresh() { refreshTasks() }
  var emptyTitle: String {
    if filter != SearchFilter() { return "No matching notes" }
    if scope == .trash { return "Trash is empty" }
    if !group.isEmpty { return "This folder is empty" }
    return items.isEmpty ? "Write your first note" : "No notes here"
  }
  func create() {
    if scope != .all { browse() }
    self.filter = SearchFilter(tag: tagFilter)
    var note = Note(collectionID: group.isEmpty ? nil : group)
    note.tagIDs = tagFilter.map { [$0] }
    endSelection()
    blankPage = note
    selected = note.id
    focusBody = note.id
  }
  private func removedFromPane(_ row: Note) {
    if splitID == row.id { splitID = nil }
    if selected == row.id {
      selected = splitID ?? visible.first?.id
      splitID = nil
    }
  }
  func trash(_ row: Note) {
    guard organize([row], row.trashed ? "restore" : "trash") else { return }
    removedFromPane(row)
  }

  func copyNotes(_ rows: [Note]) {
    guard !rows.isEmpty else { return }
    let tagByID = Dictionary(uniqueKeysWithValues: catalog.groups(.tag).map { ($0.id, $0.name) })
    let transferNotes = rows.map { row in
      HaruTransferNote(
        localId: row.id.uuidString,
        title: row.title,
        body: row.body,
        tags: (row.tagIDs ?? []).compactMap { tagByID[$0] }
      )
    }
    let fragment = HaruClipboardFragment(
      kind: "note-selection",
      sourceApp: "notes",
      notes: transferNotes
    )
    let markdown = rows.map { row in
      if row.title.isEmpty { return row.body }
      if row.body.isEmpty { return "# \(row.title)" }
      return "# \(row.title)\n\n\(row.body)"
    }.joined(separator: "\n\n---\n\n")
    HaruClipboard.writeFragment(fragment, plainText: markdown, markdown: markdown)
    feedback.post(.linkCopied(count: rows.count))
  }

  @discardableResult func pasteNotes() -> Bool {
    guard scope != .trash else { return false }
    let snapshot = HaruClipboard.readSnapshot(destination: .noteCollection)
    guard let plan = HaruClipboardPlanner.plan(snapshot),
      plan.action == "create-notes",
      let planned = plan.notes, !planned.isEmpty
    else { return false }
    let tagByName = Dictionary(
      catalog.groups(.tag).map { ($0.name.lowercased(), $0.id) },
      uniquingKeysWith: { first, _ in first }
    )
    checkpoint()
    endSelection()
    var firstID: UUID?
    for item in planned {
      guard !item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        || !item.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { continue }
      var note = Note(
        title: item.title,
        body: item.body,
        collectionID: group.isEmpty ? nil : group
      )
      let mappedTags = item.tags.compactMap { tagByName[$0.lowercased()] }
      if !mappedTags.isEmpty {
        note.tagIDs = mappedTags
      } else if let tagFilter {
        note.tagIDs = [tagFilter]
      }
      save(note)
      if firstID == nil { firstID = note.id }
    }
    if let firstID {
      selected = firstID
      return true
    }
    return false
  }

  func duplicate(_ row: Note) {
    checkpoint()
    endSelection()
    var copy = Note(
      title: row.title.isEmpty ? "" : row.title + " Copy",
      body: row.body,
      collectionID: row.collectionID
    )
    copy.tagIDs = row.tagIDs
    save(copy)
    selected = copy.id
  }
}
typealias AppModel = Notebook
typealias Row = Note
