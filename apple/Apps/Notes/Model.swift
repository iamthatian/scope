import SwiftUI

enum Scope { case all, archive, trash }
@MainActor final class Notebook: Library<Note> {
  @Published var scope = Scope.all
  @Published var group = ""
  @Published var splitID: UUID?
  @Published var wide = false
  @Published var inspecting: Note?
  @Published var sort = UserDefaults.standard.string(forKey: "NoteSort") ?? "recent" {
    didSet {
      UserDefaults.standard.set(sort, forKey: "NoteSort")
      recordsChanged()
    }
  }
  private var order = [UUID]()
  override func recordsChanged() {
    do { order = try Storage.noteOrder(items, mode: sort) } catch {
      self.error = error.localizedDescription
      order = items.map(\.id)
    }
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
      var request = try Storage.Request(.notes, "extract")
      request.destination = id.uuidString
      request.revision = row.revision
      request.id = row.id
      request.location = selection.location
      request.length = selection.length
      request.now = Date()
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
    browse(row.archived == true ? .archive : .all)
    filter = SearchFilter()
    selected = row.id
  }
  @Published var hiddenIndex = false
  override init() {
    super.init()
    recordsChanged()
    selected = visible.first?.id
  }
  var groups: [String] { catalog.groups(.folder).map(\.id) }
  var visible: [Note] {
    let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
    return ranked(order.compactMap { byID[$0] }.filter { row in
      matchesTag(row) && row.trashed == (scope == .trash)
        && (scope == .trash || (row.archived == true) == (scope == .archive))
        && (group.isEmpty || row.collectionID == group)
        && matchesText(row, fields: [row.name, row.body])
    })
  }
  override func route() -> () -> Void {
    { [weak self, scope, group, sort, hiddenIndex, wide, splitID] in
      self?.scope = scope
      self?.group = group
      self?.sort = sort
      self?.hiddenIndex = hiddenIndex
      self?.wide = wide
      self?.splitID = splitID
    }
  }
  func browse(_ filter: Scope = .all, group: String = "") {
    checkpoint()
    endSelection()
    scope = filter
    if filter == .trash { splitID = nil }
    self.group = group
    self.filter = SearchFilter(tag: tagFilter)
    selected = nil
    selected = visible.first?.id
  }
  func receive(_ url: URL) {
    guard let row = resolve(url) else { return }
    checkpoint()
    filter = SearchFilter()
    browse(row.trashed ? .trash : row.archived == true ? .archive : .all)
    selected = row.id
  }
  func refresh() { refreshTasks() }
  var emptyTitle: String {
    if filter != SearchFilter() { return "No matching notes" }
    if scope == .trash { return "Trash is empty" }
    if scope == .archive { return "No archived notes" }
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
  func archive(_ row: Note) {
    guard organize([row], row.archived == true ? "unarchive" : "archive") else { return }
    removedFromPane(row)
  }
  func trash(_ row: Note) {
    guard organize([row], row.trashed ? "restore" : "trash") else { return }
    removedFromPane(row)
  }
}
typealias AppModel = Notebook
typealias Row = Note
