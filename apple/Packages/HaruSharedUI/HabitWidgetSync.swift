#if TASKS
import SwiftUI
import WidgetKit

struct HabitWidgetPreference: View {
  @ObservedObject var w: TaskList
  let id: String
  @AppStorage private var visible: Bool
  init(w: TaskList, id: String) {
    self.w = w
    self.id = id
    _visible = AppStorage(wrappedValue: false, "HabitWidget." + id)
  }
  var body: some View {
    Button {
      visible.toggle()
      w.refreshHabitWidget()
    } label: {
      Label("Show in widget", systemImage: visible ? "checkmark.circle.fill" : "circle")
    }.buttonStyle(.plain).accessibilityValue(visible ? "On" : "Off")
  }
}

extension TaskList {
  func observeHabitWidget() {
    guard Storage.benchmarkRoot == nil, !Kind.isTest,
      ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == nil else { return }
    notify_register_dispatch(HabitActivitySource.changed, &activityToken, .main) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
    notify_register_dispatch(HabitWidgetStore.changed, &widgetToken, .main) { [weak self] _ in
      Task { @MainActor in self?.refresh() }
    }
    refreshHabitWidget()
  }

  func refreshHabitWidget() {
    guard sourceLibrary == nil, widgetToken >= 0, ready else { return }
    widgetSync?.cancel()
    widgetSync = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
      guard let self, self.ready, !Privacy.shared.locked else { return }
      if let events = HabitActivitySource.shared { self.applyHabitActivity(events) }
      do {
        let store = try HabitWidgetStore.shared()
        let changed = try store.update { state in
          self.reconcileHabits(&state, now: Date()) { UserDefaults.standard.bool(forKey: "HabitWidget." + $0) }
        }
        if changed { WidgetCenter.shared.reloadTimelines(ofKind: HabitWidgetStore.kind) }
      } catch {
        if (error as? CocoaError)?.code == .fileLocking { self.refreshHabitWidget() }
        else if self.catalog.groups(.habit).contains(where: { UserDefaults.standard.bool(forKey: "HabitWidget." + $0.id) }) {
          self.error = String(localized: "Unable to update the Habits widget. Open Tasks to retry.")
        }
      }
    }
  }

  func reconcileHabits(_ state: inout HabitWidgetState, now: Date, visible: (String) -> Bool) {
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: now)
    let archived = catalog.archivedListIDs()
    var index = HabitIndex(catalog)
    func active(_ record: CollectionRecord) -> Bool {
      visible(record.id) && record.habit?.paused == false && record.habit?.listID.map(archived.contains) != true
    }
    var conflict = false
    for (key, change) in state.pending {
      let row = change.row
      guard let record = index.definitions.first(where: { $0.id == row.habit }), active(record),
        let date = HabitGoal.localDate(row.dayKey), date <= today,
        let progress = index.progress(record, on: date) else {
        state.pending[key] = nil
        continue
      }
      if progress.amount != change.amount {
        guard record.revision == row.revision, progress.amount == row.amount,
          (index.entries[progress.id]?.revision ?? 0) == row.entryRevision else {
          state.pending[key] = nil
          conflict = true
          continue
        }
        guard checkIn(progress, amount: change.amount) else { continue }
        index = HabitIndex(catalog)
      }
      state.pending[key] = nil
    }
    if conflict { error = String(localized: "A habit changed since the widget refreshed. Review its check-in in Tasks.") }
    let records = index.definitions.filter(active)
    state.zone = TimeZone.current.identifier
    state.through = calendar.date(byAdding: .day, value: 7, to: today)
    state.rows = (0..<7).flatMap { offset -> [HabitWidgetRow] in
      guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { return [] }
      return records.compactMap { record in
        guard let p = index.progress(record, on: day) else { return nil }
        var week = calendar
        week.firstWeekday = p.goal.firstWeekday
        return HabitWidgetRow(habit: record.id, name: String(record.name.prefix(100)), day: day,
          dayKey: HabitGoal.dayKey(day), revision: record.revision, entryRevision: index.entries[p.id]?.revision ?? 0,
          amount: p.amount, total: p.total, target: p.goal.target, minutes: p.goal.unit == .minutes,
          binary: p.binary, weekly: p.goal.schedule == .weekly,
          weekStart: week.dateInterval(of: .weekOfYear, for: day)?.start)
      }
    }
  }
}
#endif
