#if TASKS
import SwiftUI

struct HabitTimeControl: View {
  let title: String
  @Binding var minute: Int?
  @SwiftUI.State private var open = false
  @SwiftUI.State private var draft = DateComponents()
  @SwiftUI.State private var popoverID = UUID().uuidString

  var body: some View {
    let time = minute.flatMap { Calendar.current.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: .now) }
    NativeChoice(label: title, title: time?.formatted(date: .omitted, time: .shortened) ?? String(localized: "None"),
      placeholder: time == nil, action: {
        let value = minute ?? 540
        draft = DateComponents(hour: value / 60, minute: value % 60)
        open = true
      })
    .haruAnchoredPopover(id: "habit-time-\(popoverID)", isPresented: $open) {
      VStack(spacing: 12) {
        HaruClockSelectors(draftTime: $draft)
        HStack {
          NativeChoice(label: "Clear", title: "Clear", action: { minute = nil; open = false })
          Spacer()
          NativeChoice(label: "Done", title: "Done", action: {
            minute = (draft.hour ?? 0) * 60 + (draft.minute ?? 0)
            open = false
          })
        }
      }.padding().fixedSize()
    }
  }
}

struct HabitInspector: View {
  @ObservedObject var w: TaskList
  let record: CollectionRecord
  @SwiftUI.State private var goal = HabitGoal()
  @SwiftUI.State private var labels = false
  @SwiftUI.State private var connections = false

  private func binding<T>(_ path: WritableKeyPath<HabitDefinition, T?>) -> Binding<T?> {
    Binding(get: { record.habit?[keyPath: path] }, set: { value in
      w.editHabit(record.id) { $0[keyPath: path] = value }
    })
  }

  var body: some View {
    TaskViewport {
      if let habit = record.habit {
        VStack(alignment: .leading, spacing: 2) {
          propertyRow("Schedule", icon: "repeat") {
            HabitGoalControl(goal: $goal, onCommit: { w.changeGoal(record.id, to: goal) })
          }
          if habit.goals.last?.schedule != .weekly {
            propertyRow("Time", icon: "clock") {
              HabitTimeControl(title: "Planned time", minute: binding(\.plannedMinute))
            }
          } else {
            propertyRow("Plan", icon: "calendar.badge.plus") {
              HaruDatePicker(label: "Plan occurrence", date: nil, placeholder: "Choose date", includeTime: true) {
                _ = w.planHabit(record.id, on: $0, timed: true)
              }
            }
          }
          propertyRow("Duration", icon: "timer") {
            HaruDurationField(label: "Duration", minutes: habit.duration,
              onClear: { binding(\.duration).wrappedValue = nil }) { binding(\.duration).wrappedValue = $0 }
          }
          propertyRow("Reminder", icon: "bell") {
            HabitTimeControl(title: "Reminder", minute: binding(\.reminderMinute))
          }
          propertyRow("Start", icon: "calendar") {
            HaruDatePicker(label: "Start date", date: habit.goals.first.flatMap { HabitGoal.localDate($0.from) }) {
              w.setHabitBoundary(record, date: $0, start: true)
            }
          }
          propertyRow("End", icon: "calendar") {
            HaruDatePicker(label: "End date", date: habit.endDay.flatMap(HabitGoal.localDate),
              onClear: { binding(\.endDay).wrappedValue = nil }) {
              w.setHabitBoundary(record, date: $0, start: false)
            }
          }
          propertyRow("List", icon: "folder") {
            HabitListControl(catalog: w.catalog, selection: binding(\.listID))
          }
          propertyRow("Labels", icon: "tag") {
            let tags = w.catalog.groups(.tag)
            let selected = Set(habit.labels ?? [])
            let names = tags.filter { selected.contains($0.id) }.map(\.name)
            NativeChoice(label: "Labels", title: names.isEmpty ? String(localized: "Add label") : names.joined(separator: ", "),
              symbol: "tag", placeholder: names.isEmpty, action: { labels.toggle() })
              .haruAnchoredPopover(id: "habit-labels-" + record.id, isPresented: $labels) {
                HaruSelectionList(options: tags.map { HaruSelectionOption(id: $0.id, title: $0.name, systemImage: "tag") },
                  selectedIDs: selected, multiSelect: true, searchable: true, onSelect: { id in
                    w.editHabit(record.id) { $0.labels = Set($0.labels ?? []).symmetricDifference([id]).sorted() }
                  }).frame(width: 240)
              }
          }
          if let goal = habit.goals.last, goal.unit == .count,
            goal.target == 1 || (goal.schedule == .weekly && goal.target <= 7) {
            propertyRow("Check in", icon: "bolt") {
              HabitActivityPicker(w: w, id: record.id).id(record.id)
            }
          }
          propertyRow("Widget", icon: "rectangle.grid.2x2") {
            HabitWidgetPreference(w: w, id: record.id).id(record.id)
          }
          propertyRow("Related", icon: "link") {
            NativeChoice(label: "Connect task", title: "Connect task", action: { connections.toggle() })
              .haruAnchoredPopover(id: "habit-tasks-" + record.id, isPresented: $connections) {
                HaruSelectionList(options: w.items.filter { !$0.trashed }.map {
                  HaruSelectionOption(id: $0.id, title: $0.name, systemImage: "circle")
                }, selectedIDs: Set(habit.connections ?? []), multiSelect: true, searchable: true, onSelect: { id in
                  w.editHabit(record.id) { $0.connections = Array(Set($0.connections ?? []).symmetricDifference([id])) }
                }).frame(width: 260)
              }
          }
          ForEach((habit.connections ?? []).compactMap { w.item($0) }) { task in
            NativeChoice(label: task.name, title: task.name, symbol: "circle", action: { w.jump(task) })
              .padding(.leading, 20).padding(.vertical, 4)
          }

        }.disabled(habit.stopped == true).padding(.horizontal, 14).padding(.vertical, 12)
          .onChange(of: habit.goals, initial: true) { goal = habit.goals.last ?? HabitGoal() }
      }
    }
    .environment(\.nativeInspectorControls, true)
  }
}
#endif
