#if TASKS
import AppIntents
import SwiftUI

struct HabitActivityPicker: View {
  @ObservedObject var w: TaskList
  let id: String
  @AppStorage private var source: String
  init(w: TaskList, id: String) {
    self.w = w
    self.id = id
    _source = AppStorage(wrappedValue: "", "HabitSource." + id)
  }
  var body: some View {
    HaruSelect(label: "Check in on this device", selection: source, options: [
      HaruSelectionOption(id: "", title: String(localized: "Manual")),
      HaruSelectionOption(id: Kind.notes.rawValue, title: String(localized: "New note")),
      HaruSelectionOption(id: Kind.journal.rawValue, title: String(localized: "New journal entry"))
    ]) { value in
      guard source != value else { return }
      source = value
      UserDefaults.standard.set(HabitGoal.dayKey(.now), forKey: "HabitSourceStart." + id)
      UserDefaults.standard.removeObject(forKey: "HabitSourceLast." + id)
      w.refreshHabitWidget()
    }
  }
}

extension TaskList {
  func applyHabitActivity(_ events: HabitActivitySource, preferences: UserDefaults = .standard, now: Date = Date()) {
    var index = HabitIndex(catalog)
    let archived = catalog.archivedListIDs()
    for kind in [Kind.notes, .journal] {
      let records = index.definitions.filter {
        preferences.string(forKey: "HabitSource." + $0.id) == kind.rawValue &&
          $0.habit?.paused == false && $0.habit?.listID.map(archived.contains) != true
      }
      events.setEnabled(!records.isEmpty, for: kind)
      for record in records {
        let last = "HabitSourceLast." + record.id
        let start = preferences.string(forKey: "HabitSourceStart." + record.id) ?? HabitGoal.dayKey(now)
        for day in events.days(kind).sorted() where day >= start && day > (preferences.string(forKey: last) ?? "") {
          guard let date = HabitGoal.localDate(day), date <= now else { continue }
          if let progress = index.progress(record, on: date), progress.binary, progress.amount == 0 {
            guard checkIn(progress, amount: 1) else { break }
            index = HabitIndex(catalog)
          }
          preferences.set(day, forKey: last)
        }
      }
    }
  }
}

struct MeasuredHabit: AppEntity {
  static var typeDisplayRepresentation: TypeDisplayRepresentation = "Habit"
  static var defaultQuery = MeasurementQuery()
  let id: String
  let name: String
  let unit: String
  var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(unit)") }
}

struct MeasurementQuery: EntityQuery {
  func entities(for identifiers: [String]) async throws -> [MeasuredHabit] {
    try await suggestedEntities().filter { identifiers.contains($0.id) }
  }
  @MainActor func suggestedEntities() async throws -> [MeasuredHabit] {
    guard !Privacy.shared.locked else { return [] }
    let request = try Storage.Request(.tasks, .load(version: nil))
    let catalog = Catalog(records: try Storage.perform(request, as: Todo.self).groups ?? [])
    let index = HabitIndex(catalog)
    let archived = catalog.archivedListIDs()
    return index.definitions.compactMap { record in
      guard record.habit?.paused == false, record.habit?.listID.map(archived.contains) != true,
        let p = index.progress(record, on: .now) else { return nil }
      return MeasuredHabit(id: record.id, name: record.name, unit: p.goal.label)
    }
  }
}

struct SetHabitMeasurement: AppIntent {
  static var title: LocalizedStringResource = "Set Today's Habit Amount"
  static var description = IntentDescription("Replace today's count or minutes with a measured total. Zero clears today.")
  static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
  @Parameter(title: "Habit") var habit: MeasuredHabit
  @Parameter(title: "Total today") var amount: Int
  @MainActor func perform() async throws -> some IntentResult {
    guard !Privacy.shared.locked else { throw CocoaError(.fileReadNoPermission) }
    let model = TaskList()
    guard model.ready, model.setMeasuredAmount(habit.id, amount: amount) else {
      throw CocoaError(.fileWriteUnknown)
    }
    model.refreshHabitWidget()
    _ = await model.widgetSync?.value
    return .result()
  }
}

extension TaskList {
  func setMeasuredAmount(_ id: String, amount: Int) -> Bool {
    let index = HabitIndex(catalog)
    guard let record = index.definitions.first(where: { $0.id == id }),
      record.habit?.paused == false, record.habit?.listID.map(catalog.archivedListIDs().contains) != true,
      let p = index.progress(record, on: .now), (0...(p.binary ? 1 : 99999)).contains(amount) else { return false }
    return p.amount == amount || checkIn(p, amount: amount)
  }
}
#endif
