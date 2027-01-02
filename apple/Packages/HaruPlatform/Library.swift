import Combine
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Serialize user drops without running synchronous database or EventKit work
// on the main executor. Only value snapshots cross this boundary.
actor DropWriter {
  static let shared = DropWriter()
  func perform<T>(_ work: @Sendable () throws -> T) rethrows -> T { try work() }
}

// A second library can open before the first library’s optimistic edit reaches
// storage. Track only active writers, without extending their lifetime.
@MainActor private let documentWriters = NSHashTable<AnyObject>.weakObjects()

// Value snapshot for one durable document write. Persisted off the main
// executor while the in-memory model reflects the optimistic revision.
private struct LibraryDocumentJob<Record: Entity>: @unchecked Sendable {
  let id: UUID
  let revision: Int
  let row: Record
  let prior: Record?
  let stagedMedia: [String: Data]?
  let hasDraft: Bool
  let recordsActivity: Bool
}

private enum LibraryDocumentOutcome<Record: Entity>: @unchecked Sendable {
  case success(job: LibraryDocumentJob<Record>, token: String?, saved: Record?)
  case failure(job: LibraryDocumentJob<Record>, message: String)
}

private final class LibraryDocumentOutcomes<Record: Entity>: @unchecked Sendable {
  private let lock = NSLock()
  private var values: [LibraryDocumentOutcome<Record>] = []

  func append(_ value: LibraryDocumentOutcome<Record>) {
    lock.lock()
    values.append(value)
    lock.unlock()
  }

  func drain() -> [LibraryDocumentOutcome<Record>] {
    lock.lock()
    defer { lock.unlock() }
    let result = values
    values.removeAll(keepingCapacity: true)
    return result
  }
}

// Bound concurrent preview reads without blocking interactive search.
private actor PreviewReader {
  func read(_ request: Storage.Request) throws -> Data {
    try Task.checkCancellation()
    guard let data = try Storage.perform(request, as: String.self).payload else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return data
  }
}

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
      HaruButton("Show more results") { library.loadMoreSearch() }
        .frame(maxWidth: .infinity).padding(.vertical, 8)
    }
  }
}

/// Device-local presentation only. Store each override separately so windows
/// editing different destinations never replace each other's preferences.
@MainActor struct ViewPreferencesStore {
  private let prefix: String
  private let defaults: UserDefaults?

  init(domain: String) {
    let library = ProcessInfo.processInfo.environment["HARU_TEST_DIR"]
      ?? Bundle.main.object(forInfoDictionaryKey: "HaruTestDirectory") as? String
      ?? "local"
    prefix = "HaruViews.v2.\(domain).\(library)."
    defaults = Storage.benchmarkRoot == nil ? .standard : nil
  }

  // UserDefaults notifications can invalidate @AppStorage across the window.
  // Publish layout preferences after the current UI transaction. Reads across
  // panes see pending values immediately, and a later write or reset wins.
  private static var pending = [String: Data]()

  func read<Value: Codable>(_ key: String) -> Value? {
    let name = prefix + key
    guard let data = Self.pending[name] ?? defaults?.data(forKey: name) else { return nil }
    return try? JSONDecoder().decode(Value.self, from: data)
  }

  @discardableResult func write<Value: Codable>(_ value: Value, to key: String, afterUpdate: Bool = false) -> Bool {
    guard let defaults, let data = try? JSONEncoder().encode(value) else { return false }
    let name = prefix + key
    if afterUpdate {
      guard Self.pending.updateValue(data, forKey: name) == nil else { return true }
      DispatchQueue.main.async {
        guard let latest = Self.pending.removeValue(forKey: name) else { return }
        defaults.set(latest, forKey: name)
      }
    } else {
      Self.pending[name] = nil
      defaults.set(data, forKey: name)
    }
    return true
  }

  func reset(_ key: String) {
    Self.pending[prefix + key] = nil
    defaults?.removeObject(forKey: prefix + key)
  }
}

#if TASKS && os(macOS)
@MainActor @Observable private final class TaskSelectionState {
  var ids = Set<UUID>()
  var active = false
}
#endif

@MainActor class Library<Record: Entity>: ObservableObject {
  private let editorDocuments = NSMapTable<NSUUID, EditorSession.DocumentState>.strongToWeakObjects()

  // A refused publication never acquires the revision of the last accepted
  // record. Retain the local draft across view destruction in this library.
  private var refusedEdits: [UUID: (revision: Int, snapshot: EditorProjection.Publication)] = [:]

  // Conflicting input stays recoverable separately from drafts eligible for
  // automatic restoration. Never replace a newer record with this snapshot.
  private var compositionConflicts: [UUID: [EditorProjection.Publication]] = [:]

  func conflictingEditorDrafts(for id: UUID) -> [EditorProjection.Publication] {
    sourceLibrary?.conflictingEditorDrafts(for: id) ?? compositionConflicts[id] ?? []
  }

  func pendingEditorDraft(for id: UUID) -> EditorProjection.Publication? {
    if let sourceLibrary { return sourceLibrary.pendingEditorDraft(for: id) }
    guard let pending = refusedEdits[id], let row = item(id), !row.trashed,
      row.revision == pending.revision else { return nil }
    return pending.snapshot
  }

  func acceptEditorPublication(_ snapshot: EditorProjection.Publication, for id: UUID) -> Bool {
    if let sourceLibrary { return sourceLibrary.acceptEditorPublication(snapshot, for: id) }
    if let receipt = snapshot.receipt, !receipt.active || receipt.accepted { return false }
    if let base = snapshot.compositionBase {
      guard base.record == id else { return false }
      guard let current = item(id), !current.trashed, base.matches(EditorProjection.CompositionBase(current)) else {
        compositionConflicts[id, default: []].append(snapshot.recoveryCopy)
        error = "This document changed during text input. Your edit was kept separately in this session."
        return false
      }
    }
    guard let row = item(id), !row.trashed else { return false }
    func install() -> Bool {
      updateBodyAndEmbeds(snapshot.body, embeds: snapshot.embeds, for: id, runs: snapshot.runs,
        edit: snapshot.edit, typed: snapshot.typed, nativeBlocks: snapshot.nativeBlocks,
        requireTyped: true, resizes: snapshot.receipt?.resizes ?? [])
    }
    if let session = snapshot.session {
      guard session.document === editorDocument(for: id) else { return false }
      guard !snapshot.wasConflicted, session.matchesSource(row, generation: snapshot.projectedRevision) else {
        if snapshot.owner?.session === session { snapshot.owner?.rejectStalePublication() }
        compositionConflicts[id, default: []].append(snapshot.recoveryCopy)
        error = "This document changed during editing. Your edit was kept separately in this session."
        return false
      }
      guard ready, canWrite(id), let typed = snapshot.typed else {
        if snapshot.receipt == nil { refusedEdits[id] = (row.revision, snapshot.recoveryCopy) }
        return false
      }
      var accepted: Record?
      do {
        try session.publishProjection(typed, record: id, history: snapshot.history) { [self] in
          guard install(), let next = item(id), next.richDocumentV3 == typed,
            next.body.utf8.elementsEqual(snapshot.body.utf8), next.richBlocks == snapshot.nativeBlocks,
            (next.embeds ?? []) == snapshot.embeds else { return false }
          var checked = Set<String>()
          for resize in (snapshot.receipt?.resizes ?? []).reversed() where checked.insert(resize.attachmentID).inserted {
            guard next.attachments?[resize.attachmentID]?.displayFraction == resize.updatedFraction else { return false }
          }
          accepted = next
          return true
        }
      } catch {
        if snapshot.receipt == nil { refusedEdits[id] = (row.revision, snapshot.recoveryCopy) }
        self.error = "Document edit failed. " + error.localizedDescription
        return false
      }
      guard let accepted else { return false }
      session.acknowledgeProjection(accepted)
      snapshot.accepted()
    } else if !install() {
      refusedEdits[id] = (row.revision, snapshot.recoveryCopy)
      return false
    }
    refusedEdits[id] = nil
    return true
  }

  func editorDocument(for id: UUID) -> EditorSession.DocumentState {
    if let sourceLibrary { return sourceLibrary.editorDocument(for: id) }
    if let existing = editorDocuments.object(forKey: id as NSUUID) { return existing }
    let state = EditorSession.DocumentState()
    editorDocuments.setObject(state, forKey: id as NSUUID)
    return state
  }

  let views: ViewPreferencesStore
  private(set) weak var sourceLibrary: Library<Record>?
  private(set) weak var secondaryLibrary: Library<Record>?
  // These snapshots are derived from library data, never selection or scroll position.
  // Release them immediately on replacement, including when a library is locked.
  func invalidateRows() {}

  private func sourceChanged() {
    invalidateRows()
    completionCache = nil
    objectWillChange.send()
    refreshSearch()
    recordsChanged()
  }
  // Only explicit destination navigation sets this. Typing a query or
  // applying a temporary predicate never creates a new preference key.
  @Published var namedView: String?
  private struct Place: Codable {
    var id: UUID?
    var y: CGFloat
    var visited = Date()
  }
  private var places: [String: Place] = [:]
  @Published private(set) var viewportRevision = 0

  func rememberPlace(_ key: String) {
    places[key] = Place(id: selected, y: readListOffset?() ?? listOffset)
    if places.count > 32, let oldest = places.min(by: { $0.value.visited < $1.value.visited }) {
      places.removeValue(forKey: oldest.key)
    }
  }

  func scenePlaces(_ key: String) -> Data? {
    rememberPlace(key)
    return try? JSONEncoder().encode(places)
  }

  func resumePlaces(_ data: Data?, key: String, rows: [Record]) {
    guard let data, let prior = try? JSONDecoder().decode([String: Place].self, from: data) else { return }
    places.merge(prior) { current, _ in current }
    guard places[key] != nil, !showingDetail, focusBody == nil, blankPage == nil,
      !filter.hasCriteria, !canGoBack else { return }
    #if os(iOS)
      restorePlace(key, rows: [])
    #else
      restorePlace(key, rows: rows, selectFirst: kind == .notes)
    #endif
  }

  func restorePlace(_ key: String, rows: [Record], selectFirst: Bool = false) {
    let place = places[key]
    let match = place?.id.flatMap { id in rows.first { $0.id == id } }
    selected = match?.id ?? (selectFirst ? rows.first?.id : nil)
    listOffset = place?.y ?? 0
    restoredOffset = listOffset
    viewportRevision += 1
  }

  var graphPositions: [String: Data] = [:]

  func clearViewFilters() { filter = SearchFilter() }

  func openNamedView(_ key: String, criteria: SearchFilter) {
    namedView = key
    filter = criteria
  }

  // Per-window candidate snapshot. No titles or names are written to a shared index.
  var completionCache: (excluded: UUID?, options: [InputOption])?
  // Unlike the storage generation this also changes for unsaved edits.
  private var contentRevision = UUID()
  var libraryRevision: UUID { sourceLibrary?.libraryRevision ?? contentRevision }

  private var localCatalogRevision = UUID()
  var catalogRevision: UUID { sourceLibrary?.catalogRevision ?? localCatalogRevision }

  @Published private var storedCatalog = Catalog() {
    didSet {
      localCatalogRevision = UUID()
      contentRevision = UUID()
      cachedTrash = nil
      invalidateRows()
      completionCache = nil
      // A full reload installs catalog and rows together. Notify the other
      // pane once from storedItems, after its generation is current.
      if loadingGeneration == nil { secondaryLibrary?.sourceChanged() }
    }
  }
  var catalog: Catalog {
    get { sourceLibrary?.catalog ?? storedCatalog }
    set {
      if let sourceLibrary { sourceLibrary.catalog = newValue }
      else { storedCatalog = newValue }
    }
  }
  #if TASKS && os(macOS)
    // A checkbox changes selection readers, not every observer of the library.
    // Keep mode independent: selection mode may be active with no IDs yet.
    private let selectionState = TaskSelectionState()
    var selection: Set<UUID> {
      get { selectionState.ids }
      set { selectionState.ids = newValue }
      _modify { yield &selectionState.ids }
    }
    var selecting: Bool {
      get { selectionState.active }
      set { selectionState.active = newValue }
    }
  #else
    @Published var selection = Set<UUID>()
    @Published var selecting = false
  #endif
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
    if !selection.isEmpty { selection.removeAll() }
    if selecting { selecting = false }
  }
  func toggleSelection(_ id: UUID, in rows: @autoclosure () -> [Record] = []) {
    #if os(macOS)
      if NSEvent.modifierFlags.contains(.shift) {
        if !selecting { selecting = true }
        selectRange(to: id, in: rows())
        return
      }
    #endif
    if !selecting { selecting = true }
    anchor = id
    selection.formSymmetricDifference([id])
    if selection.isEmpty { endSelection() }
  }
  func selectAll(_ rows: [Record]) {
    let ids = Set(rows.map(\.id))
    guard !ids.isEmpty else { return }
    selecting = true
    selection = ids
    anchor = rows.first?.id
  }
  func invertSelection(_ rows: [Record]) {
    let all = Set(rows.map(\.id))
    selection = all.subtracting(selection)
    if selection.isEmpty {
      endSelection()
    } else {
      selecting = true
    }
  }
  func reconcileSelection(visibleIDs: Set<UUID>) {
    guard selecting else { return }
    selection.formIntersection(visibleIDs)
    if selection.isEmpty { endSelection() }
  }
  func choose(_ id: UUID, in rows: @autoclosure () -> [Record] = []) {
    #if os(macOS)
      let mods = NSEvent.modifierFlags
      if mods.contains(.shift) {
        if !selecting { selecting = true }
        selectRange(to: id, in: rows())
        return
      }
      if mods.contains(.command) {
        if !selecting { selecting = true }
        anchor = id
        if !selection.insert(id).inserted { selection.remove(id) }
        if selection.isEmpty { endSelection() }
        return
      }
      if selecting {
        endSelection()
      }
      anchor = id
      selected = id
    #else
      anchor = id
      guard selecting else {
        selected = id
        return
      }
      if !selection.insert(id).inserted { selection.remove(id) }
      if selection.isEmpty { endSelection() }
    #endif
  }
  let feedback: FeedbackCenter
  private var retentionChecked = false

  @discardableResult func organize(
    _ rows: [Record], _ command: String, name: String? = nil, data: String? = nil
  ) -> Bool {
    guard !hasDrafts else {
      error = "Save your drafts before organizing items."
      return false
    }
    do {
      let request = try Storage.Request(kind, .organize(targets: JSONEncoder().encode(rows.map { ItemTarget(id: $0.id, revision: $0.revision) }), command: command, name: name, data: data), now: Date())
      let token = try Storage.perform(request, as: Record.self).name
      if command != "purge" {
        remember(token, action: command, affectedIDs: Set(rows.map(\.id)))
      }
      notify_post(kind.scheme + ".changed")
      reload()
      didOrganize(rows, command, name)
      error = nil
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  func organizeDrop(_ rows: [Record], _ command: String, name: String? = nil) -> Bool {
    guard !rows.isEmpty else { return false }
    let domain = kind
    let targets = rows.map { ItemTarget(id: $0.id, revision: $0.revision) }
    return submitDrop(action: command, affectedIDs: Set(rows.map(\.id)), write: {
      let request = try Storage.Request(domain, .organize(targets: JSONEncoder().encode(targets),
        command: command, name: name, data: nil), now: Date())
      let token = try Storage.perform(request, as: Record.self).name
      notify_post(domain.scheme + ".changed")
      return token
    }) { [self] success in
      if success { didOrganize(rows, command, name) }
    }
  }

  private func didOrganize(_ rows: [Record], _ command: String, _ name: String?) {
    let receipt = topUndoReceipt
    if command == "trash" {
      let plural = kind == .journal ? "entries" : "\(kind.singular)s"
      feedback.post(
        .itemsTrashed(
          count: rows.count,
          singular: kind.singular,
          plural: plural,
          undo: { [weak self] in
            if let receipt { self?.undo(receipt: receipt) }
          },
          receipt: receipt
        ))
    } else if command == "move", rows.count > 1 {
      let plural = kind == .journal ? "entries" : "\(kind.singular)s"
      let destination = name.flatMap { $0.isEmpty ? nil : catalog.label($0) }
      feedback.post(
        .itemsMoved(
          count: rows.count,
          singular: kind.singular,
          plural: plural,
          destination: destination,
          undo: { [weak self] in
            if let receipt { self?.undo(receipt: receipt) }
          },
          receipt: receipt
        ))
    }
    if matchesRemovingOrganizeCommand(command) {
      reconcileSelection(visibleIDs: Set(items.filter { !$0.trashed }.map(\.id)))
    }
  }

  private func matchesRemovingOrganizeCommand(_ command: String) -> Bool {
    command == "trash" || command == "restore" || command == "move" || command == "purge"
  }

  @discardableResult func trashCollection(
    _ record: CollectionRecord, disposition: String = "subtree"
  ) -> Bool {
    guard !hasDrafts else {
      error = "Save your drafts before deleting."
      return false
    }
    do {
      let targets = try JSONEncoder().encode([CollectionTarget(id: record.id, revision: record.revision)])
      let request = try Storage.Request(
        kind,
        .organize(
          targets: targets,
          command: "trashCollection",
          name: nil,
          data: disposition == "subtree" ? nil : disposition),
        now: Date())
      let token = try Storage.perform(request, as: Record.self).name
      let receipt = remember(token, action: "trash")
      notify_post(kind.scheme + ".changed")
      reload()
      feedback.post(
        .collectionTrashed(
          label: record.kind.label,
          undo: { [weak self] in
            if let receipt { self?.undo(receipt: receipt) }
          },
          receipt: receipt
        ))
      error = nil
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  @discardableResult func archiveCollection(
    _ record: CollectionRecord, disposition: String = "subtree"
  ) -> Bool {
    guard !hasDrafts else {
      error = "Save your drafts before archiving."
      return false
    }
    do {
      let targets = try JSONEncoder().encode([CollectionTarget(id: record.id, revision: record.revision)])
      let request = try Storage.Request(
        kind,
        .organize(
          targets: targets,
          command: "archiveCollection",
          name: nil,
          data: disposition == "subtree" ? nil : disposition),
        now: Date())
      let token = try Storage.perform(request, as: Record.self).name
      remember(token, action: "archive")
      notify_post(kind.scheme + ".changed")
      reload()
      error = nil
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  @discardableResult func unarchiveCollection(_ record: CollectionRecord) -> Bool {
    guard !hasDrafts else {
      error = "Save your drafts before unarchiving."
      return false
    }
    do {
      let targets = try JSONEncoder().encode([CollectionTarget(id: record.id, revision: record.revision)])
      let request = try Storage.Request(
        kind,
        .organize(targets: targets, command: "unarchiveCollection", name: nil, data: nil),
        now: Date())
      let token = try Storage.perform(request, as: Record.self).name
      remember(token, action: "unarchive")
      notify_post(kind.scheme + ".changed")
      reload()
      error = nil
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  @discardableResult func moveCollection(
    _ record: CollectionRecord, to parentID: String?, position: Int? = nil, siblingOrder: [String]? = nil
  ) -> Bool {
    guard !hasDrafts else {
      error = "Save your drafts before moving."
      return false
    }
    do {
      let targets = try JSONEncoder().encode([CollectionTarget(id: record.id, revision: record.revision)])
      var payload: String?
      if position != nil || siblingOrder != nil {
        var obj: [String: Any] = [:]
        if let position { obj["position"] = position }
        if let siblingOrder { obj["siblingOrder"] = siblingOrder }
        let jsonData = try JSONSerialization.data(withJSONObject: obj)
        payload = String(data: jsonData, encoding: .utf8)
      }
      let request = try Storage.Request(
        kind,
        .organize(targets: targets, command: "moveCollection", name: parentID, data: payload),
        now: Date())
      let token = try Storage.perform(request, as: Record.self).name
      remember(token, action: "move")
      notify_post(kind.scheme + ".changed")
      reload()
      error = nil
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  @discardableResult func reorderCollections(_ records: [CollectionRecord]) -> Bool {
    guard !records.isEmpty else { return true }
    guard !hasDrafts else {
      error = "Save your drafts before reordering."
      return false
    }
    do {
      let targets = try JSONEncoder().encode(
        records.map { CollectionTarget(id: $0.id, revision: $0.revision) })
      let request = try Storage.Request(
        kind,
        .organize(targets: targets, command: "reorderCollections", name: nil, data: nil),
        now: Date())
      let token = try Storage.perform(request, as: Record.self).name
      remember(token, action: "reorder")
      notify_post(kind.scheme + ".changed")
      reload()
      error = nil
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  @discardableResult func restoreCollection(_ record: CollectionRecord) -> Bool {
    guard !hasDrafts else {
      error = "Save your drafts before restoring."
      return false
    }
    do {
      let targets = try JSONEncoder().encode([CollectionTarget(id: record.id, revision: record.revision)])
      let request = try Storage.Request(kind, .organize(targets: targets, command: "restoreCollection", name: nil, data: nil), now: Date())
      let token = try Storage.perform(request, as: Record.self).name
      remember(token, action: "restore")
      notify_post(kind.scheme + ".changed")
      reload()
      error = nil
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  @discardableResult func purgeCollection(_ record: CollectionRecord) -> Bool {
    guard !hasDrafts else {
      error = "Save your drafts before permanently deleting."
      return false
    }
    do {
      let targets = try JSONEncoder().encode([CollectionTarget(id: record.id, revision: record.revision)])
      let request = try Storage.Request(kind, .organize(targets: targets, command: "purgeCollection", name: nil, data: nil), now: Date())
      _ = try Storage.perform(request, as: Record.self)
      notify_post(kind.scheme + ".changed")
      reload()
      error = nil
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }

  @discardableResult func restoreFromTrash(_ rows: [Record], destination: String? = nil) -> Bool {
    organize(rows, "restore", name: destination)
  }

  @discardableResult func purgeFromTrash(_ rows: [Record]) -> Bool {
    guard !rows.isEmpty else { return true }
    return organize(rows, "purge")
  }

  @discardableResult func emptyTrash() -> Bool {
    guard !hasDrafts else {
      error = "Save your drafts before emptying Trash."
      return false
    }
    let containers = trashedContainers
    if !containers.isEmpty {
      do {
        let targets = try JSONEncoder().encode(containers.map { CollectionTarget(id: $0.id, revision: $0.revision) })
        let request = try Storage.Request(kind, .organize(targets: targets, command: "purgeCollection", name: nil, data: nil), now: Date())
        _ = try Storage.perform(request, as: Record.self)
        notify_post(kind.scheme + ".changed")
        reload()
      } catch {
        self.error = error.localizedDescription
        return false
      }
    }
    let remaining = items.filter(\.trashed)
    if !remaining.isEmpty {
      guard purgeFromTrash(remaining) else { return false }
    }
    endSelection()
    error = nil
    return true
  }

  var trashedContainers: [CollectionRecord] {
    catalog.trashedGroups(kind.primary) + (kind == .tasks ? catalog.trashedGroups(.habit) : [])
  }

  private struct TrashIndex {
    var standalone = [Int]()
    var counts = [String: Int]()
    var total = 0
  }
  private var cachedTrash: TrashIndex?
  private var trashIndex: TrashIndex {
    if let sourceLibrary { return sourceLibrary.trashIndex }
    if let cachedTrash { return cachedTrash }
    var index = TrashIndex()
    let containers = Set(trashedContainers.map(\.id))
    let rows = items
    for i in rows.indices where rows[i].trashed {
      index.total += 1
      if let id = rows[i].trashedWith { index.counts[id, default: 0] += 1 }
      if rows[i].trashedWith.map(containers.contains) != true { index.standalone.append(i) }
    }
    cachedTrash = index
    return index
  }

  var standaloneTrashedItems: [Record] {
    let rows = items
    return trashIndex.standalone.map { rows[$0] }
  }

  func trashedItemCount(in container: CollectionRecord) -> Int {
    trashIndex.counts[container.id] ?? 0
  }

  var totalTrashEntriesCount: Int {
    trashedContainers.count + trashIndex.standalone.count
  }

  var totalTrashAffectedCount: Int {
    trashedContainers.count + trashIndex.total
  }

  func originalLocationName(for row: Record) -> String? {
    guard let cid = row.collectionID, !cid.isEmpty else {
      return kind == .tasks ? "Inbox" : nil
    }
    if let group = catalog.anyGroup(cid) {
      return group.name
    }
    let path = catalog.label(cid)
    return path == "Unavailable" ? nil : path
  }

  func needsRecoveryLocation(for rows: [Record]) -> Bool {
    rows.contains { row in
      guard let cid = row.collectionID, !cid.isEmpty else { return false }
      return catalog.activeGroup(cid) == nil
    }
  }

  func enforceTrashRetentionPolicy() {
    guard !retentionChecked, ready, !hasDrafts else { return }
    retentionChecked = true
    let days = UserDefaults.standard.integer(forKey: "HaruTrashRetentionDays")
    guard days > 0, let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else {
      return
    }
    let expiredContainers = trashedContainers.filter { ($0.deletedAt ?? .distantFuture) < cutoff }
    for container in expiredContainers {
      _ = purgeCollection(container)
    }
    let expiredItems = standaloneTrashedItems.filter { ($0.deletedAt ?? $0.modified) < cutoff }
    if !expiredItems.isEmpty {
      _ = purgeFromTrash(expiredItems)
    }
  }
  let backups = BackupState<Record>()
  @Published var exchanging = false
  @Published var transferring = false
  @Published var preferences = false
  @Published var filesVisible = false
  @Published var editingSearch: CollectionRecord?
  var routesOwnCriteria: Bool { false }
  func leavingRoute() {}
  func criteriaWillChange() {}

  @Published var filter = SearchFilter() {
    willSet {
      guard newValue != filter else { return }
      criteriaWillChange()
      guard !routesOwnCriteria else { return }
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
  // Hoist the common unfiltered case out of row loops. Rule and sort are
  // already applied by the storage projection.
  var needsRowMatching: Bool {
    let criteria = filter
    return criteria.tag != nil || criteria.advanced || !criteria.text.isEmpty
  }
  func matchesTag(_ row: Record) -> Bool {
    guard let tagFilter, filter.descendants != true else { return true }
    return row.tagIDs?.contains(tagFilter) == true
  }
  @discardableResult func saveGroup(_ group: CollectionRecord) -> Bool { saveGroup(group, media: nil) }
  @discardableResult func saveGroup(_ group: CollectionRecord, media: [String: Data]?) -> Bool {
    do {
      var next = group
      next.revision += 1
      try Storage.write(next, in: kind, media: media)
      reload()
      if drafts.isEmpty, error != nil { error = nil }
      return catalog.records.contains(next)
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
  @discardableResult func createTag(_ request: LabelCreationRequest) -> CollectionRecord? {
    createTag(named: request.name, color: request.colorID, in: request.scope)
  }

  @discardableResult func createTag(named rawName: String, color: String? = nil,
    in scope: LabelScope = .library) -> CollectionRecord? {
    let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let existing = catalog.label(named: trimmed, in: scope) { return existing }
    var record = CollectionRecord(kind: .tag, name: trimmed)
    record.color = color
    guard saveGroup(record) else { return nil }
    return catalog.labels(in: scope).first(where: { $0.id == record.id }) ?? record
  }
  func tagUsageCount(for tagID: String) -> Int {
    items.filter { !$0.trashed && ($0.tagIDs?.contains(tagID) == true) }.count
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
  var items: [Record] {
    get { sourceLibrary?.items ?? storedItems }
    set {
      if let sourceLibrary { sourceLibrary.items = newValue }
      else { storedItems = newValue }
    }
    _modify {
      if let sourceLibrary { yield &sourceLibrary.items }
      else { yield &storedItems }
    }
  }
  // Keep only offsets, never a second copy of the documents. Secondary windows
  // share the owner's index, including after a single draft is replaced.
  private var itemOffsets: [UUID: Int]?
  // Only a delta with known replacements and appends can carry its index
  // across the publication. Other mutations still invalidate the old index.
  private var incomingOffsets: [UUID: Int]?
  // Value snapshots can be merged on a worker. No mutable model or cache
  // crosses the actor boundary. Tracked habit sources require filtering first.
  struct IndexedRows {
    var rows: [Record]
    var positions: [UUID: Int]

    mutating func merge(_ changes: [Record]) {
      for row in changes {
        if let index = positions[row.id] {
          rows[index] = row
        } else {
          positions[row.id] = rows.count
          rows.append(row)
        }
      }
    }

    func ordered(_ ids: [UUID]) -> [Record] {
      var result = [Record]()
      result.reserveCapacity(ids.count)
      for id in ids {
        if let index = positions[id] { result.append(rows[index]) }
      }
      return result
    }
  }

  var indexedSnapshot: IndexedRows? {
    guard trackedSources.isEmpty, let itemOffsets else { return nil }
    return IndexedRows(rows: storedItems, positions: itemOffsets)
  }

  func orderedItems(_ ids: [UUID]) -> [Record] {
    if let sourceLibrary { return sourceLibrary.orderedItems(ids) }
    let rows = storedItems
    if itemOffsets == nil {
      itemOffsets = Dictionary(uniqueKeysWithValues: rows.indices.lazy.map { (rows[$0].id, $0) })
    }
    return IndexedRows(rows: rows, positions: itemOffsets!).ordered(ids)
  }

  private var trackedSources = [UUID: Record]()
  // Only rows installed by reload can use the generation-checked storage projection.
  // Every local edit (including a draft or replacement) clears this eligibility.
  private var snapshotGeneration: Int?
  var scheduleGeneration: Int? {
    if let sourceLibrary { return sourceLibrary.scheduleGeneration }
    return snapshotGeneration
  }

  // TextKit already displays each local edit. Keep synchronous reads and
  // ordered persistence current, but let the surrounding task UI refresh
  // once after a burst instead of laying out every inspector on each key.
  private var pendingBodyRefresh: Task<Void, Never>?
  private var deferNextRowNotification = false
  private var suppressRowNotification = false
  private var suppressSecondaryNotification = false
  private var sourceTitleRefreshScheduled = false
  let titleUpdates: PassthroughSubject<UUID, Never>
  private var storedItems = [Record]() {
    willSet {
      if suppressRowNotification {
        suppressRowNotification = false
      } else {
        pendingBodyRefresh?.cancel()
        pendingBodyRefresh = nil
        if deferNextRowNotification {
          deferNextRowNotification = false
          pendingBodyRefresh = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            self.pendingBodyRefresh = nil
            self.objectWillChange.send()
          }
        } else {
          objectWillChange.send()
        }
      }
    }
    didSet {
      contentRevision = UUID()
      cachedTrash = nil
      snapshotGeneration = loadingGeneration
      invalidateRows()
      itemOffsets = incomingOffsets
      incomingOffsets = nil
      completionCache = nil
      let notifySecondary = !suppressSecondaryNotification
      suppressSecondaryNotification = false
      if let (old, new) = replacement {
        replacement = nil
        recordReplaced(old, with: new)
      } else { recordsChanged() }
      if notifySecondary { secondaryLibrary?.sourceChanged() }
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
    let namedView: String?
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
      id: selected, filter: filter, namedView: namedView, restore: route(),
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
    didSet {
      if let id = selected, id != oldValue {
        recordRecentAccess(id)
      }
    }
  }

  private var recentDefaultsKey: String { "HaruRecentAccess_" + kind.rawValue }
  private var recentAccessIDs: [UUID] {
    get {
      (UserDefaults.standard.stringArray(forKey: recentDefaultsKey) ?? []).compactMap(UUID.init)
    }
    set {
      UserDefaults.standard.set(newValue.prefix(20).map(\.uuidString), forKey: recentDefaultsKey)
    }
  }

  func recordRecentAccess(_ id: UUID) {
    guard let row = item(id), !row.trashed, row.revision > 0 else { return }
    var ids = recentAccessIDs.filter { $0 != id }
    ids.insert(id, at: 0)
    recentAccessIDs = ids
  }

  var recentItems: [Record] {
    var result = [Record]()
    var seen = Set<UUID>()
    for id in recentAccessIDs {
      if let row = item(id), !row.trashed, seen.insert(id).inserted {
        result.append(row)
        if result.count >= 10 { return result }
      }
    }
    if result.count < 8 {
      let fallback = items.filter { !$0.trashed && !seen.contains($0.id) }
        .sorted { $0.modified > $1.modified }
      for row in fallback {
        result.append(row)
        if result.count >= 8 { break }
      }
    }
    return result
  }

  @Published var paletteMode: PaletteMode?

  func openPalette(_ mode: PaletteMode) {
    if paletteMode == mode {
      paletteMode = nil
    } else {
      paletteMode = mode
    }
  }

  struct PaletteSearchHit {
    let id: UUID
    let snippet: String?
  }

  func paletteSearch(_ rawQuery: String, limit: Int = 25) -> [PaletteSearchHit] {
    let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    var criteria = SearchFilter(text: trimmed)
    criteria.pageSize = limit
    criteria.pageOffset = 0
    do {
      let request = try Storage.Request(kind, .filter(filter: JSONEncoder().encode(criteria)))
      let reply = try Storage.perform(request, as: UUID.self)
      let ids = reply.rows ?? []
      let snippets = reply.snippets ?? [:]
      return ids.map { id in
        let text = snippets[id.uuidString]?.text
        return PaletteSearchHit(id: id, snippet: text)
      }
    } catch {
      return []
    }
  }

  func paletteSearchAsync(_ rawQuery: String, limit: Int = 25) async -> [PaletteSearchHit] {
    let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    var criteria = SearchFilter(text: trimmed)
    criteria.pageSize = limit
    criteria.pageOffset = 0
    do {
      let request = try Storage.Request(kind, .filter(filter: JSONEncoder().encode(criteria)))
      let reply = try await searchWorker.run(request)
      try Task.checkCancellation()
      let ids = reply.rows ?? []
      let snippets = reply.snippets ?? [:]
      return ids.map { id in
        let text = snippets[id.uuidString]?.text
        return PaletteSearchHit(id: id, snippet: text)
      }
    } catch {
      return []
    }
  }

  struct SearchMatchVisit: Equatable {
    let record: UUID
    let query: String
    let nonce = UUID()
  }

  @Published var searchMatchVisit: SearchMatchVisit?

  func consumeSearchMatch(for id: UUID) -> String? {
    guard let visit = searchMatchVisit, visit.record == id else { return nil }
    searchMatchVisit = nil
    return visit.query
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
      leavingRoute()
      namedView = target.namedView
      target.restore()
      returningToList = !target.showingDetail
      restoredOffset = target.listOffset
      listOffset = target.listOffset
      searchActive = target.searchActive
      restoredSearch = true
      showingDetail = target.showingDetail
      if !routesOwnCriteria { filter = target.filter }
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
    let id: UUID
    var token: String
    let label: String
    let affectedIDs: Set<UUID>
  }
  private var undoActions = [Action]()
  private var redoActions = [Action]()
  private(set) var actionName: String?
  private(set) var redoName: String?
  var redoing: Bool { redoName != nil }

  var topUndoReceipt: UndoReceipt? {
    if let sourceLibrary { return sourceLibrary.topUndoReceipt }
    guard let last = undoActions.last else { return nil }
    return UndoReceipt(operationID: last.id, affectedIDs: last.affectedIDs, action: last.label)
  }

  func canUndo(_ receipt: UndoReceipt) -> Bool {
    if let sourceLibrary { return sourceLibrary.canUndo(receipt) }
    return !hasDrafts && undoActions.last?.id == receipt.operationID
  }

  @discardableResult
  func undo(receipt: UndoReceipt) -> Bool {
    if let sourceLibrary { return sourceLibrary.undo(receipt: receipt) }
    guard canUndo(receipt) else { return false }
    reverseChange()
    return true
  }

  @discardableResult
  func remember(_ token: String?, action: String, affectedIDs: Set<UUID> = []) -> UndoReceipt? {
    if let sourceLibrary {
      return sourceLibrary.remember(token, action: action, affectedIDs: affectedIDs)
    }
    guard let token else { return nil }
    let id = UUID()
    undoActions.append(Action(id: id, token: token, label: action, affectedIDs: affectedIDs))
    if undoActions.count > 100 { undoActions.removeFirst() }
    redoActions.removeAll()
    if actionName != action { actionName = action }
    if redoName != nil { redoName = nil }
    feedback.invalidateUndo(unlessTopOperationID: id)
    return UndoReceipt(operationID: id, affectedIDs: affectedIDs, action: action)
  }
  private var writingDrop = false
  private var undoAfterDrop = false

  // Keep the optimistic projection out of storedItems. An unrelated edit or
  // CloudKit refresh can then safely win while a revision-checked write runs.
  @discardableResult
  func submitDrop(action: String, affectedIDs: Set<UUID> = [], preview: () -> Void = {},
    write: @escaping @Sendable () throws -> String?,
    finish: @escaping @MainActor (Bool) -> Void = { _ in }) -> Bool {
    let owner = sourceLibrary ?? self
    guard !owner.writingDrop, !hasDrafts, ready else { return false }
    owner.flushDocumentWrites()
    owner.writingDrop = true
    let version = owner.version
    let domain = kind
    let incremental = version != nil && !owner.catalog.records.contains { $0.id.hasPrefix("legacy:") }
    preview()
    Task { @MainActor in
      defer {
        owner.writingDrop = false
        owner.undoAfterDrop = false
      }
      do {
        let (token, changes) = try await DropWriter.shared.perform {
          let token = try write()
          var changes: Storage.Reply<Record>?
          if incremental, let version {
            changes = try? Storage.perform(Storage.Request(domain, .loadChanges(version: Int64(version))), as: Record.self)
          }
          return (token, changes)
        }
        owner.remember(token, action: action, affectedIDs: affectedIDs)
        owner.error = nil
        if let changes, owner.version == version, !owner.hasDrafts, !owner.hasPendingDocumentWrites {
          owner.applyReload(changes)
        } else { owner.reload() }
        finish(true)
        if owner.undoAfterDrop, token != nil {
          owner.writingDrop = false
          owner.reverseChange()
        }
      } catch {
        owner.reload()
        finish(false)
        self.error = error.localizedDescription
      }
    }
    return true
  }

  func reverseChange(redo: Bool = false) {
    if let sourceLibrary { return sourceLibrary.reverseChange(redo: redo) }
    if writingDrop {
      if !redo { undoAfterDrop = true }
      return
    }
    var source = redo ? redoActions : undoActions
    guard let action = source.popLast(), !hasDrafts else { return }
    do {
      let request = try Storage.Request(kind, .reverseSelection(data: action.token, names: source.map(\.token)), now: Date())
      let reply = try Storage.perform(request, as: Record.self)
      guard let token = reply.name, let remaining = reply.names, remaining.count == source.count
      else { throw CocoaError(.fileReadCorruptFile) }
      for i in source.indices { source[i].token = remaining[i] }
      let inverse = Action(id: UUID(), token: token, label: action.label, affectedIDs: action.affectedIDs)
      if redo { redoActions = source; undoActions.append(inverse) }
      else { undoActions = source; redoActions.append(inverse) }
      actionName = undoActions.last?.label
      redoName = redoActions.last?.label
      feedback.invalidateUndo(unlessTopOperationID: undoActions.last?.id)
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
  private var hits: [UUID: Int]? { didSet { invalidateRows() } }
  func ranked(_ rows: [Record]) -> [Record] {
    guard !query.isEmpty, filter.sort == nil, let hits else { return rows }
    return rows.sorted { (hits[$0.id] ?? Int.max) < (hits[$1.id] ?? Int.max) }
  }
  private var excerpts = [UUID: SearchExcerpt]()
  private var searchVersion: Int?
  private var searchOffset = 0
  @Published private(set) var searchLoading = false
  @Published private(set) var hasMoreSearch = false

  func searchPassage(_ id: UUID) -> (String, NSRange)? {
    guard drafts[id] == nil, let hit = excerpts[id],
      let range = Range(NSRange(location: hit.start, length: hit.length), in: hit.text)
    else { return nil }
    return (hit.text, NSRange(range, in: hit.text))
  }

  func excerpt(_ id: UUID) -> Text? {
    guard let (text, match) = searchPassage(id), let range = Range(match, in: text) else { return nil }
    var value = AttributedString(text)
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
      var criteria = filter
      criteria.pageSize = 50
      criteria.pageOffset = searchOffset
      criteria.pageVersion = searchVersion
      let request = try Storage.Request(kind, .filter(filter: JSONEncoder().encode(criteria)))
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
  var filtersLocally: Bool { false }
  func refreshSearch() {
    pendingSearch?.cancel()
    pendingSearch = nil
    if searchLoading { searchLoading = false }
    if hasMoreSearch { hasMoreSearch = false }
    searchVersion = nil
    searchOffset = 0
    excerpts.removeAll()
    hits = nil
    guard !filtersLocally, !query.isEmpty || filter.advanced else { return }
    if typing && !query.isEmpty {
      hits = [:]
      fetchPage(first: true)
      return
    }
    do {
      let request = try Storage.Request(kind, .filter(filter: JSONEncoder().encode(filter)))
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
  @Published var error: String? {
    didSet {
      guard error != oldValue else { return }
      if let message = error, !message.isEmpty {
        if FeedbackPolicy.isNotificationDenialMessage(message) {
          error = nil
          return
        }
        var retryAction: (@MainActor () -> Void)?
        if hasDrafts {
          retryAction = { [weak self] in self?.retry() }
        }
        feedback.post(.rawSystemError(id: "library.error", message, retry: retryAction))
      } else {
        feedback.clearOperation(id: "library.error")
      }
    }
  }
  enum LibraryHealth: Equatable {
    case healthy
    case isolatedItems(count: Int)
    case readOnlyUpgrade
    case restoredCopy
  }

  enum DocumentRecoveryStatus: Equatable {
    case available
    case isolated
    case libraryReadOnly

    var isReadOnly: Bool { self != .available }
  }

  @Published private var recoveryIDs = Set<String>()
  @Published var showingRecoverySheet = false
  @Published var recoveryFocusID: UUID?
  var recoveryCount: Int { recoveryIDs.count }

  var libraryHealth: LibraryHealth {
    if restoredCopy { return .restoredCopy }
    if recoveryOnly { return .readOnlyUpgrade }
    if recoveryCount > 0 { return .isolatedItems(count: recoveryCount) }
    return .healthy
  }

  func recoveryStatus(for id: UUID) -> DocumentRecoveryStatus {
    if recoveryOnly { return .libraryReadOnly }
    if recoveryIDs.contains(id.uuidString) { return .isolated }
    return .available
  }

  func isReadOnly(_ id: UUID) -> Bool {
    recoveryStatus(for: id).isReadOnly
  }

  func openRecovery(focus id: UUID? = nil) {
    recoveryFocusID = id
    showingRecoverySheet = true
  }

  private func canWrite(_ id: UUID) -> Bool {
    if recoveryOnly || recoveryIDs.contains(id.uuidString) {
      error = "This document is read-only. Open Library Recovery to review it."
      return false
    }
    return true
  }
  @Published var recoveryOnly = false
  var restoredCopy: Bool { Storage.restoredCopies[kind] != nil }
  var needsRecovery: Bool { libraryHealth != .healthy }

  func refreshRecovery() {
    version = nil
    reload()
    notify_post(kind.scheme + ".changed")
  }

  @Published var ready = false
  @Published var searchRequest = 0
  /// Ephemeral Find-in-View state (⌘F). Completely independent from `filter` / saved views.
  @Published var viewSearchActive = false
  @Published var viewSearchQuery = "" {
    didSet {
      guard viewSearchQuery != oldValue else { return }
      invalidateRows()
      viewSearchQueryDidChange()
    }
  }
  @Published var viewSearchFocusNonce = 0

  func viewSearchQueryDidChange() {}

  func openViewSearch(initialQuery: String? = nil) {
    if let initialQuery, !initialQuery.isEmpty {
      viewSearchQuery = initialQuery
    }
    viewSearchActive = true
    viewSearchFocusNonce &+= 1
  }

  func closeViewSearch() {
    let wasActive = viewSearchActive || !viewSearchQuery.isEmpty
    viewSearchActive = false
    if !viewSearchQuery.isEmpty {
      viewSearchQuery = ""
    }
    if wasActive {
      invalidateRows()
    }
  }

  func matchesViewSearch(_ row: Record, fields: @autoclosure () -> [String]) -> Bool {
    let q = viewSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty else { return true }
    let opts: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
    if (catalog.label(row.collectionID) as NSString).range(of: q, options: opts).location != NSNotFound {
      return true
    }
    for field in fields() where !field.isEmpty {
      if (field as NSString).range(of: q, options: opts).location != NSNotFound {
        return true
      }
    }
    return false
  }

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
  private var stagedAttachments: [UUID: [String: AttachmentRecord]] = [:]
  private var recentAttachments: [String: AttachmentRecord] = [:]
  func stageFile(_ bytes: Data, for id: UUID) throws -> String {
    if let sourceLibrary { return try sourceLibrary.stageFile(bytes, for: id) }
    let request = try Storage.Request(kind, .fileKey(payload: bytes.base64EncodedString()))
    guard let key = try Storage.perform(request, as: String.self).name else {
      throw CocoaError(.fileReadCorruptFile)
    }
    staged[id, default: [:]][key] = bytes
    return "haru-file:" + key
  }
  func discardStagedMedia(for id: UUID) {
    if let sourceLibrary { sourceLibrary.discardStagedMedia(for: id) }
    else {
      staged[id] = nil
      stagedAttachments[id] = nil
    }
  }
  /// Stage all resources before touching storage. Preserve earlier pending
  /// bytes, including content keys reused by this batch, on any failure.
  func withPendingAttachments(_ files: [(Data, String)], for id: UUID,
    insert: ([AttachmentRecord]) -> Bool) throws -> Bool {
    if let sourceLibrary { return try sourceLibrary.withPendingAttachments(files, for: id, insert: insert) }
    guard !files.isEmpty else { return false }
    let originalBytes = staged[id]
    let originalRecords = stagedAttachments[id]
    var records: [AttachmentRecord] = []
    var committed = false
    defer {
      if !committed {
        staged[id] = originalBytes
        stagedAttachments[id] = originalRecords
        for record in records { recentAttachments[record.id] = nil }
      }
    }
    for (bytes, name) in files {
      records.append(try stagePendingAttachment(bytes, named: name, for: id))
    }
    committed = insert(records)
    return committed
  }

  func stagePendingAttachment(
    _ bytes: Data, named name: String, for id: UUID, displayFraction: Double? = nil,
    duration: Double? = nil, transcript: String? = nil
  ) throws -> AttachmentRecord {
    if let sourceLibrary {
      return try sourceLibrary.stagePendingAttachment(
        bytes, named: name, for: id, displayFraction: displayFraction,
        duration: duration, transcript: transcript)
    }
    guard let current = item(id), !current.trashed else {
      throw CocoaError(.fileWriteUnknown)
    }
    var record = try stageAttachment(
      bytes, named: name, for: id, duration: duration, transcript: transcript)
    if let displayFraction {
      record.displayFraction = min(1, max(0.1, displayFraction))
    }
    stagedAttachments[id, default: [:]][record.id] = record
    recentAttachments[record.id] = record
    return record
  }
  func stagedAttachment(_ attachmentID: String, for id: UUID) -> AttachmentRecord? {
    if let sourceLibrary { return sourceLibrary.stagedAttachment(attachmentID, for: id) }
    return stagedAttachments[id]?[attachmentID] ?? recentAttachments[attachmentID]
  }
  func stageAttachment(
    _ bytes: Data, named name: String, for id: UUID, duration: Double? = nil,
    transcript: String? = nil
  ) throws -> AttachmentRecord {
    guard !bytes.isEmpty, bytes.count <= TextCapture.fileLimit else {
      throw CocoaError(.fileReadTooLarge)
    }
    let raw = try stageFile(bytes, for: id)
    let key = String(raw.dropFirst("haru-file:".count))
    let cleanName = name.isEmpty ? "Attachment" : String(name.prefix(255))
    let ext = (cleanName as NSString).pathExtension.lowercased()
    let uti = UTType(filenameExtension: ext)
    let kind: AttachmentKind
    if ext == "harusealed" {
      kind = .sealed
    } else if uti?.conforms(to: .image) == true {
      kind = .image
    } else if uti?.conforms(to: .pdf) == true {
      kind = .pdf
    } else if uti?.conforms(to: .audio) == true {
      kind = .audio
    } else if uti?.conforms(to: .movie) == true || uti?.conforms(to: .video) == true {
      kind = .video
    } else {
      kind = .file
    }
    var width: Int?
    var height: Int?
    if ext == "svg", let size = ImageTransform.svgSize(bytes) {
      width = Int(min(1_000_000, max(1, size.width.rounded())))
      height = Int(min(1_000_000, max(1, size.height.rounded())))
    } else if kind == .image, let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
    {
      width = props[kCGImagePropertyPixelWidth] as? Int
      height = props[kCGImagePropertyPixelHeight] as? Int
      if (props[kCGImagePropertyOrientation] as? Int ?? 1) >= 5 { swap(&width, &height) }
    }
    return AttachmentRecord(
      id: UUID().uuidString, key: key, name: cleanName, kind: kind,
      uti: uti?.identifier, bytes: bytes.count, width: width, height: height,
      duration: duration, created: Date(),
      transcript: transcript?.isEmpty == true ? nil : transcript
    )
  }
  func addAttachment(
    _ bytes: Data, named name: String, to id: UUID, embedAt caret: Int? = nil,
    duration: Double? = nil, transcript: String? = nil
  ) throws -> AttachmentRecord {
    flushDocumentWrites()
    guard var current = item(id), !current.trashed else {
      throw CocoaError(.fileWriteUnknown)
    }
    let record = try stageAttachment(
      bytes, named: name, for: id, duration: duration, transcript: transcript)
    var map = current.attachments ?? [:]
    map[record.id] = record
    current.attachments = map
    if let caret {
      do { try current.initializeRichBody() } catch { self.error = error.localizedDescription; throw error }
      let ns = current.body as NSString
      let pos = max(0, min(caret, ns.length))
      let prefix = pos > 0 && ns.character(at: pos - 1) != 10 ? "\n" : ""
      let suffix = pos < ns.length && ns.character(at: pos) != 10 ? "\n" : ""
      let insertion = prefix + "\u{fffc}" + suffix
      let delta = insertion.utf16.count
      let embedPos = pos + prefix.utf16.count
      var embeds = (current.embeds ?? []).map {
        DocumentEmbed(offset: $0.offset >= pos ? $0.offset + delta : $0.offset, id: $0.id)
      }
      embeds.append(DocumentEmbed(offset: embedPos, id: record.id))
      embeds.sort { $0.offset < $1.offset }
      current.embeds = embeds
      do { try current.insertMediaText(insertion, at: pos) } catch { self.error = error.localizedDescription; throw error }
    }
    save(current)
    return record
  }
  func embedAttachment(_ attachmentID: String, in id: UUID, at caret: Int? = nil) {
    guard var current = item(id), !current.trashed,
      current.attachments?[attachmentID] != nil
    else { return }
    do { try current.initializeRichBody() } catch { self.error = error.localizedDescription; return }
    let ns = current.body as NSString
    let pos = max(0, min(caret ?? ns.length, ns.length))
    let prefix = pos > 0 && ns.character(at: pos - 1) != 10 ? "\n" : ""
    let suffix = pos < ns.length && ns.character(at: pos) != 10 ? "\n" : ""
    let insertion = prefix + "\u{fffc}" + suffix
    let delta = insertion.utf16.count
    let embedPos = pos + prefix.utf16.count
    var embeds = (current.embeds ?? []).map {
      DocumentEmbed(offset: $0.offset >= pos ? $0.offset + delta : $0.offset, id: $0.id)
    }
    embeds.append(DocumentEmbed(offset: embedPos, id: attachmentID))
    embeds.sort { $0.offset < $1.offset }
    current.embeds = embeds
    do { try current.insertMediaText(insertion, at: pos) } catch { self.error = error.localizedDescription; return }
    save(current)
  }
  func removeEmbeds(for attachmentID: String, in id: UUID) {
    guard var current = item(id), !current.trashed,
      let existing = current.embeds, existing.contains(where: { $0.id == attachmentID })
    else { return }
    do { try current.initializeRichBody() } catch { self.error = error.localizedDescription; return }
    let part = RichDocument(body: current.body, runs: current.richRuns, embeds: []).attributed()
    for embed in (current.embeds ?? []).reversed() where embed.id == attachmentID {
      part.deleteCharacters(in: NSRange(location: embed.offset, length: 1))
    }
    var placements = current.embeds
    removePlacements(attachmentID, body: &current.body, embeds: &placements)
    current.embeds = placements
    do { try current.setSemanticRuns(RichDocument.runs(in: part)) }
    catch { self.error = error.localizedDescription; return }
    save(current)
  }
  private func removePlacements(_ attachmentID: String, body: inout String, embeds: inout [DocumentEmbed]?) {
    guard let existing = embeds, existing.contains(where: { $0.id == attachmentID }) else { return }
    let ns = NSMutableString(string: body)
    var remaining = existing.filter { $0.id != attachmentID }
    for embed in existing.sorted(by: { $0.offset > $1.offset }) where embed.id == attachmentID {
      guard embed.offset >= 0 && embed.offset < ns.length,
        ns.character(at: embed.offset) == 0xFFFC
      else { continue }
      ns.deleteCharacters(in: NSRange(location: embed.offset, length: 1))
      remaining = remaining.map { item in
        return DocumentEmbed(
          offset: item.offset > embed.offset ? item.offset - 1 : item.offset, id: item.id)
      }
    }
    body = ns as String
    embeds = remaining.isEmpty ? nil : remaining
  }
  func deleteAttachment(_ attachmentID: String, from id: UUID) {
    if var task = item(id) as? Todo, !task.trashed,
      task.comments?.contains(where: { $0.attachmentIDs?.contains(attachmentID) == true }) == true {
      task.comments = task.comments?.compactMap { comment in
        var updated = comment
        updated.attachmentIDs?.removeAll { $0 == attachmentID }
        if let runs = updated.runs {
          let part = RichDocument(body: updated.body, runs: runs, embeds: []).attributed()
          for embed in (updated.embeds ?? []).reversed() where embed.id == attachmentID && embed.offset >= 0 && embed.offset < part.length {
            part.deleteCharacters(in: NSRange(location: embed.offset, length: 1))
          }
          updated.runs = RichDocument.runs(in: part)
        }
        removePlacements(attachmentID, body: &updated.body, embeds: &updated.embeds)
        return updated.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && updated.attachmentIDs?.isEmpty == true ? nil : updated
      }
      if let updated = task as? Record { save(updated) }
    }
    removeEmbeds(for: attachmentID, in: id)
    guard var current = item(id), !current.trashed,
      var map = current.attachments, map.removeValue(forKey: attachmentID) != nil
    else { return }
    current.attachments = map.isEmpty ? nil : map
    save(current)
  }
  func renameAttachment(_ attachmentID: String, to name: String, in id: UUID) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, var current = item(id), !current.trashed,
      var map = current.attachments, var record = map[attachmentID]
    else { return }
    record.name = String(trimmed.prefix(255))
    map[attachmentID] = record
    current.attachments = map
    save(current)
  }
  func replaceAttachment(
    _ attachmentID: String, bytes: Data, width: Int?, height: Int?, in id: UUID
  ) throws {
    flushDocumentWrites()
    guard !bytes.isEmpty, bytes.count <= TextCapture.fileLimit,
      var current = item(id), !current.trashed,
      var map = current.attachments, var record = map[attachmentID]
    else { throw CocoaError(.fileWriteUnknown) }
    let raw = try stageFile(bytes, for: id)
    record.key = String(raw.dropFirst("haru-file:".count))
    record.bytes = bytes.count
    record.width = width
    record.height = height
    if record.kind == .image {
      record.uti = UTType.png.identifier
      record.name = (record.name as NSString).deletingPathExtension + ".png"
    }
    map[attachmentID] = record
    current.attachments = map
    save(current)
  }
  @discardableResult
  func updateBodyAndEmbeds(_ body: String, embeds: [DocumentEmbed], for id: UUID, runs: [RichRun]? = nil,
    edit: EditorPositionMap? = nil, typed: SemanticDocumentV3? = nil, nativeBlocks: SemanticBlocks? = nil,
    requireTyped: Bool = false, resizes: [AttachmentResizeChange] = []) -> Bool {
    if let sourceLibrary {
      return sourceLibrary.updateBodyAndEmbeds(body, embeds: embeds, for: id, runs: runs,
        edit: edit, typed: typed, nativeBlocks: nativeBlocks, requireTyped: requireTyped, resizes: resizes)
    }
    guard canWrite(id), var current = item(id), !current.trashed else { return false }
    let fallback = current
    let normalized = embeds.isEmpty ? nil : embeds
    let oldEmbedIDs = Set((current.embeds ?? []).map(\.id))
    let newEmbedIDs = Set(embeds.map(\.id))
    let documentChanged = !Writing.sameText(current.body, body) || current.embeds != normalized || runs != current.richRuns
    current.body = body
    current.embeds = normalized
    if requireTyped && (typed == nil || nativeBlocks == nil) {
      self.error = "Document conversion failed. The edit has no validated V3 payload."
      return false
    }
    if let typed, let nativeBlocks {
      current.richBlocks = nativeBlocks
      current.richVersion = .v3
      current.richDocumentV3 = typed
    } else {
      do { try current.setSemanticRuns(runs ?? [], edit: edit) }
      catch { self.error = "Document conversion failed. " + error.localizedDescription; return false }
    }
    var map = current.attachments ?? [:]
    var attachmentsChanged = false
    // The compatibility writer stores width per attachment record. Refuse
    // ambiguous placements instead of changing the other occurrence too.
    for resize in resizes {
      let key = resize.attachmentID
      guard embeds.filter({ $0.id == key }).count == 1,
        case .object(let occurrence) = resize.occurrence,
        nativeBlocks?.blocks.contains(where: { block in
          block.objects.contains { $0.id == occurrence && $0.attachment == key && $0.kind == .media }
        }) == true,
        var file = map[key], file.id == key, file.key == resize.mediaKey, file.kind.rawValue == resize.kind,
        abs((file.displayFraction ?? 1) - resize.previousFraction) < 0.000001,
        (0.1...1).contains(resize.updatedFraction) else { return false }
      file.displayFraction = resize.updatedFraction
      map[key] = file
      attachmentsChanged = true
    }
    // Merge newly staged attachments (atomic insertion) and restore any attachment
    // brought back by Undo (Cmd+Z) in the same document snapshot.
    for restoredID in newEmbedIDs where map[restoredID] == nil {
      if let stagedRecord = stagedAttachments[id]?.removeValue(forKey: restoredID) {
        map[restoredID] = stagedRecord
        recentAttachments[restoredID] = stagedRecord
        attachmentsChanged = true
      } else if let cached = recentAttachments[restoredID] {
        map[restoredID] = cached
        attachmentsChanged = true
      }
    }
    if stagedAttachments[id]?.isEmpty == true {
      stagedAttachments[id] = nil
    }
    // In inline-first apps (Notes & Journal), deleting an inline embed via
    // Backspace deletes the attachment record too (stashed for Cmd+Z Undo).
    if Record.domain != .tasks {
      for removedID in oldEmbedIDs.subtracting(newEmbedIDs) {
        if let removed = map.removeValue(forKey: removedID) {
          recentAttachments[removedID] = removed
          attachmentsChanged = true
        }
      }
    }
    // Canonically equivalent strings can differ in UTF-16 length and shift later edits.
    // Reordering identical paragraphs can change only their semantic IDs.
    guard documentChanged || attachmentsChanged || current.richBlocks != fallback.richBlocks else { return true }
    if attachmentsChanged {
      current.attachments = map.isEmpty ? nil : map
    }
    if !scheduleDocumentSave(current, fallback: fallback) {
      save(current)
    }
    return true
  }
  private let previewReader = PreviewReader()
  func previewBytes(_ key: String, for id: UUID) async throws -> Data {
    if let sourceLibrary { return try await sourceLibrary.previewBytes(key, for: id) }
    if let bytes = staged[id]?[key] { return bytes }
    return try await previewReader.read(Storage.Request(kind, .file(name: key)))
  }

  func file(_ key: String, for id: UUID) throws -> Data {
    if let sourceLibrary { return try sourceLibrary.file(key, for: id) }
    if let bytes = staged[id]?[key] { return bytes }
    let request = try Storage.Request(kind, .file(name: key))
    guard let bytes = try Storage.perform(request, as: String.self).payload else {
      throw CocoaError(.fileReadCorruptFile)
    }
    return bytes
  }
  private var drafts = [UUID: Record]() { didSet { invalidateRows() } }
  var hasDrafts: Bool { sourceLibrary?.hasDrafts ?? !drafts.isEmpty }

  init() {
    titleUpdates = PassthroughSubject()
    views = ViewPreferencesStore(domain: Record.domain.rawValue)
    feedback = FeedbackCenter()
    _ = MediaStaging.sweep
    reload()
  }

  init(sharing source: Library<Record>, registerPane: Bool = true) {
    titleUpdates = source.titleUpdates
    views = ViewPreferencesStore(domain: Record.domain.rawValue + ".secondary")
    feedback = source.feedback
    sourceLibrary = source
    if registerPane { source.secondaryLibrary = self }
    ready = source.ready
  }
  var hasPendingDocumentWrites: Bool {
    sourceLibrary?.hasPendingDocumentWrites ?? (!activeDocumentJobs.isEmpty || !pendingDocumentJobs.isEmpty)
  }

  func documentWritesDidDrain() {}

  var incrementalVersion: Int? {
    guard sourceLibrary == nil, drafts.isEmpty, !hasPendingDocumentWrites,
      !catalog.records.contains(where: { $0.id.hasPrefix("legacy:") }) else { return nil }
    return version
  }

  func reload() {
    if let sourceLibrary { return sourceLibrary.reload() }
    // Drain coalesced edits as well as the in-flight write before reading.
    // Take a snapshot because draining removes writers from the table.
    for case let writer as Library<Record> in documentWriters.allObjects {
      writer.flushDocumentWrites()
    }
    do {
      let operation: HaruOperation
      if let version = incrementalVersion { operation = .loadChanges(version: Int64(version)) }
      else { operation = .load(version: version.map(Int64.init)) }
      let request = try Storage.Request(kind, operation)
      let result = try Storage.perform(request, as: Record.self)
      applyReload(result)
    } catch { self.error = error.localizedDescription }
  }

  func applyReload(_ result: Storage.Reply<Record>, prepared: IndexedRows? = nil) {
    if let ids = result.recoveryIDs {
      let blocked = Set(ids.map { $0.uppercased() })
      if blocked != recoveryIDs { recoveryIDs = blocked }
    }
    if let readOnly = result.recoveryOnly, readOnly != recoveryOnly { recoveryOnly = readOnly }
    if var rows = result.rows {
      // Keep the original recurring tasks for full backups, outside task projections.
      if kind == .tasks {
        if result.changed != true { trackedSources.removeAll() }
        for row in rows {
          if (row as? Todo)?.habitOwner != nil { trackedSources[row.id] = row }
          else { trackedSources[row.id] = nil }
        }
        if !trackedSources.isEmpty { rows.removeAll { trackedSources[$0.id] != nil } }
      }
      version = result.version
      loadingGeneration = drafts.isEmpty ? version : nil
      defer { loadingGeneration = nil }
      if result.changed == true {
        let updated: IndexedRows
        if let prepared, trackedSources.isEmpty {
          updated = prepared
        } else {
          // Removing newly tracked habit sources can shift positions.
          let base = trackedSources.isEmpty ? items : items.filter { trackedSources[$0.id] == nil }
          let positions = (trackedSources.isEmpty ? itemOffsets : nil)
            ?? Dictionary(uniqueKeysWithValues: base.indices.lazy.map { (base[$0].id, $0) })
          var snapshot = IndexedRows(rows: base, positions: positions)
          snapshot.merge(rows)
          updated = snapshot
        }
        itemOffsets = nil
        refreshSearch()
        incomingOffsets = updated.positions
        items = updated.rows
      } else {
        catalog = Catalog(
          records: result.groups ?? [],
          paths: result.paths ?? [:],
          listTree: result.listTree)
        refreshSearch()
        items = rows.filter { drafts[$0.id] == nil } + Array(drafts.values)
      }
    }
    // An unchanged refresh on appearance must not invalidate every observer.
    if !ready { ready = true }
    if !needsRecovery { enforceTrashRetentionPolicy() }
  }
  @Published var blankPage: Record?
  func item(_ id: UUID?) -> Record? {
    guard let id else { return nil }
    let owner = sourceLibrary ?? self
    if let offsets = owner.itemOffsets {
      return offsets[id].map { owner.storedItems[$0] } ?? (blankPage?.id == id ? blankPage : nil)
    }
    return items.first { $0.id == id } ?? (blankPage?.id == id ? blankPage : nil)
  }
  func save(_ row: Record) {
    if let sourceLibrary { return sourceLibrary.save(row) }
    guard ready, canWrite(row.id) else { return }
    flushDocumentWrites()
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
    let prepared: (next: Record, media: [String: Data]?, properties: Bool, updateLinks: Bool)
    do { prepared = try prepareSave(row, at: index) }
    catch { self.error = "Document conversion failed. " + error.localizedDescription; return }
    var next = prepared.next
    do {
      let token: String?
      if let index, drafts[row.id] == nil, let prior = items[index] as? Note,
        let note = row as? Note, let edit = Storage.BoardEdit.between(prior, note)
      {
        token = try Storage.editBoard(row.id, revision: row.revision, edit: edit,
          modified: next.modified, media: prepared.media, updateLinks: prepared.updateLinks)
      } else {
        token = try Storage.write(
          next, in: kind, media: prepared.media, properties: prepared.properties,
          updateLinks: prepared.updateLinks
        ) { next = $0 }
      }
      if row.revision == 0 && !next.trashed && kind != .tasks {
        HabitActivitySource.shared?.record(kind)
      }
      remember(token, action: "edit details")
      staged[row.id] = nil
      stagedAttachments[row.id] = nil
      drafts[next.id] = nil
      documentWriteBases.removeValue(forKey: next.id)
      if lastWriteFailure?.recordID == next.id { lastWriteFailure = nil }
      if drafts.isEmpty, error != nil { error = nil }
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

  /// Persist a title edit and notify title-scoped observers. The surrounding
  /// detail view updates its breadcrumb in place instead of invalidating its
  /// whole SwiftUI tree; split-pane/secondary views refresh on the next frame.
  func prepareTitleEditing() {}
  func saveTitle(_ row: Record, notifySecondary: Bool = true) {
    if let sourceLibrary {
      sourceLibrary.saveTitle(row, notifySecondary: false)
      sourceLibrary.scheduleSourceTitleRefresh()
      return
    }
    guard ready, canWrite(row.id) else { return }
    flushDocumentWrites()
    let index = items.firstIndex { $0.id == row.id }
    if let index, items[index].revision != row.revision {
      error = "Item changed. Please try again."
      return
    }
    let prepared: (next: Record, media: [String: Data]?, properties: Bool, updateLinks: Bool)
    do { prepared = try prepareSave(row, at: index) }
    catch { self.error = "Document conversion failed. " + error.localizedDescription; return }
    var next = prepared.next
    do {
      let token: String?
      if let index, drafts[row.id] == nil, let prior = items[index] as? Note,
        let note = row as? Note, let edit = Storage.BoardEdit.between(prior, note)
      {
        token = try Storage.editBoard(row.id, revision: row.revision, edit: edit,
          modified: next.modified, media: prepared.media, updateLinks: prepared.updateLinks)
      } else {
        token = try Storage.write(
          next, in: kind, media: prepared.media, properties: prepared.properties,
          updateLinks: prepared.updateLinks
        ) { next = $0 }
      }
      if row.revision == 0 && !next.trashed && kind != .tasks {
        HabitActivitySource.shared?.record(kind)
      }
      remember(token, action: "edit details")
      staged[row.id] = nil
      stagedAttachments[row.id] = nil
      drafts[next.id] = nil
      documentWriteBases.removeValue(forKey: next.id)
      if lastWriteFailure?.recordID == next.id { lastWriteFailure = nil }
      if drafts.isEmpty, error != nil { error = nil }
    } catch {
      next.revision = row.revision
      drafts[next.id] = next
      self.error = "Unsaved changes. " + error.localizedDescription
    }
    refreshSearch()
    if blankPage?.id == next.id { blankPage = nil }
    suppressRowNotification = true
    suppressSecondaryNotification = true
    if let index {
      replacement = (items[index], next)
      items[index] = next
    } else {
      items.append(next)
    }
    titleUpdates.send(next.id)
    if notifySecondary, let secondaryLibrary { secondaryLibrary.scheduleSourceTitleRefresh() }
  }

  /// Refresh a pane whose list is visible alongside the edited detail, after
  /// the commit frame has passed. The editing detail does not need a full
  /// SwiftUI invalidation because its field and breadcrumb already show the title.
  private func scheduleSourceTitleRefresh() {
    guard !sourceTitleRefreshScheduled else { return }
    sourceTitleRefreshScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { [weak self] in
      guard let self else { return }
      self.sourceTitleRefreshScheduled = false
      self.invalidateRows()
      self.completionCache = nil
      self.refreshSearch()
      self.recordsChanged()
      self.objectWillChange.send()
    }
  }

  // MARK: - Ordered document write-behind

  struct DocumentWriteFailure: Equatable {
    let recordID: UUID
    let attemptedRevision: Int
    let durableRevision: Int
    let underlyingError: String
    let bodyLength: Int
    let runCount: Int
    let embedCount: Int
    let attachmentCount: Int
  }

  @Published private(set) var lastWriteFailure: DocumentWriteFailure?

  func durableRevision(for id: UUID) -> Int {
    if let sourceLibrary { return sourceLibrary.durableRevision(for: id) }
    if let base = documentWriteBases[id] { return base.revision }
    if let failure = lastWriteFailure, failure.recordID == id {
      return failure.durableRevision
    }
    return item(id)?.revision ?? 0
  }
  #if HARU_BENCH
    var injectNextDocumentWriteFailure: String?
  #endif

  private let documentWriteQueue = DispatchQueue(
    label: "haru.document-write", qos: .userInitiated)
  private let documentOutcomes = LibraryDocumentOutcomes<Record>()
  private var activeDocumentJobs: [UUID: Int] = [:]
  private var activeDocumentRows: [UUID: Record] = [:]
  private var pendingDocumentJobs: [UUID: LibraryDocumentJob<Record>] = [:]
  private var documentWriteBases: [UUID: Record] = [:]

  private func prepareSave(
    _ row: Record, at index: Int?
  ) throws -> (next: Record, media: [String: Data]?, properties: Bool, updateLinks: Bool) {
    var next = row
    try next.initializeRichBody()
    next.modified = Date()
    next.revision += 1
    let boardAssets = Set((next as? Note)?.board?.values.flatMap(\.assets) ?? [])
    let attachmentAssets = Set(next.attachments?.values.map(\.key) ?? [])
    let media = staged[row.id]?.filter {
      attachmentAssets.contains($0.key) || boardAssets.contains($0.key)
        || next.richRuns?.map(\.value).contains("haru-file:" + $0.key) == true
        || next.body.contains("](haru-file:" + $0.key + ")")
    }
    let properties =
      row.revision > 0
      && index.map {
        Writing.sameText(items[$0].body, next.body) && items[$0].embeds == next.embeds
          && items[$0].richRuns == next.richRuns
      } == true
    // A pasted or removed deep link also changes the shared identity index.
    // Ordinary prose edits still avoid a second SQLite writer.
    let updateLinks = drafts[row.id] != nil || index.map { i in
      let prior = items[i]
      return prior.links != row.links || prior.trashed != row.trashed
        || prior.richRuns?.filter { ["url", "wiki", "image"].contains($0.kind) }
          != row.richRuns?.filter { ["url", "wiki", "image"].contains($0.kind) }
        || (!properties && (prior.body.contains("haru-") || row.body.contains("haru-")))
        || (prior as? Note)?.properties != (row as? Note)?.properties
        || Set((prior as? Note)?.board?.values.compactMap(\.note) ?? [])
          != Set((row as? Note)?.board?.values.compactMap(\.note) ?? [])
    } != false
    return (next, media, properties, updateLinks)
  }

  @discardableResult
  private func scheduleDocumentSave(_ row: Record, fallback: Record) -> Bool {
    guard sourceLibrary == nil, ready else { return false }
    if blankPage?.id == row.id, row.revision == 0, row.body.isEmpty,
      (row as? Note)?.title.isEmpty != false {
      return false
    }
    guard let index = itemOffsets?[row.id] ?? items.firstIndex(where: { $0.id == row.id }),
      items[index].revision == row.revision
    else { return false }
    var next = row
    do { try next.initializeRichBody() }
    catch { self.error = "Document conversion failed. " + error.localizedDescription; return false }
    next.modified = Date()
    // Storage requires consecutive revisions. Coalesced edits all share the
    // next durable revision after the in-flight write instead of skipping
    // revisions with each keystroke.
    if let active = activeDocumentJobs[row.id] {
      next.revision = active + 1
    } else if let pending = pendingDocumentJobs[row.id] {
      next.revision = pending.revision
    } else {
      next.revision = row.revision + 1
    }
    let uiPrior = items[index]
    // Compare against what will actually be in storage before this write:
    // the active job's row, or the pending job's predecessor. The latest
    // optimistic item may include edits that have not been persisted yet.
    let comparisonPrior: Record
    if let activeRow = activeDocumentRows[row.id] {
      comparisonPrior = activeRow
    } else if let pending = pendingDocumentJobs[row.id] {
      comparisonPrior = pending.prior ?? uiPrior
    } else if let base = documentWriteBases[row.id] {
      comparisonPrior = base
    } else {
      comparisonPrior = uiPrior
    }
    let job = LibraryDocumentJob(
      id: next.id,
      revision: next.revision,
      row: next,
      prior: comparisonPrior,
      stagedMedia: staged[row.id],
      hasDraft: drafts[row.id] != nil,
      recordsActivity: row.revision == 0 && !next.trashed && kind != .tasks)
    if documentWriteBases[row.id] == nil { documentWriteBases[row.id] = fallback }
    // A same-ID in-place document edit preserves every row position.
    incomingOffsets = itemOffsets
    replacement = (uiPrior, next)
    #if os(macOS)
    // Typing above media shifts every following UTF-16 offset. Persist those
    // positions and style-only edits on the normal write queue. Only the
    // surrounding UI refresh waits until the burst ends.
    deferNextRowNotification = kind == .tasks && selected == row.id && secondaryLibrary == nil
      && query.isEmpty && !filter.advanced && uiPrior.revision > 0
      && (uiPrior.embeds ?? []).elementsEqual(next.embeds ?? [], by: { $0.id == $1.id })
      && uiPrior.attachments == next.attachments
    #endif
    items[index] = next
    HaruEditorTrace.count("library.documentWrites.scheduled")
    if activeDocumentJobs[row.id] != nil || pendingDocumentJobs[row.id] != nil {
      // Keep the latest snapshot for a record; the in-flight write completes
      // in order and then persists this newest state.
      pendingDocumentJobs[row.id] = job
    } else {
      enqueueDocumentJob(job)
    }
    return true
  }

  private func enqueueDocumentJob(_ job: LibraryDocumentJob<Record>) {
    if activeDocumentJobs.isEmpty { documentWriters.add(self) }
    activeDocumentJobs[job.id] = job.revision
    activeDocumentRows[job.id] = job.row
    let outcomes = documentOutcomes
    let domain = Record.domain
    #if HARU_BENCH
      let injectedFailure = injectNextDocumentWriteFailure
      injectNextDocumentWriteFailure = nil
    #else
      let injectedFailure: String? = nil
    #endif
    HaruEditorTrace.count("library.documentWrites.background")
    documentWriteQueue.async { [weak self] in
      if let injectedFailure {
        outcomes.append(.failure(job: job, message: injectedFailure))
        DispatchQueue.main.async { [weak self] in self?.drainDocumentOutcomes() }
        return
      }
      // All document comparisons, media collection, JSON encoding and SQLite
      // work happen off the main actor on immutable snapshots.
      let next = job.row
      let boardAssets = Set((next as? Note)?.board?.values.flatMap(\.assets) ?? [])
      let attachmentAssets = Set(next.attachments?.values.map(\.key) ?? [])
      let media = job.stagedMedia?.filter {
        attachmentAssets.contains($0.key) || boardAssets.contains($0.key)
          || next.richRuns?.map(\.value).contains("haru-file:" + $0.key) == true
          || next.body.contains("](haru-file:" + $0.key + ")")
      }
      let properties =
        job.revision > 1
        && job.prior.map {
          Writing.sameText($0.body, next.body) && $0.embeds == next.embeds && $0.richRuns == next.richRuns
        } == true
      let updateLinks = job.hasDraft || job.prior.map { prior in
        return prior.links != next.links || prior.trashed != next.trashed
          || prior.richRuns?.filter { ["url", "wiki", "image"].contains($0.kind) }
            != next.richRuns?.filter { ["url", "wiki", "image"].contains($0.kind) }
          || (!properties && (prior.body.contains("haru-") || next.body.contains("haru-")))
          || (prior as? Note)?.properties != (next as? Note)?.properties
          || Set((prior as? Note)?.board?.values.compactMap(\.note) ?? [])
            != Set((next as? Note)?.board?.values.compactMap(\.note) ?? [])
      } != false
      var saved: Record?
      do {
        let token = try Storage.write(
          next, in: domain, media: media, properties: properties,
          updateLinks: updateLinks
        ) { saved = $0 }
        outcomes.append(.success(job: job, token: token, saved: saved))
      } catch {
        outcomes.append(.failure(job: job, message: error.localizedDescription))
      }
      DispatchQueue.main.async { [weak self] in self?.drainDocumentOutcomes() }
    }
  }

  private func drainDocumentOutcomes() {
    let outcomes = documentOutcomes.drain()
    guard !outcomes.isEmpty else { return }
    for outcome in outcomes {
      switch outcome {
      case .success(let job, let token, let saved):
        HaruEditorTrace.count("library.documentWrites.success")
        activeDocumentJobs.removeValue(forKey: job.id)
        let next = pendingDocumentJobs.removeValue(forKey: job.id)
        if let next {
          activeDocumentRows[job.id] = next.row
        } else {
          activeDocumentRows.removeValue(forKey: job.id)
        }
        if let next { enqueueDocumentJob(next) }
        remember(token, action: "edit details")
        if job.recordsActivity, kind != .tasks {
          HabitActivitySource.shared?.record(kind)
        }
        let updated = saved ?? job.row
        if let index = items.firstIndex(where: { $0.id == job.id }),
          items[index].revision == job.revision
        {
          if items[index] != updated {
            replacement = (items[index], updated)
            items[index] = updated
          }
          if next == nil, pendingDocumentJobs[job.id] == nil {
            if let keys = job.stagedMedia?.keys {
              for key in keys { staged[job.id]?.removeValue(forKey: key) }
              if staged[job.id]?.isEmpty == true { staged[job.id] = nil }
            }
            drafts[job.id] = nil
            if lastWriteFailure?.recordID == job.id { lastWriteFailure = nil }
            if drafts.isEmpty && error != nil { error = nil }
            if blankPage?.id == job.id { blankPage = nil }
            if let prior = job.row as? Todo, let row = updated as? Todo,
              prior.completed == nil, row.completed != nil
            {
              reload()
            }
          }
        }
        if next == nil, pendingDocumentJobs[job.id] == nil,
          activeDocumentJobs[job.id] == nil
        {
          documentWriteBases.removeValue(forKey: job.id)
        } else {
          documentWriteBases[job.id] = updated
        }
        refreshSearch()
      case .failure(let job, let message):
        HaruEditorTrace.count("library.documentWrites.failure")
        activeDocumentJobs.removeValue(forKey: job.id)
        activeDocumentRows.removeValue(forKey: job.id)
        let queued = pendingDocumentJobs.removeValue(forKey: job.id)
        let failed = queued ?? job
        let base = documentWriteBases[job.id]
        let durableRevision = base?.revision ?? max(0, job.revision - 1)
        var liveDraft = failed.row
        liveDraft.revision = durableRevision
        if let index = items.firstIndex(where: { $0.id == job.id }),
          items[index].revision >= job.revision
        {
          // Never roll back the live editor to `base`. Preserve live content
          // while aligning its revision to the last durable revision so retry
          // or subsequent edits persist cleanly against SQLite.
          var preserved = items[index]
          preserved.revision = durableRevision
          replacement = (items[index], preserved)
          items[index] = preserved
          liveDraft = preserved
        }
        editorDocuments.object(forKey: job.id as NSUUID)?.realignSource(preserving: liveDraft, failed: job.revision)
        drafts[job.id] = liveDraft
        let failure = DocumentWriteFailure(
          recordID: job.id,
          attemptedRevision: job.revision,
          durableRevision: durableRevision,
          underlyingError: message,
          bodyLength: liveDraft.body.utf16.count,
          runCount: liveDraft.richRuns?.count ?? 0,
          embedCount: liveDraft.embeds?.count ?? 0,
          attachmentCount: liveDraft.attachments?.count ?? 0
        )
        lastWriteFailure = failure
        NSLog(
          "[HaruDocumentWriteFailure] id=%@ attemptedRev=%d durableRev=%d bodyLen=%d runs=%d embeds=%d attachments=%d error=%@",
          job.id.uuidString, job.revision, durableRevision,
          failure.bodyLength, failure.runCount, failure.embedCount,
          failure.attachmentCount, message
        )
        self.error = "Unsaved changes. " + message
        refreshSearch()
      }
    }
    if !hasPendingDocumentWrites {
      documentWriters.remove(self)
      documentWritesDidDrain()
    }
  }

  func flushDocumentWrites() {
    guard !activeDocumentJobs.isEmpty || !pendingDocumentJobs.isEmpty else { return }
    while true {
      documentWriteQueue.sync {}
      drainDocumentOutcomes()
      if activeDocumentJobs.isEmpty, !pendingDocumentJobs.isEmpty,
        let (id, job) = pendingDocumentJobs.first
      {
        pendingDocumentJobs.removeValue(forKey: id)
        enqueueDocumentJob(job)
      }
      if activeDocumentJobs.isEmpty, pendingDocumentJobs.isEmpty { break }
    }
  }

  func retry() { for row in Array(drafts.values) { save(row) } }
  func binding<T>(_ row: Record, _ key: WritableKeyPath<Record, T>) -> Binding<T> {
    Binding(
      get: { (self.item(row.id) ?? row)[keyPath: key] },
      set: { value in
        guard var current = self.item(row.id) else { return }
        if key == \Record.body, let body = value as? String {
          guard let change = Writing.commandChange(from: current.body, to: body) else { return }
          let map = EditorPositionMap(removed: change.range, insertedLength: change.replacement.utf16.count)
          // This binding carries plain text only. Object edits must supply their
          // identities through the attributed editor publication.
          guard !change.replacement.contains("\u{fffc}"),
            !(current.body as NSString).substring(with: change.range).contains("\u{fffc}"),
            let runs = RichDocument.spliceRuns(current.richRuns ?? [], replacing: change.range,
              newLength: map.insertedLength, with: []) else {
            self.error = "This change requires the rich editor."
            return
          }
          current.embeds = current.embeds?.map {
            DocumentEmbed(offset: map.map($0.offset, followInsertion: true), id: $0.id)
          }
          current.body = body
          do { try current.setSemanticRuns(runs, edit: map) }
          catch { self.error = error.localizedDescription; return }
        } else {
          current[keyPath: key] = value
        }
        self.save(current)
      })
  }
  func archiveData(only subset: [Record]? = nil) throws -> Data {
    let items = subset ?? (self.items + Array((sourceLibrary ?? self).trackedSources.values))
    var groups = catalog.records
    if subset != nil {
      guard !hasDrafts && !items.isEmpty else { throw CocoaError(.fileWriteUnknown) }
      let selection = try Storage.Request(kind, .exportGroups(names: items.map(\.id.uuidString)))
      groups = try Storage.perform(selection, as: Record.self).groups ?? []
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .secondsSince1970
    var bodies = (items.map(\.body) + groups.map(\.body)).filter {
      $0.contains("haru-file:")
    }
    for group in groups {
      for file in (group.attachments ?? [:]).values { bodies.append("](haru-file:" + file.key + ")") }
    }
    for item in items {
      if let map = item.attachments {
        for att in map.values {
          bodies.append("](haru-file:" + att.key + ")")
        }
      }
    }
    for case let note as Note in items {
      for key in note.board?.values.flatMap(\.assets) ?? [] {
        bodies.append("](haru-file:" + key + ")")
      }
    }
    let request = try Storage.Request(kind, .exportFiles(bodies: bodies))
    let media = try Storage.perform(request, as: String.self).media
    return try encoder.encode(
      LibraryArchive(domain: kind, format: 1, groups: groups, items: items, media: media))
  }
  func importArchive(_ data: Data, asRecoveryCopy: Bool = false) throws {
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
    let copyID = asRecoveryCopy ? UUID() : nil
    let request = try Storage.Request(kind, .importArchive(data: String(decoding: JSONEncoder().encode(archive), as: UTF8.self)), restoring: copyID)
    _ = try Storage.perform(request, as: Record.self)
    if let copyID {
      let check = try Storage.Request(kind, .load(version: nil), restoring: copyID)
      let result = try Storage.perform(check, as: Record.self)
      guard result.rows?.count == archive.items.count, result.recoveryOnly != true else {
        throw CocoaError(.fileReadCorruptFile)
      }
      UserDefaults.standard.set(copyID.uuidString, forKey: Storage.restoredKey(kind))
      return
    }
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
    guard let id = kind.entityID(url)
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
      if !previews.isEmpty { previews = [] }
    }
    guard
      installed
        || FileManager.default.fileExists(atPath: (try? Storage.Request(.tasks, .load(version: nil)).path) ?? "")
    else { return }
    do {
      let result = try TaskAccess.previews(
        for: row.ref, day: dailyContext ? (row as? Entry)?.date : nil,
        version: force ? nil : previewVersion)
      if let rows = result.rows {
        if previews != rows { previews = rows }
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
