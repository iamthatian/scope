#if TASKS
import Foundation
import WidgetKit
#if os(macOS)
import AppKit

final class HabitWidgetPreference: NSView {
  private let w: TaskList
  private let id: String
  private let toggle: HaruNativeSwitch

  init(w: TaskList, id: String) {
    self.w = w
    self.id = id
    self.toggle = HaruNativeSwitch(label: String(localized: "Show in widget"), accent: HaruColors.nativeAccent)
    super.init(frame: .zero)
    let visible = UserDefaults.standard.bool(forKey: "HabitWidget." + id)
    toggle.state = visible ? .on : .off
    toggle.setAccessibilityValue(visible ? "On" : "Off")
    toggle.target = self
    toggle.action = #selector(toggled)
    toggle.translatesAutoresizingMaskIntoConstraints = false
    addSubview(toggle)
    NSLayoutConstraint.activate([
      toggle.leadingAnchor.constraint(equalTo: leadingAnchor),
      toggle.trailingAnchor.constraint(equalTo: trailingAnchor),
      toggle.topAnchor.constraint(equalTo: topAnchor),
      toggle.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight),
    ])
  }
  required init?(coder: NSCoder) { nil }

  @objc private func toggled() {
    let visible = toggle.state == .on
    UserDefaults.standard.set(visible, forKey: "HabitWidget." + id)
    toggle.setAccessibilityValue(visible ? "On" : "Off")
    toggle.refresh(animated: true)
    w.refreshHabitWidget()
  }
}
#else
import UIKit

final class HabitWidgetPreference: UIView {
  private let w: TaskList
  private let id: String
  private let label = UILabel()
  private let toggle = UISwitch()

  init(w: TaskList, id: String) {
    self.w = w
    self.id = id
    super.init(frame: .zero)
    let visible = UserDefaults.standard.bool(forKey: "HabitWidget." + id)
    label.text = String(localized: "Show in widget")
    label.font = HaruTypography.input
    label.adjustsFontForContentSizeCategory = true
    label.textColor = HaruColors.textPrimary
    toggle.isOn = visible
    toggle.onTintColor = HaruColors.accent
    toggle.accessibilityLabel = String(localized: "Show in widget")
    toggle.accessibilityValue = visible ? "On" : "Off"
    toggle.addTarget(self, action: #selector(toggled), for: .valueChanged)
    let stack = UIStackView(arrangedSubviews: [label, toggle])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 8
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget),
    ])
  }
  required init?(coder: NSCoder) { nil }

  @objc private func toggled() {
    let visible = toggle.isOn
    UserDefaults.standard.set(visible, forKey: "HabitWidget." + id)
    toggle.accessibilityValue = visible ? "On" : "Off"
    w.refreshHabitWidget()
  }
}
#endif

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
