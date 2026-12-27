import SwiftUI

enum Scope { case all, trash }
@MainActor final class Diary: Library<Entry> {
  @Published var scope = Scope.all
  @Published var day = Date()
  @Published var journalID: String? { willSet { if journalID != newValue { checkpoint() } } }
  @Published var favoritesOnly = false { willSet { if favoritesOnly != newValue { checkpoint() } } }
  @Published var onThisDay = false { willSet { if onThisDay != newValue { checkpoint() } } }
  @Published var reviewing = false
  @Published var reflection: Entry?
  @Published var reviewTarget: UUID?
  @Published var history = false { willSet { if history != newValue { checkpoint() } } }
  override init() {
    super.init()
    selected = visible.first?.id
  }
  // The anniversary filter keeps its anchor even when browsing an earlier year.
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
  var visible: [Entry] {
    ranked(items.filter { row in
      matchesTag(row)
        && (!history || scope == .trash || !favoritesOnly || row.favorite == true)
        && (!history || scope == .trash || !onThisDay || isAnniversary(row.date))
        && (journalID == nil || journalID == row.collectionID)
        && row.trashed == (scope == .trash)
        && (history || scope == .trash || Calendar.current.isDate(row.date, inSameDayAs: day))
        && matchesText(row, fields: [row.name, row.body])
    }.sorted { a, b in a.date == b.date ? a.modified > b.modified : a.date > b.date })
  }
  private func isAnniversary(_ date: Date) -> Bool {
    let calendar = Calendar.current
    let parts: Set<Calendar.Component> = [.month, .day]
    return calendar.dateComponents(parts, from: date) == calendar.dateComponents(parts, from: day)
      && date < calendar.startOfDay(for: day)
  }
  override func route() -> () -> Void {
    { [weak self, scope, day, history, favoritesOnly, onThisDay, journalID] in
      self?.scope = scope
      self?.day = day
      self?.history = history
      self?.favoritesOnly = favoritesOnly
      self?.onThisDay = onThisDay
      self?.journalID = journalID
    }
  }
  func browse(_ filter: Scope = .all) {
    checkpoint()
    endSelection()
    scope = filter
    self.filter = SearchFilter(tag: tagFilter)
    selected = visible.first?.id
    if selected == nil && !history && scope == .all && tagFilter == nil { resumeDay() }
  }
  func jump(_ date: Date) {
    checkpoint()
    day = date
    history = false
    browse()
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
    journalID = nil
    filter = SearchFilter()
    jump(row.date)
    if row.trashed {
      history = true
      browse(.trash)
    }
    selected = row.id
  }
  func refresh() { refreshTasks() }
  func create(today: Bool = false) {
    let target = today ? Date() : displayedDay
    checkpoint()
    endSelection()
    history = false
    scope = .all
    day = target
    filter = SearchFilter(tag: tagFilter)
    draft(on: target)
  }
  func trash(_ row: Entry) {
    guard organize([row], row.trashed ? "restore" : "trash") else { return }
    selected = visible.first?.id
    if selected == nil && !history && scope == .all { resumeDay() }
  }
}
typealias AppModel = Diary
typealias Row = Entry
