#if TASKS
import SwiftUI

struct HabitWeekControls: View {
  @Binding var anchor: Date
  var count = 7
  var weeks = 1
  var dates: [Date] {
    let calendar = Calendar.current
    let start = count == 7 ? calendar.dateInterval(of: .weekOfYear, for: anchor)?.start ?? anchor : anchor
    return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 10) { rangeLabel.fixedSize(); arrows }
      VStack(alignment: .leading, spacing: 4) { rangeLabel.fixedSize(horizontal: false, vertical: true); arrows }
    }.font(.callout)
  }

  @ViewBuilder private var rangeLabel: some View {
    if let first = dates.first, let last = dates.last {
      let start = Calendar.current.date(byAdding: .weekOfYear, value: 1 - weeks, to: first) ?? first
      Text((start..<last).formatted(.interval.month(.abbreviated).day()))
    }
  }

  private var arrows: some View {
    HStack(spacing: 10) {
      NativeChoice(label: "Previous dates", title: "", symbol: "chevron.left", action: { move(-count * weeks) })
      NativeChoice(label: "Today", title: "Today", action: { anchor = Date() })
      NativeChoice(label: "Next dates", title: "", symbol: "chevron.right", action: { move(count * weeks) })
    }.fixedSize()
  }

  private func move(_ n: Int) {
    anchor = Calendar.current.date(byAdding: .day, value: n, to: anchor) ?? anchor
  }
}

struct HabitCell: View {
  @ObservedObject var w: TaskList
  let progress: HabitProgress
  var grid = false
  var size: CGFloat = 16
  @SwiftUI.State private var editing = false

  var body: some View {
    let checked = grid || progress.binary ? progress.amount > 0 : progress.complete
    let future = Calendar.current.compare(progress.date, to: Date(), toGranularity: .day) == .orderedDescending
    Button {
      if progress.binary {
        w.checkIn(progress, amount: progress.amount == 0 ? 1 : 0)
      } else {
        editing = true
      }
    } label: {
      Group {
        if grid && !progress.binary && checked {
          Text(progress.amount, format: .number).font(.caption.monospacedDigit())
        } else {
          Image(systemName: checked ? "checkmark.circle.fill" : future ? "circle.dotted" : "circle")
            .font(.system(size: size))
        }
      }
      .foregroundStyle(checked ? Kind.tasks.tint : Color.secondary)
      .frame(minWidth: 24, minHeight: 30).contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(future || progress.record.habit?.paused == true)
    .accessibilityLabel("\(progress.record.name), \(progress.date.formatted(date: .abbreviated, time: .omitted))")
    .accessibilityValue("\(progress.amount), \(progress.summary)")
    .haruAnchoredPopover(
      id: "habit-amount-\(progress.record.id)-\(progress.date.timeIntervalSinceReferenceDate)",
      isPresented: $editing
    ) {
      HabitAmountEditor(w: w, progress: progress, editing: $editing)
    }
  }
}

struct HabitTargetField: View {
  @Binding var value: Int
  @SwiftUI.State private var draft: String?

  var body: some View {
    let text = Binding<String>(get: { draft ?? value.formatted(.number.grouping(.never)) }, set: { input in
      draft = input
      if let number = try? Int(input, format: .number.grouping(.never), lenient: false) {
        value = min(99999, max(1, number))
      }
    })
    PopoverField(text: text, placeholder: "Target", autoFocus: false, numeric: true, endOnSubmit: true,
      focusChanged: { if !$0 { draft = nil } }, submit: {})
  }
}

struct HabitAmountEditor: View {
  @ObservedObject var w: TaskList
  let progress: HabitProgress
  @Binding var editing: Bool
  @SwiftUI.State private var draft: String
  private var amount: Int? {
    guard let value = try? Int(draft, format: .number.grouping(.never), lenient: false),
      (0...99999).contains(value) else { return nil }
    return value
  }

  init(w: TaskList, progress: HabitProgress, editing: Binding<Bool>) {
    self.w = w
    self.progress = progress
    _editing = editing
    _draft = SwiftUI.State(initialValue: progress.amount.formatted(.number.grouping(.never)))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(progress.record.name).font(.headline)
      Text(progress.date, format: .dateTime.weekday().month().day())
      PopoverField(text: $draft, placeholder: "Amount", autoFocus: false, numeric: true, submit: save)
      Text(progress.goal.label).foregroundStyle(.secondary)
      HStack {
        NativeChoice(label: "Clear", title: "Clear", action: { draft = 0.formatted(.number.grouping(.never)); save() })
        Spacer()
        NativeChoice(label: "Save", title: "Save", action: save).disabled(amount == nil)
      }
    }.padding().frame(width: 230).presentationCompactAdaptation(.popover)
  }

  private func save() {
    if let amount, w.checkIn(progress, amount: amount) { editing = false }
  }
}

struct HabitTracker: View {
  @ObservedObject var w: TaskList
  @Binding var anchor: Date
  let count: Int

  var body: some View {
    let index = HabitIndex(w.catalog)
    let dates = HabitWeekControls(anchor: $anchor, count: count).dates
    ScrollView {
      LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
        Section {
          ForEach(index.definitions) { record in
            #if os(macOS)
              AppKitHabitRow(w: w, record: record, style: .grid(dates, index)).frame(height: 34).padding(.horizontal, -10)
            #else
              PhoneHabitRow(w: w, record: record, dates: dates, index: index).frame(minHeight: 34)
            #endif
          }
        } header: {
          HStack(spacing: 0) {
            Spacer()
            ForEach(dates, id: \.self) { date in
              VStack(spacing: 3) {
                Text(date, format: .dateTime.weekday(.narrow)).font(.caption)
                Text(date, format: .dateTime.day()).fontWeight(.medium)
              }.frame(width: 42).foregroundStyle(Calendar.current.isDateInToday(date) ? Kind.tasks.tint : Color.secondary)
            }
            if count == 7 { Text("Goal").font(.caption).foregroundStyle(.secondary).frame(width: 116, alignment: .trailing) }
          }.padding(.vertical, 8).background(Paper())
        }
        Button { w.openComposer(habit: true) } label: {
          Label("New habit", systemImage: "plus").foregroundStyle(.secondary)
        }.buttonStyle(.plain).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
      }.padding(.horizontal, 24)
    }

  }
}

struct HabitRows: View {
  @ObservedObject var w: TaskList
  let rows: [HabitProgress]
  var agenda = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if !rows.isEmpty {
      if !agenda {
        Button {
          withAnimation(HaruMotion.taskChange(reduceMotion: reduceMotion)) {
            w.habitsCollapsed.toggle()
          }
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "arrowtriangle.right.fill")
              .font(.system(size: 8))
              .foregroundStyle(.tertiary)
              .rotationEffect(.degrees(w.habitsCollapsed ? 0 : 90))
              .frame(width: 12, height: 12)
            Text("Habits").fontWeight(.semibold)
            if w.showCompletedInList {
              Text("\(rows.filter(\.complete).count)/\(rows.count)").foregroundStyle(.secondary)
            }
          }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.vertical, 8)
      }
      if agenda || !w.habitsCollapsed {
        ForEach(rows) { row in
          #if os(macOS)
            AppKitHabitRow(w: w, record: row.record, style: .agenda(row)).frame(height: 34).padding(.horizontal, -10)
          #else
            PhoneHabitRow(w: w, progress: row).frame(minHeight: 34)
          #endif
        }
      }
    }
  }
}

struct HabitHistory: View {
  @ObservedObject var w: TaskList
  var body: some View {
    let index = HabitIndex(w.catalog)
    let names = Dictionary(uniqueKeysWithValues: w.catalog.groups(.habit).map { ($0.id, $0) })
    let entries = index.entries.values.compactMap(\.checkIn).filter {
      $0.amount > 0 && names[$0.habitID] != nil
    }.sorted { ($0.day, $0.recorded) > ($1.day, $1.recorded) }
    ScrollView {
      LazyVStack(spacing: 10) {
        if entries.isEmpty { Text("No habit check-ins").foregroundStyle(.secondary) }
        ForEach(entries.indices, id: \.self) { i in
          let entry = entries[i]
          if let record = names[entry.habitID] {
            #if os(macOS)
              AppKitHabitRow(w: w, record: record, style: .history(entry.day, entry.amount)).frame(height: 30).padding(.horizontal, -10)
            #else
              PhoneHabitRow(w: w, record: record, day: entry.day, amount: entry.amount).frame(minHeight: 30)
            #endif
          }
        }
      }.padding()
    }
  }
}
#endif
