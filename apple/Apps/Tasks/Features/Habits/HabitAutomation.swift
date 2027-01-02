#if TASKS
import AppIntents
import Foundation
#if os(macOS)
import AppKit

final class HabitActivityPicker: NSView {
  private let w: TaskList
  private let id: String
  private let popup = NSPopUpButton(frame: .zero, pullsDown: false)
  private let values: [(id: String, title: String)] = [
    ("", String(localized: "Manual")),
    (Kind.notes.rawValue, String(localized: "New note")),
    (Kind.journal.rawValue, String(localized: "New journal entry")),
  ]

  init(w: TaskList, id: String) {
    self.w = w
    self.id = id
    super.init(frame: .zero)
    popup.addItems(withTitles: values.map(\.title))
    popup.font = HaruTypography.compactControl
    popup.setAccessibilityLabel(String(localized: "Check in on this device"))
    let current = UserDefaults.standard.string(forKey: "HabitSource." + id) ?? ""
    if let index = values.firstIndex(where: { $0.id == current }) {
      popup.selectItem(at: index)
    }
    popup.target = self
    popup.action = #selector(changed)
    popup.translatesAutoresizingMaskIntoConstraints = false
    addSubview(popup)
    NSLayoutConstraint.activate([
      popup.leadingAnchor.constraint(equalTo: leadingAnchor),
      popup.trailingAnchor.constraint(equalTo: trailingAnchor),
      popup.topAnchor.constraint(equalTo: topAnchor),
      popup.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight),
    ])
  }
  required init?(coder: NSCoder) { nil }

  @objc private func changed() {
    let index = popup.indexOfSelectedItem
    guard values.indices.contains(index) else { return }
    let value = values[index].id
    let current = UserDefaults.standard.string(forKey: "HabitSource." + id) ?? ""
    guard current != value else { return }
    UserDefaults.standard.set(value, forKey: "HabitSource." + id)
    UserDefaults.standard.set(HabitGoal.dayKey(.now), forKey: "HabitSourceStart." + id)
    UserDefaults.standard.removeObject(forKey: "HabitSourceLast." + id)
    w.refreshHabitWidget()
  }
}
#else
import UIKit

final class HabitActivityPicker: UIView {
  private let w: TaskList
  private let id: String
  private let button = UIButton(type: .system)
  private let values: [(id: String, title: String)] = [
    ("", String(localized: "Manual")),
    (Kind.notes.rawValue, String(localized: "New note")),
    (Kind.journal.rawValue, String(localized: "New journal entry")),
  ]

  init(w: TaskList, id: String) {
    self.w = w
    self.id = id
    super.init(frame: .zero)
    button.accessibilityLabel = String(localized: "Check in on this device")
    button.showsMenuAsPrimaryAction = true
    button.changesSelectionAsPrimaryAction = true
    button.contentHorizontalAlignment = .leading
    button.translatesAutoresizingMaskIntoConstraints = false
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget),
    ])
    rebuildMenu()
  }
  required init?(coder: NSCoder) { nil }

  private func rebuildMenu() {
    let current = UserDefaults.standard.string(forKey: "HabitSource." + id) ?? ""
    button.menu = UIMenu(children: values.map { option in
      UIAction(title: option.title, state: option.id == current ? .on : .off) { [weak self] _ in
        self?.select(option.id)
      }
    })
  }

  private func select(_ value: String) {
    let current = UserDefaults.standard.string(forKey: "HabitSource." + id) ?? ""
    guard current != value else { return }
    UserDefaults.standard.set(value, forKey: "HabitSource." + id)
    UserDefaults.standard.set(HabitGoal.dayKey(.now), forKey: "HabitSourceStart." + id)
    UserDefaults.standard.removeObject(forKey: "HabitSourceLast." + id)
    rebuildMenu()
    w.refreshHabitWidget()
  }
}
#endif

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
