#if TASKS
import SwiftUI

extension TaskList {
  @discardableResult func editHabit(_ id: String, _ edit: (inout HabitDefinition) -> Void) -> Bool {
    guard var row = catalog.activeGroup(id), var definition = row.habit else { return false }
    edit(&definition)
    guard definition != row.habit else { return true }
    row.habit = definition
    return saveGroup(row)
  }

  func changeGoal(_ id: String, to goal: HabitGoal, today: Date = Date()) {
    let key = HabitGoal.dayKey(today)
    let logged = HabitIndex(catalog).entries[id + ":" + key]?.checkIn?.amount ?? 0
    let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today
    editHabit(id) { definition in
      guard let previous = definition.goals.last, goal != previous else { return }
      var next = goal
      next.from = max(previous.from, logged > 0 ? HabitGoal.dayKey(tomorrow) : key)
      definition.goals.removeAll { $0.from >= next.from }
      definition.goals.append(next)
    }
  }
}

struct HabitMenu: View {
  @ObservedObject var w: TaskList
  let record: CollectionRecord

  var body: some View {
    if w.selectedHabitID != record.id {
      HaruButton("Open habit", systemImage: "repeat.circle") { w.openHabit(record) }
    }
    HaruButton("Properties", systemImage: "sidebar.right") {
      if w.selectedHabitID != record.id { w.openHabit(record) }
      #if os(macOS)
        w.openDetailsSidebar()
      #else
        w.habitPropertiesPresented = true
      #endif
    }
    if let url = URL(string: "haru-tasks://habits/" + record.id) {
      ShareLink(item: url) { Label("Share habit link", systemImage: "square.and.arrow.up") }
    }
    if record.habit?.stopped != true {
      HaruButton(verbatim: record.habit?.paused == true ? String(localized: "Resume") : String(localized: "Pause"),
        systemImage: record.habit?.paused == true ? "play" : "pause") {
        w.editHabit(record.id) { $0.paused.toggle() }
      }
      if let goal = record.habit?.goals.last, goal.unit == .count && goal.target == 1 {
        HaruButton("Add routine step", systemImage: "checklist") {
          if w.selectedHabitID != record.id { w.openHabit(record) }
          w.addingHabitStep = record.id
        }
      }
      HaruButton("Switch to recurring task", systemImage: "repeat") {
        if let current = w.catalog.activeGroup(record.id) { w.stopTracking(current) }
      }
    }
    HaruButton("Move to Trash", systemImage: "trash", role: .destructive) {
      if let latest = w.catalog.activeGroup(record.id), w.trashCollection(latest) { w.selectedHabitID = nil }
    }
  }
}

struct HabitActions: View {
  @ObservedObject var w: TaskList
  let record: CollectionRecord
  var body: some View {
    HaruActionPopover { HabitMenu(w: w, record: record) } label: {
      Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium))
        .foregroundStyle(.secondary).frame(width: 28, height: 28).contentShape(Rectangle())
    }.accessibilityLabel("More habit actions").haruTooltip(String(localized: "More actions"))
  }
}

#if os(iOS)
struct HabitPhonePage: View {
  @ObservedObject var w: TaskList
  let record: CollectionRecord
  var body: some View {
    HabitDetail(w: w, record: record)
      .navigationTitle(record.name).navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button("Properties", systemImage: "slider.horizontal.3") { w.habitPropertiesPresented = true }
          HabitActions(w: w, record: record)
        }
      }
      .sheet(isPresented: $w.habitPropertiesPresented) {
        NavigationStack {
          HabitInspector(w: w, record: record).navigationTitle("Properties")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { w.habitPropertiesPresented = false } }
        }.presentationDetents([.medium, .large]).haruPresentationScope().haruTooltipHost()
      }
    }
  }
#endif

struct HabitDetail: View {
  @ObservedObject var w: TaskList
  let record: CollectionRecord
  @SwiftUI.State private var title = ""
  @SwiftUI.State private var details = ""
  @SwiftUI.State private var runs: [RichRun]?
  @SwiftUI.State private var baseline: CollectionRecord?
  @SwiftUI.State private var anchor = Date()
  #if os(macOS)
    @StateObject private var editor = EditorOwner()
  #endif

  var body: some View {
    let index = HabitIndex(w.catalog)
    ScrollView {
      HStack(alignment: .top, spacing: 12) {
        if let today = index.progress(record, on: .now) {
          HabitCell(w: w, progress: today, size: 22)
        }
        VStack(alignment: .leading, spacing: HaruMetrics.sectionGap) {
          TextField("Habit name", text: $title, axis: .vertical)
            .font(.system(size: HaruMetrics.documentTitle, weight: .semibold))
            .textFieldStyle(.plain).onSubmit { save() }
          #if os(macOS)
            ZStack(alignment: .topLeading) {
              if details.isEmpty { DetailsPlaceholder() }
              WritingView(view: editor.view, bodyText: $details, focus: false, fitsContent: true,
                documentChanged: { text, _ in
                  details = text
                  runs = editor.view.textStorage.map(RichDocument.runs)
                }, draftRuns: runs, library: w, record: nil, presenter: editor.presenter)
            }
          #else
            TextField("Add details…", text: $details, axis: .vertical).textFieldStyle(.plain)
          #endif
          if w.addingHabitStep == record.id || record.habit?.steps?.isEmpty == false {
            HabitRoutine(w: w, record: record, index: index)
          }
          HabitHistoryGrid(w: w, record: record, index: index, anchor: $anchor)
          HabitActivity(w: w, record: record, index: index)
        }
      }
      .frame(maxWidth: HaruMetrics.documentWidth, alignment: .leading)
      .padding(.horizontal, 36).padding(.top, 16).padding(.bottom, 26)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .onChange(of: record, initial: true) {
      if baseline == nil || (title == baseline?.name && details == baseline?.habit?.details && runs == baseline?.habit?.detailRuns) {
        baseline = record
        title = record.name
        details = record.habit?.details ?? ""
        runs = record.habit?.detailRuns
      }
    }
    .task(id: RichDocument(body: details, runs: runs ?? [], embeds: [])) {
      try? await Task.sleep(for: .milliseconds(350))
      if !Task.isCancelled { save() }
    }
    .task(id: title) {
      try? await Task.sleep(for: .milliseconds(350))
      if !Task.isCancelled { save() }
    }
    .onDisappear { save() }
  }

  private func save() {
    guard let baseline, var current = w.catalog.activeGroup(record.id),
      title != baseline.name || details != baseline.habit?.details || runs != baseline.habit?.detailRuns else { return }
    guard current.name == baseline.name, current.habit?.details == baseline.habit?.details, current.habit?.detailRuns == baseline.habit?.detailRuns else {
      w.error = String(localized: "This habit changed on another device. Review your edits before leaving.")
      return
    }
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { current.name = trimmed }
    current.habit?.details = details
    #if os(macOS)
    current.habit?.detailRuns = runs
    #else
    if details != baseline.habit?.details { current.habit?.detailRuns = nil }
    #endif
    if current.name == baseline.name && current.habit == baseline.habit { return }
    if w.saveGroup(current) { self.baseline = current }
  }
}

private struct HabitHistoryGrid: View {
  @ObservedObject var w: TaskList
  let record: CollectionRecord
  let index: HabitIndex
  @Binding var anchor: Date

  var body: some View {
    let controls = HabitWeekControls(anchor: $anchor, weeks: 4)
    let dates = controls.dates
    VStack(alignment: .leading, spacing: 8) {
      ViewThatFits(in: .horizontal) {
        HStack { Text("History").font(.headline); Spacer(); controls.fixedSize() }
        VStack(alignment: .leading) { Text("History").font(.headline); controls }
      }
      if let current = index.progress(record, on: anchor), current.goal.schedule == .weekly {
        Text(current.summary).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
      }
      Grid(horizontalSpacing: 2, verticalSpacing: 2) {
        GridRow {
          ForEach(dates, id: \.self) { day in
            Text(day, format: .dateTime.weekday(.abbreviated)).font(.caption).foregroundStyle(.secondary)
              .frame(maxWidth: .infinity)
          }
        }
        ForEach(-3...0, id: \.self) { week in
          GridRow {
            ForEach(dates, id: \.self) { base in
              let day = Calendar.current.date(byAdding: .weekOfYear, value: week, to: base) ?? base
              VStack(spacing: 0) {
                Text(day, format: .dateTime.day()).font(.caption.monospacedDigit())
                  .foregroundStyle(Calendar.current.isDateInToday(day) ? Kind.tasks.tint : .secondary)
                if let progress = index.progress(record, on: day) {
                  HabitCell(w: w, progress: progress, grid: true)
                } else { Text("–").foregroundStyle(.tertiary).frame(height: 30) }
              }
            }
          }
        }
      }
    }
  }
}

private struct HabitActivity: View {
  @ObservedObject var w: TaskList
  let record: CollectionRecord
  let index: HabitIndex
  @SwiftUI.State private var limit = 12
  var body: some View {
    let logs = index.entries.values.compactMap(\.checkIn)
      .filter { $0.habitID == record.id && $0.amount > 0 }.sorted { $0.day > $1.day }
    VStack(alignment: .leading, spacing: 10) {
      Text("Activity").font(.headline)
      ForEach(logs.prefix(limit), id: \.day) { entry in
        if let day = HabitGoal.localDate(entry.day) {
          HStack {
            Text(day, style: .date)
            Spacer()
            if record.habit?.goal(on: entry.day)?.unit == .minutes {
              Text("\(entry.amount) min")
            } else if entry.amount == 1 { Text("Checked in") } else { Text("\(entry.amount) check-ins") }
          }.font(.callout).foregroundStyle(.secondary)
        }
      }
      if logs.count > limit { Button("Show more") { limit += 12 }.buttonStyle(.plain) }
      if let task = record.habit?.sourceTask.flatMap({ w.item($0) }) {
        Button(task.name) { w.jump(task) }.buttonStyle(.plain)
      }
      TaskCreatedDate(date: record.created)
    }
  }
}
#endif
