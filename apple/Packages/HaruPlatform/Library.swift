import SwiftUI

// One queue per open library. Cancelled keystrokes waiting behind an active
// SQLite query never start another query.
private actor SearchWorker {
  func run(_ request: Storage.Request) throws -> Storage.Reply<UUID> {
    try Task.checkCancellation()
    return try Storage.perform(request, as: UUID.self)
  }
}

struct SearchContinuation<Record: Entity>: View {
  @ObservedObject var library: Library<Record>
  var body: some View {
    if library.searchLoading {
      ProgressView().controlSize(.small).frame(maxWidth: .infinity)
    } else if library.hasMoreSearch {
      Button("Show more results") { library.loadMoreSearch() }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
    }
  }
}

@MainActor class Library<Record: Entity>: ObservableObject {
  // Per-window candidate snapshot. No titles or names are written to a shared index.
  var completionCache: (excluded: UUID?, options: [InputOption])?
  @Published var catalog = Catalog() { didSet { completionCache = nil } }
  @Published var selection = Set<UUID>()
  @Published var selecting = false
  private var anchor: UUID?
  func selectRange(to id: UUID, in rows: [Record]) {
    guard let first = rows.firstIndex(where: { $0.id == anchor }),
      let last = rows.firstIndex(where: { $0.id == id }) else {
      anchor = id
      selection.insert(id)
      return
    }
    selection.formUnion(rows[min(first,last)...max(first,last)].map(\.id))
  }
  func endSelection() {
    anchor = nil
    selection.removeAll()
    selecting = false
  }
  func choose(_ id: UUID, in rows: @autoclosure () -> [Record] = []) {
    #if os(macOS)
    if NSEvent.modifierFlags.contains(.shift) {
      if !selecting { anchor = selected; selecting = true }
      selectRange(to: id, in: rows())
      return
    }
    if NSEvent.modifierFlags.contains(.command), !selecting {
      selecting = true
      if let selected { selection.insert(selected) }
    }
    #endif
    anchor = id
    guard selecting else {
      selected = id
      return
    }
    if !selection.insert(id).inserted { selection.remove(id) }
  }
  @discardableResult func organize(
    _ rows: [Record], _ command: String, name: String? = nil, data: String? = nil
  ) -> Bool {
    guard !hasDrafts else {
      error = "Save your drafts before organizing items."
      return false
    }
    do {
      var request = try Storage.Request(kind, "organize")
      request.command = command
      request.targets = rows.map { ItemTarget(id: $0.id, revision: $0.revision) }
      request.name = name
      request.data = data
      request.now = Date()
      remember(try Storage.perform(request, as: Record.self).name, action: command)
      notify_post(kind.scheme + ".changed")
      endSelection()
      reload()
      error = nil
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  let backups = BackupState<Record>()
  @Published var exchanging = false
  @Published var transferring = false
  @Published var preferences = false
  @Published var filesVisible = false
  @Published var editingSearch: CollectionRecord?
  @Published var filter = SearchFilter() {
    willSet {
      guard newValue != filter else { return }
      // Coalesce typing into one visit, but retain scope and tag edits even
      // when they happen while a search phrase is still present.
      var options = newValue
      options.text = filter.text
      if options != filter || newValue.text.isEmpty || filter.text.isEmpty { checkpoint() }
    }
    didSet {
      if filter != oldValue {
        if !navigating { restoredSearch = false }
        refreshSearch()
      }
      if filter.rule != oldValue.rule || filter.sort != oldValue.sort { recordsChanged() }
    }
  }
  var tagFilter: String? {
    get { filter.tag }
    set { filter.tag = newValue }
  }
  @Published var managing: GroupKind?
  func matchesTag(_ row: Record) -> Bool {
    guard let tagFilter, filter.descendants != true else { return true }
    return row.tagIDs?.contains(tagFilter) == true
  }
  @discardableResult func saveGroup(_ group: CollectionRecord) -> Bool {
    do {
      var next = group
      next.revision += 1
      try Storage.write(next, in: kind)
      reload()
      if drafts.isEmpty { error = nil }
      return catalog.records.contains(next)
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  func assign(_ row: Record, to id: String?) {
    guard let current = item(row.id) else { return }
    if current.revision == 0 { binding(current, \.collectionID).wrappedValue = id }
    else { organize([current], "move", name: id) }
  }
  func tags(for row: Record) -> Binding<[String]?> {
    Binding(get: { self.item(row.id)?.tagIDs }, set: { next in
      guard let current = self.item(row.id) else { return }
      let old = Set(current.tagIDs ?? [])
      let new = Set(next ?? [])
      if current.revision == 0 {
        self.binding(current, \.tagIDs).wrappedValue = next
      } else if let tag = old.symmetricDifference(new).first {
        self.organize([current], new.contains(tag) ? "tag" : "untag", name: tag)
      }
    })
  }
  private var replacement: (Record, Record)?
  @Published var items = [Record]() {
    didSet {
      completionCache = nil
      if let (old, new) = replacement {
        replacement = nil
        recordReplaced(old, with: new)
      } else { recordsChanged() }
    }
  }
  func recordReplaced(_ old: Record, with new: Record) { recordsChanged() }
  func recordsChanged() {}
  var kind: Kind { Record.domain }
  var readingPositions = [UUID: (hash: Int, selection: NSRange, scroll: CGPoint)]()
  typealias Position = (hash: Int, selection: NSRange, scroll: CGPoint)
  var readPosition: [UUID: () -> (Position, Bool)?] = [:]
  // View state only. Never persist focus or viewport coordinates to the document.
  var listOffset: CGFloat = 0
  var readListOffset: (() -> CGFloat?)?
  func takeListOffset() -> CGFloat? {
    defer { restoredOffset = nil }
    return restoredOffset
  }
  var searchActive = false
  private(set) var restoredSearch = false
  var showingDetail = false
  private(set) var returningToList = false
  private(set) var restoredOffset: CGFloat?
  private struct Visit {
    let listOffset: CGFloat
    let searchActive: Bool
    let showingDetail: Bool
    let id: UUID?
    let filter: SearchFilter
    let restore: () -> Void
    let position: Position?
    let focused: Bool
    let selection: Set<UUID>
    let selecting: Bool
    let anchor: UUID?
  }
  private var past = [Visit]()
  private var future = [Visit]()
  private var navigating = false
  private var changingRoute = false
  @Published private(set) var visitNumber = 0
  var restoring: UUID?
  func route() -> () -> Void { {} }
  private func visit() -> Visit {
    let live = selected.flatMap { readPosition[$0]?() }
    if let y = readListOffset?() { listOffset = y }
    return Visit(listOffset: listOffset, searchActive: searchActive, showingDetail: showingDetail,
      id: selected, filter: filter, restore: route(),
      position: live?.0 ?? selected.flatMap { readingPositions[$0] },
      focused: live?.1 ?? false, selection: selection, selecting: selecting, anchor: anchor)
  }
  // A scope change typically updates several filters and the highlighted row in one turn.
  func checkpoint() {
    guard ready, !navigating, !changingRoute else { return }
    past.append(visit())
    if past.count > 100 { past.removeFirst() }
    future.removeAll()
    changingRoute = true
    DispatchQueue.main.async { [weak self] in self?.changingRoute = false }
  }
  @Published var selected: UUID? {
    willSet {
      if !navigating && newValue != selected {
        restoring = nil
        restoredOffset = nil
        returningToList = false
      }
      if !navigating, newValue != selected, !changingRoute {
        checkpoint()
        changingRoute = false
      }
    }
  }
  var canGoBack: Bool { !past.isEmpty }
  var canGoForward: Bool { !future.isEmpty }
  func travel(back: Bool, in rows: @autoclosure () -> [Record]) {
    var source = back ? past : future
    while let target = source.popLast() {
      if let id = target.id, item(id) == nil { continue }
      let current = visit()
      if back { past = source; future.append(current) }
      else { future = source; past.append(current) }
      navigating = true
      changingRoute = false
      defer { navigating = false }
      target.restore()
      returningToList = !target.showingDetail
      restoredOffset = target.listOffset
      listOffset = target.listOffset
      searchActive = target.searchActive
      restoredSearch = true
      showingDetail = target.showingDetail
      filter = target.filter
      selection = target.selection.intersection(items.map(\.id))
      selecting = target.selecting
      anchor = target.anchor
      if let id = target.id, let position = target.position { readingPositions[id] = position }
      restoring = target.id
      focusBody = target.focused ? target.id : nil
      selected = target.id
      visitNumber += 1
      return
    }
    if back { past.removeAll() } else { future.removeAll() }
    objectWillChange.send()
  }
  func step(_ delta: Int, in rows: [Record]) {
    changingRoute = false
    guard !rows.isEmpty else { return }
    let i = rows.firstIndex { $0.id == selected } ?? (delta > 0 ? -1 : rows.count)
    selected = rows[min(rows.count - 1, max(0, i + delta))].id
  }

  private struct Action {
    var token: String
    let label: String
  }
  private var undoActions = [Action]()
  private var redoActions = [Action]()
  @Published private(set) var actionName: String?
  @Published private(set) var redoName: String?
  var redoing: Bool { redoName != nil }
  func remember(_ token: String?, action: String) {
    guard let token else { return }
    undoActions.append(Action(token: token, label: action))
    if undoActions.count > 100 { undoActions.removeFirst() }
    redoActions.removeAll()
    actionName = action
    redoName = nil
  }
  func reverseChange(redo: Bool = false) {
    var source = redo ? redoActions : undoActions
    guard let action = source.popLast(), !hasDrafts else { return }
    do {
      var request = try Storage.Request(kind, "reverseSelection")
      request.data = action.token
      request.names = source.map(\.token)
      request.now = Date()
      let reply = try Storage.perform(request, as: Record.self)
      guard let token = reply.name, let remaining = reply.names, remaining.count == source.count
      else { throw CocoaError(.fileReadCorruptFile) }
      for i in source.indices { source[i].token = remaining[i] }
      let inverse = Action(token: token, label: action.label)
      if redo { redoActions = source; undoActions.append(inverse) }
      else { undoActions = source; redoActions.append(inverse) }
      actionName = undoActions.last?.label
      redoName = redoActions.last?.label
      notify_post(kind.scheme + ".changed")
      error = nil
      reload()
    } catch { self.error = error.localizedDescription }
  }
  var query: String {
    get { filter.text }
    set { filter.text = newValue }
  }
  private let searchWorker = SearchWorker()
  private var pendingSearch: Task<Void, Never>?
  private var typing = false
  var searchText: String {
    get { query }
    set {
      typing = true
      defer { typing = false }
      query = newValue
    }
  }
  private var hits: [UUID: Int]?
  func ranked(_ rows: [Record]) -> [Record] {
    guard !query.isEmpty, filter.sort == nil, let hits else { return rows }
    return rows.sorted { (hits[$0.id] ?? Int.max) < (hits[$1.id] ?? Int.max) }
  }
  private var excerpts = [UUID: SearchExcerpt]()
  private var searchVersion: Int?
  private var searchOffset = 0
  @Published private(set) var searchLoading = false
  @Published private(set) var hasMoreSearch = false

  func excerpt(_ id: UUID) -> Text? {
    guard drafts[id] == nil, let hit = excerpts[id],
      let range = Range(NSRange(location: hit.start, length: hit.length), in: hit.text)
    else { return nil }
    var value = AttributedString(hit.text)
    if let r = Range(range, in: value) {
      value[r].font = .body.bold()
      value[r].foregroundColor = .primary
    }
    return Text(value)
  }

  func loadMoreSearch() {
    guard hasMoreSearch, !searchLoading else { return }
    fetchPage(first: false)
  }

  private func fetchPage(first: Bool) {
    searchLoading = true
    do {
      var request = try Storage.Request(kind, "filter")
      var criteria = filter
      criteria.pageSize = 50
      criteria.pageOffset = searchOffset
      criteria.pageVersion = searchVersion
      request.filter = criteria
      pendingSearch = Task { [weak self, searchWorker, request] in
        do {
          if first { try await Task.sleep(nanoseconds: 90_000_000) }
          let reply = try await searchWorker.run(request)
          try Task.checkCancellation()
          guard let self else { return }
          let ids = reply.rows ?? []
          for id in ids {
            self.hits?[id] = self.searchOffset
            self.searchOffset += 1
          }
          for (key, excerpt) in reply.snippets ?? [:] {
            if let id = UUID(uuidString: key) { self.excerpts[id] = excerpt }
          }
          self.searchVersion = reply.version
          self.hasMoreSearch = reply.hasMore == true
          self.searchLoading = false
        } catch {
          guard !Task.isCancelled, let self else { return }
          self.searchLoading = false
          self.error = error.localizedDescription
        }
      }
    } catch {
      searchLoading = false
      self.error = error.localizedDescription
    }
  }
  func refreshSearch() {
    pendingSearch?.cancel()
    pendingSearch = nil
    searchLoading = false
    hasMoreSearch = false
    searchVersion = nil
    searchOffset = 0
    excerpts.removeAll()
    hits = nil
    guard !query.isEmpty || filter.advanced else { return }
    if typing && !query.isEmpty {
      hits = [:]
      fetchPage(first: true)
      return
    }
    do {
      var request = try Storage.Request(kind, "filter")
      request.filter = filter
      if let ids = try Storage.perform(request, as: UUID.self).rows {
        hits = Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
      }
    } catch { self.error = error.localizedDescription }
  }
  func matchesText(_ row: Record, fields: @autoclosure () -> [String]) -> Bool {
    if filter.advanced { return hits?[row.id] != nil }
    if query.isEmpty { return true }
    if catalog.label(row.collectionID).localizedStandardContains(query) { return true }
    if let hits, drafts[row.id] == nil { return hits[row.id] != nil }
    return fields().contains { $0.localizedStandardContains(query) }
  }
  @Published var error: String?
  @Published var ready = false
  @Published var searchRequest = 0
  @Published var focusTitle: UUID?
  @Published var focusBody: UUID?
  @Published var dailyContext = UserDefaults.standard.bool(forKey: "IncludeCompletedTasks") {
    didSet { UserDefaults.standard.set(dailyContext, forKey: "IncludeCompletedTasks") }
  }
  @Published var previews = [TaskPreview]()
  @Published var tasksAvailable = false
  private var version: Int?
  private(set) var loadingGeneration: Int?
  private var previewVersion: Int?
  private var previewSource: EntityRef?
  private var staged: [UUID: [String: Data]] = [:]
  func stageFile(_ bytes: Data, for id: UUID) throws -> String {
    var request = try Storage.Request(kind, "fileKey")
    request.payload = bytes
    guard let key = try Storage.perform(request, as: String.self).name else {
      throw CocoaError(.fileReadCorruptFile)
    }
    staged[id, default: [:]][key] = bytes
    return "haru-file:" + key
  }
  func file(_ key: String, for id: UUID) throws -> Data {
    if let bytes = staged[id]?[key] { return bytes }
    var request = try Storage.Request(kind, "file")
    request.name = key
    guard let bytes = try Storage.perform(request, as: String.self).payload else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return bytes
  }
  private var drafts = [UUID: Record]()
  var hasDrafts: Bool { !drafts.isEmpty }

  init() { _ = MediaStaging.sweep; reload() }
  func reload() {
    do {
      let incremental = version != nil && drafts.isEmpty && !catalog.records.contains { $0.id.hasPrefix("legacy:") }
      var request = try Storage.Request(kind, incremental ? "loadChanges" : "load")
      request.version = version
      let result = try Storage.perform(request, as: Record.self)
      if let rows = result.rows {
        version = result.version
        loadingGeneration = drafts.isEmpty ? version : nil
        defer { loadingGeneration = nil }
        if result.changed == true {
          var updated = items
          var positions = [UUID: Int]()
          if rows.count > 4 {
            positions = Dictionary(uniqueKeysWithValues: items.indices.map { (items[$0].id, $0) })
          }
          for row in rows {
            let index = rows.count > 4 ? positions[row.id] : items.firstIndex { $0.id == row.id }
            if let index { updated[index] = row } else { updated.append(row) }
          }
          refreshSearch()
          items = updated
        } else {
          catalog = Catalog(records: result.groups ?? [], paths: result.paths ?? [:])
          refreshSearch()
          items = rows.filter { drafts[$0.id] == nil } + Array(drafts.values)
        }
      }
      ready = true
    } catch { self.error = error.localizedDescription }
  }
  @Published var blankPage: Record?
  func item(_ id: UUID?) -> Record? {
    guard let id else { return nil }
    return items.first { $0.id == id } ?? (blankPage?.id == id ? blankPage : nil)
  }
  func save(_ row: Record) {
    guard ready else { return }
    // A date, folder or favorite on an unwritten page belongs to the draft.
    if blankPage?.id == row.id, row.revision == 0, row.body.isEmpty,
      (row as? Note)?.title.isEmpty != false {
      blankPage = row
      return
    }
    let index = items.firstIndex { $0.id == row.id }
    if let index, items[index].revision != row.revision {
      error = "Item changed. Please try again."
      return
    }
    var next = row
    next.modified = Date()
    do {
      next.revision += 1
      let boardAssets = Set((next as? Note)?.board?.values.compactMap(\.image) ?? [])
      let media = staged[row.id]?.filter {
        boardAssets.contains($0.key) || next.body.contains("](haru-file:" + $0.key + ")")
      }
      let properties = row.revision > 0 && index.map { items[$0].body == next.body } == true
      // A pasted or removed deep link also changes the shared identity index.
      // Ordinary prose edits still avoid a second SQLite writer.
      let updateLinks = drafts[row.id] != nil || index.map { i in
        let prior = items[i]
        return prior.links != row.links || prior.trashed != row.trashed
          || (!properties && (prior.body.contains("haru-") || row.body.contains("haru-")))
          || (prior as? Note)?.properties != (row as? Note)?.properties
          || Set((prior as? Note)?.board?.values.compactMap(\.note) ?? [])
            != Set((row as? Note)?.board?.values.compactMap(\.note) ?? [])
      } != false
      let token = try Storage.write(
        next, in: kind, media: media, properties: properties, updateLinks: updateLinks
      ) { next = $0 }
      remember(token, action: "edit details")
      staged[row.id] = nil
      drafts[next.id] = nil
      if drafts.isEmpty { error = nil }
    } catch {
      next.revision = row.revision
      drafts[next.id] = next
      self.error = "Unsaved changes. " + error.localizedDescription
    }
    refreshSearch()
    if blankPage?.id == next.id { blankPage = nil }
    if let index {
      replacement = (items[index], next)
      items[index] = next
    } else { items.append(next) }
    if let prior = row as? Todo, let updated = next as? Todo, prior.completed == nil, updated.completed != nil {
      reload()
    }
  }
  func retry() { for row in Array(drafts.values) { save(row) } }
  func binding<T>(_ row: Record, _ key: WritableKeyPath<Record, T>) -> Binding<T> {
    Binding(
      get: { (self.item(row.id) ?? row)[keyPath: key] },
      set: { value in
        guard var current = self.item(row.id) else { return }
        current[keyPath: key] = value
        self.save(current)
      })
  }
  func archiveData(only subset: [Record]? = nil) throws -> Data {
    let items = subset ?? self.items
    var groups = catalog.records
    if subset != nil {
      guard !hasDrafts && !items.isEmpty else { throw CocoaError(.fileWriteUnknown) }
      var selection = try Storage.Request(kind, "exportGroups")
      selection.names = items.map { $0.id.uuidString }
      groups = try Storage.perform(selection, as: Record.self).groups ?? []
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .secondsSince1970
    var request = try Storage.Request(kind, "exportFiles")
    request.bodies = (items.map(\.body) + groups.map(\.body)).filter {
      $0.contains("haru-file:")
    }
    for case let note as Note in items {
      for key in note.board?.values.compactMap(\.image) ?? [] {
        request.bodies?.append("](haru-file:" + key + ")")
      }
    }
    let media = try Storage.perform(request, as: String.self).media
    return try encoder.encode(
      LibraryArchive(domain: kind, format: 1, groups: groups, items: items, media: media))
  }
  func importArchive(_ data: Data) throws {
    guard !hasDrafts else { throw CocoaError(.fileWriteUnknown) }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .secondsSince1970
    let archive: LibraryArchive<Record>
    if let current = try? decoder.decode(LibraryArchive<Record>.self, from: data) {
      archive = current
    } else {
      decoder.dateDecodingStrategy = .iso8601
      archive = LibraryArchive(
        domain: kind, format: 1, groups: [], items: try decoder.decode([Record].self, from: data))
    }
    var request = try Storage.Request(kind, "importArchive")
    request.data = String(decoding: try JSONEncoder().encode(archive), as: UTF8.self)
    _ = try Storage.perform(request, as: Record.self)
    notify_post(kind.scheme + ".changed")
    reload()
  }
  struct BlockVisit: Equatable {
    let record: UUID
    let anchor: String
    let nonce = UUID()
  }
  @Published var blockVisit: BlockVisit?
  func requestedBlock(_ id: UUID, in text: String) -> NSRange? {
    guard let visit = blockVisit, visit.record == id else { return nil }
    blockVisit = nil
    guard let edit = Writing.edit("findBlock", text: text,
      selection: NSRange(location: 0, length: 0), label: visit.anchor) else {
      error = "This paragraph was removed or its link is duplicated."
      return nil
    }
    return edit.selection
  }
  func resolve(_ url: URL) -> Record? {
    guard url.scheme == kind.scheme, url.host == kind.singular,
      let id = UUID(uuidString: url.lastPathComponent)
    else { return nil }
    reload()
    guard let row = item(id) else {
      error = "This item is unavailable."
      return nil
    }
    blockVisit = nil
    if let anchor = url.fragment {
      guard !row.trashed, url.pathComponents.count == 2, url.query == nil,
        Writing.edit("findBlock", text: row.body, selection: NSRange(location: 0, length: 0),
          label: anchor) != nil else {
        error = "This paragraph was removed or its link is duplicated."
        return nil
      }
      blockVisit = BlockVisit(record: id, anchor: anchor)
    }
    #if os(macOS)
      NSApp.activate(ignoringOtherApps: true)
    #endif
    return row
  }

}

extension Library where Record: Written {
  func refreshTasks(force: Bool = false) {
    let installed = Kind.tasks.isInstalled
    if installed != tasksAvailable { tasksAvailable = installed }
    guard let row = item(selected) else {
      if !previews.isEmpty { previews = [] }
      previewSource = nil
      return
    }
    if previewSource != row.ref {
      previewSource = row.ref
      previewVersion = nil
      previews = []
    }
    guard
      installed
        || FileManager.default.fileExists(atPath: (try? Storage.Request(.tasks, "load").path) ?? "")
    else { return }
    do {
      let result = try TaskAccess.previews(
        for: row.ref, day: dailyContext ? (row as? Entry)?.date : nil,
        version: force ? nil : previewVersion)
      if let rows = result.rows {
        previews = rows
        previewVersion = result.version
      }
    } catch { if force { self.error = error.localizedDescription } }
  }
  func linkTask(_ title: String, from row: Record) {
    guard !title.isEmpty, tasksAvailable, !row.trashed, drafts[row.id] == nil else { return }
    do {
      try TaskAccess.derive(title, from: row.ref)
      refreshTasks(force: true)
    } catch { self.error = error.localizedDescription }
  }
  func togglePreview(_ task: TaskPreview, from row: Record) {
    guard tasksAvailable, !row.trashed else { return }
    do {
      try TaskAccess.toggle(task, from: row.ref, day: dailyContext ? (row as? Entry)?.date : nil)
    } catch {
      self.error = error.localizedDescription
    }
    refreshTasks(force: true)
  }
}
