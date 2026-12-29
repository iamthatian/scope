import SwiftUI

enum Scope { case all, trash }

enum JournalViewMode: String, CaseIterable, Identifiable {
  case timeline = "Timeline"
  case calendar = "Calendar"
  case media = "Media"
  case maps = "Maps"

  var id: String { rawValue }
  var icon: String {
    switch self {
    case .timeline: "list.bullet.rectangle"
    case .calendar: "calendar"
    case .media: "photo.on.rectangle"
    case .maps: "map"
    }
  }
}

@MainActor final class Diary: Library<Entry> {
  @Published var scope = Scope.all { didSet { if scope != oldValue { invalidateRows() } } }
  @Published var viewMode: JournalViewMode = .timeline
  var viewKey: String {
    if scope == .trash { return "trash" }
    return namedView ?? journalID.map { "journal." + $0 } ?? "all"
  }
  var calendarPositions: [String: (focus: Date, day: Date, period: String)] = [:]

  private func restoreMode() {
    let raw: String = views.read(viewKey) ?? views.read("default.journal") ?? "Timeline"
    viewMode = scope == .trash ? .timeline : JournalViewMode(rawValue: raw) ?? .timeline
  }

  func chooseMode(_ mode: JournalViewMode) {
    checkpoint()
    showingDetail = false
    scope = .all
    history = true
    viewMode = mode
    views.write(mode.rawValue, to: viewKey)
  }

  func useViewAsDefault() { views.write(viewMode.rawValue, to: "default.journal") }
  func resetView() {
    views.reset(viewKey)
    restoreMode()
  }

  @Published var day = Date() {
    didSet {
      // Selecting an entry in history does not change the timeline's scope.
      if !history && day != oldValue { invalidateRows() }
    }
  }
  @Published var journalID: String? { willSet { if journalID != newValue { checkpoint() } } didSet { invalidateRows() } }
  @Published var reviewTarget: UUID?
  @Published var history = false { willSet { if history != newValue { checkpoint() } } didSet { if history != oldValue { invalidateRows() } } }

  override init() {
    super.init()
    restoreMode()
    selected = visible.first?.id
  }

  var displayedDay: Date {
    history && scope != .trash ? item(selected)?.date ?? day : day
  }

  private func draft(on date: Date) {
    let page = Entry(date: date, collectionID: journalID, tagIDs: tagFilter.map { [$0] })
    blankPage = page
    selected = page.id
    focusBody = page.id
  }

  func resumeDay() {
    guard ready, !history, scope == .all, query.isEmpty else { return }
    if let entry = visible.first {
      selected = entry.id
    } else {
      draft(on: day)
    }
    focusBody = selected
  }

  typealias Month = (key: Date, title: String, entries: [Entry])
  // Membership is independent of timeline selection, date, and search filters.
  private var counts: (total: Int, byJournal: [String: Int])?
  var journalCounts: (total: Int, byJournal: [String: Int]) {
    if let counts { return counts }
    var total = 0
    var byJournal: [String: Int] = [:]
    for entry in items where !entry.trashed {
      total += 1
      if let id = entry.collectionID { byJournal[id, default: 0] += 1 }
    }
    counts = (total, byJournal)
    return (total, byJournal)
  }

  private var chronological: [Entry]?
  override func recordsChanged() {
    counts = nil
    chronological = nil
  }

  private var visibleCache: (calendar: Calendar, rows: [Entry])?
  private var scopedCache: [Entry]?
  private var monthCache: (calendar: Calendar, locale: Locale, months: [Month])?
  var mediaCache: [JournalMediaItem]?

  override func invalidateRows() {
    visibleCache = nil
    scopedCache = nil
    monthCache = nil
    mediaCache = nil
  }

  var visible: [Entry] {
    let calendar = Calendar.current
    if let visibleCache, visibleCache.calendar == calendar { return visibleCache.rows }
    let base = history && scope != .trash ? scopedEntries
      : filteredEntries(trash: scope == .trash, on: scope == .trash ? nil : day)
    let rows = ranked(base)
    visibleCache = (calendar, rows)
    return rows
  }

  var timelineMonths: [Month] {
    let calendar = Calendar.current
    let locale = Locale.current
    if let monthCache, monthCache.calendar == calendar, monthCache.locale == locale {
      return monthCache.months
    }
    var month: DateInterval?
    let grouped = Dictionary(grouping: visible) { entry in
      if let month, entry.date >= month.start && entry.date < month.end { return month.start }
      month = calendar.dateInterval(of: .month, for: entry.date)
      return month?.start ?? entry.date
    }
    let months = grouped.keys.sorted(by: >).map { date -> Month in
      // Search ranking can change chronological order inside a month.
      var entries = grouped[date] ?? []
      if !query.isEmpty {
        entries.sort { $0.date == $1.date ? $0.modified > $1.modified : $0.date > $1.date }
      }
      return (date, date.formatted(.dateTime.month(.wide).year()), entries)
    }
    monthCache = (calendar, locale, months)
    return months
  }

  /// All non-trashed entries scoped to the currently selected journal (or all journals).
  var scopedEntries: [Entry] {
    if let scopedCache { return scopedCache }
    let rows = filteredEntries(trash: false, on: nil)
    scopedCache = rows
    return rows
  }

  private func filteredEntries(trash: Bool, on date: Date?) -> [Entry] {
    let tag = filter.descendants == true ? nil : filter.tag
    let checkText = filter.advanced || !query.isEmpty
    let hasViewSearch = !viewSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let journal = journalID
    let interval = date.flatMap { Calendar.current.dateInterval(of: .day, for: $0) }
    let all = !trash && date == nil && journal == nil && tag == nil && !checkText && !hasViewSearch
    if all, let chronological { return chronological }
    let rows = items.filter { row in
      row.trashed == trash && (journal == nil || journal == row.collectionID)
        && (interval.map { row.date >= $0.start && row.date < $0.end } ?? true)
        && (tag.map { row.tagIDs?.contains($0) == true } ?? true)
        && (!checkText || matchesText(row, fields: [row.trimmedTitle, row.name, row.body]))
        && (!hasViewSearch || matchesViewSearch(row, fields: [row.trimmedTitle, row.name, row.body]))
    }.sorted { a, b in a.date == b.date ? a.modified > b.modified : a.date > b.date }
    if all { chronological = rows }
    return rows
  }

  override func route() -> () -> Void {
    { [weak self, scope, day, history, journalID, viewMode] in
      self?.scope = scope
      self?.day = day
      self?.history = history
      self?.journalID = journalID
      self?.viewMode = viewMode
    }
  }

  func browse(_ filter: Scope = .all) {
    closeViewSearch()
    checkpoint()
    rememberPlace(viewKey)
    showingDetail = false
    endSelection()
    scope = filter
    namedView = nil
    self.filter = SearchFilter()
    restoreMode()
    restorePlace(viewKey, rows: visible, selectFirst: true)
    if selected == nil && !history && scope == .all { resumeDay() }
  }

  override func clearViewFilters() {
    if namedView != nil { selectJournal(nil) }
    else { filter = SearchFilter() }
  }

  override func openNamedView(_ key: String, criteria: SearchFilter) {
    selectJournal(nil, named: key, criteria: criteria)
  }

  func selectJournal(_ id: String?, named: String? = nil, criteria: SearchFilter = SearchFilter()) {
    checkpoint()
    rememberPlace(viewKey)
    showingDetail = false
    endSelection()
    scope = .all
    history = true
    journalID = id
    namedView = named
    filter = criteria
    restoreMode()
    restorePlace(viewKey, rows: visible, selectFirst: true)
  }

  func jump(_ date: Date) {
    checkpoint()
    day = date
    history = false
    browse()
  }

  func selectEntry(_ entry: Entry) {
    checkpoint()
    scope = entry.trashed ? .trash : .all
    history = true
    if journalID != nil && journalID != entry.collectionID {
      journalID = entry.collectionID
      namedView = nil
      restoreMode()
    }
    day = entry.date
    selected = entry.id
    reviewTarget = entry.id
  }

  func openEntry(_ entry: Entry) {
    selectEntry(entry)
  }

  func receive(_ url: URL) {
    if url.absoluteString == "haru-journal://reflect/project" {
      guard ready, !hasDrafts, blankPage?.body.isEmpty != false else { return }
      create(today: true)
      blankPage?.body = "What did I finish?\n\nWhat surprised me?\n\nWhat would I change next time?\n\n"
      return
    }
    guard let row = resolve(url) else { return }
    checkpoint()
    endSelection()
    journalID = nil
    namedView = nil
    filter = SearchFilter()
    history = true
    day = row.date
    scope = row.trashed ? .trash : .all
    restoreMode()
    selected = row.id
    reviewTarget = row.id
  }

  func refresh() { refreshTasks() }

  func create(today: Bool = false) {
    let target = today ? Date() : displayedDay
    checkpoint()
    endSelection()
    history = true
    scope = .all
    day = target
    filter = SearchFilter(tag: tagFilter)
    draft(on: target)
  }

  func create(on date: Date) {
    checkpoint()
    endSelection()
    history = true
    scope = .all
    day = date
    filter = SearchFilter(tag: tagFilter)
    draft(on: date)
  }

  func trash(_ row: Entry) {
    guard organize([row], row.trashed ? "restore" : "trash") else { return }
    selected = visible.first?.id
  }

  /// Copies entry text only, explicitly excluding private metadata (location, mood, weather, links, IDs).
  func copyEntries(_ rows: [Entry], privateCopy: Bool = false) {
    guard !rows.isEmpty else { return }
    let entries = rows.map { row in
      HaruTransferJournalEntry(
        localId: row.id.uuidString,
        title: row.trimmedTitle,
        body: row.body
      )
    }
    let fragment = HaruClipboardFragment(
      kind: "journal-selection",
      sourceApp: "journal",
      journalEntries: entries
    )
    let markdown = rows.map { row in
      if row.trimmedTitle.isEmpty { return row.body }
      if row.body.isEmpty { return "# \(row.trimmedTitle)" }
      return "# \(row.trimmedTitle)\n\n\(row.body)"
    }.joined(separator: "\n\n---\n\n")
    HaruClipboard.writeFragment(
      fragment,
      plainText: markdown,
      markdown: markdown,
      privateCopy: privateCopy
    )
    feedback.post(.linkCopied(count: rows.count))
  }

  /// Pastes clipboard content as one coherent entry on the displayed day.
  @discardableResult func pasteIntoTimeline() -> Bool {
    guard scope != .trash else { return false }
    let snapshot = HaruClipboard.readSnapshot(destination: .journalTimeline)
    guard let plan = HaruClipboardPlanner.plan(snapshot),
      plan.action == "create-journal-entry"
    else { return false }
    let body = plan.body ?? ""
    let title = plan.title ?? ""
    guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      || !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return false }
    checkpoint()
    endSelection()
    let entry = Entry(
      date: displayedDay,
      title: title.isEmpty ? nil : title,
      body: body,
      collectionID: journalID,
      tagIDs: tagFilter.map { [$0] }
    )
    save(entry)
    selected = entry.id
    return true
  }

  func duplicate(_ row: Entry) {
    checkpoint()
    endSelection()
    let copy = Entry(
      date: row.date,
      title: row.trimmedTitle.isEmpty ? nil : row.trimmedTitle + " Copy",
      body: row.body,
      collectionID: row.collectionID,
      tagIDs: row.tagIDs
    )
    save(copy)
    selected = copy.id
  }

  func moveEntry(_ row: Entry, to collectionID: String?) {
    assign(row, to: collectionID)
    if let journalID, journalID != collectionID, selected == row.id {
      selected = visible.first?.id
    }
  }

  func renameJournal(_ record: CollectionRecord, to newName: String) -> Bool {
    let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return false }
    var updated = record
    updated.name = trimmed
    return saveGroup(updated)
  }

  func deleteJournal(_ record: CollectionRecord) -> Bool {
    guard trashCollection(record) else { return false }
    if journalID == record.id {
      selectJournal(nil)
    }
    return true
  }

  // MARK: - Metadata updates (immediate persistence & undo via Library.binding)

  func setMoods(_ observations: [MoodObservation], for row: Entry) {
    let cleaned = observations.filter { !$0.mood.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    binding(row, \.moods).wrappedValue = cleaned.isEmpty ? nil : cleaned
    binding(row, \.mood).wrappedValue = cleaned.first?.mood
  }

  func setActivities(_ activities: [String], for row: Entry) {
    var seen = Set<String>()
    var unique: [String] = []
    for raw in activities {
      let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      let key = trimmed.lowercased()
      if !trimmed.isEmpty && seen.insert(key).inserted {
        unique.append(trimmed)
      }
    }
    binding(row, \.activities).wrappedValue = unique.isEmpty ? nil : unique
  }

  func setPlaces(_ places: [PlaceEntry], for row: Entry) {
    let cleaned = places.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    binding(row, \.places).wrappedValue = cleaned.isEmpty ? nil : cleaned
    if let first = cleaned.first {
      if let lat = first.latitude, let lon = first.longitude, first.hasCoordinate {
        binding(row, \.place).wrappedValue =
          first.name + " @ "
          + String(format: "%.5f,%.5f", locale: Locale(identifier: "en_US_POSIX"), lat, lon)
      } else {
        binding(row, \.place).wrappedValue = first.name
      }
    } else {
      binding(row, \.place).wrappedValue = nil
    }
  }

  // MARK: - Recent & reusable metadata queries

  var recentMoods: [String] {
    var seen = Set<String>()
    var result: [String] = []
    for entry in items.filter({ !$0.trashed }).sorted(by: { $0.date > $1.date }) {
      for obs in entry.resolvedMoods {
        let key = obs.mood.lowercased()
        if seen.insert(key).inserted {
          result.append(obs.mood)
          if result.count >= 12 { return result }
        }
      }
    }
    return result
  }

  var knownActivities: [String] {
    var counts: [String: (label: String, count: Int)] = [:]
    for entry in items where !entry.trashed {
      for act in entry.activities ?? [] {
        let key = act.lowercased()
        if let existing = counts[key] {
          counts[key] = (existing.label, existing.count + 1)
        } else {
          counts[key] = (act, 1)
        }
      }
    }
    return counts.values.sorted {
      $0.count == $1.count ? $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending : $0.count > $1.count
    }.map(\.label)
  }

  var savedPlaces: [PlaceEntry] {
    var seen = Set<String>()
    var result: [PlaceEntry] = []
    for entry in items.filter({ !$0.trashed }).sorted(by: { $0.date > $1.date }) {
      for place in entry.resolvedPlaces {
        let key = place.name.lowercased()
        if seen.insert(key).inserted {
          result.append(place)
          if result.count >= 25 { return result }
        }
      }
    }
    return result
  }
}

typealias AppModel = Diary
typealias Row = Entry
