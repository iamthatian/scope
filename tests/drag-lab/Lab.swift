import SwiftUI

@MainActor enum LabMode {
  static var native = false
  static var hourly = false
}

@main struct DragLab: App {
  init() {
    let path = URL.temporaryDirectory.appending(path: "haru-drag-" + UUID().uuidString).path
    precondition(setenv("HARU_TEST_DIR", path, 1) == 0)
    precondition(ProcessInfo.processInfo.environment["HARU_TEST_DIR"] == path)
  }
  var body: some Scene {
    #if os(macOS)
    Window("Haru Drag Lab · Free Drag Review", id: "lab") { Samples().frame(minWidth: 380, minHeight: 530) }
      .defaultSize(width: 940, height: 780)
    #else
    WindowGroup { Samples() }
    #endif
  }
}

private enum Sample: String, CaseIterable {
  case month = "Month", week = "Week", day = "Agenda", hours = "Hours", views = "Views"
  var hint: String {
    switch self {
    case .month: "Drop Proofs on a date. Try the edges of two adjacent cells."
    case .week: "Cross a day boundary slowly, then release or cancel. Try a narrow window too."
    case .day: "Drag Proofs beside Print, then return it to Unscheduled. Repeat with Ship."
    case .hours: "Reorder Print and Ship above the grid. Move Review across Studio visit and check the landing time."
    case .views: "Move Focus onto Studio, then back onto Today. Try a self-drop and a release outside the list."
    }
  }
}

private struct Samples: View {
  @StateObject private var w = TaskList()
  @StateObject private var calendar = AppleCalendar()
  @SwiftUI.State private var sample = Sample.month
  @SwiftUI.State private var native = ProcessInfo.processInfo.arguments.contains("--candidate")
  @SwiftUI.State private var originals: [Todo] = []
  @SwiftUI.State private var order: [String] = []
  @SwiftUI.State private var habitID = ""
  @SwiftUI.State private var generation = 0
  @SwiftUI.State private var status = ""
  private let today = Calendar.current.startOfDay(for: Date())
  private func at(_ hours: Int) -> Date { Calendar.current.date(byAdding: .hour, value: hours, to: today)! }

  private func seed() {
    guard originals.isEmpty else { return }
    w.browse(.all)
    let rows = [Todo(title: "Proofs", estimate: 30, revision: 1),
      Todo(title: "Layout", estimate: 45, revision: 1),
      Todo(title: "Print", taskDate: TaskDate(today), revision: 1),
      Todo(title: "Ship", taskDate: TaskDate(today), revision: 1),
      Todo(title: "Review", taskDate: TaskDate(at(1), end: at(2), timed: true), revision: 1)]
    do { _ = try TaskAccess.create(rows) } catch { status = error.localizedDescription; return }
    w.reload()
    originals = rows
    let habit = CollectionRecord(habit: HabitDefinition(goals: [HabitGoal(from: HabitGoal.dayKey(today))],
      plannedMinute: 180, duration: 45), kind: .habit, name: "Walk")
    habitID = habit.id
    guard w.saveGroup(habit) else { status = w.error ?? "Could not create Walk"; return }
    for name in ["Focus", "Today", "Studio", "Waiting", "Errands", "Weekend", "Personal", "Ideas", "Backlog", "Later"] {
      guard w.saveView(named: name) else { status = w.error ?? "Could not create views"; return }
    }
    // Keep the drag targets visible after seeding selects the last of ten views.
    w.selectView(nil)
    order = w.savedViews.map(\.id)
    reset()
  }

  private func reset() {
    guard let proof = originals.first else { return }
    for row in originals {
      if let item = w.item(row.id), item.taskDate != row.taskDate {
        _ = w.change([item], "schedule", row.taskDate.map(TaskValue.taskDate))
      }
    }
    for (i, id) in order.enumerated() where w.savedViews.indices.contains(i) && w.savedViews[i].id != id {
      _ = w.moveView(id, to: w.savedViews[i].id)
    }
    _ = w.editHabit(habitID) { $0.plans = nil; $0.skippedDays = nil }
    calendar.seed(at(5), task: proof.id)
    calendar.date = today
    calendar.span = sample == .month ? .month : sample == .week ? .week : .day
    LabMode.native = native
    DragCard.shared.reset()
    LabMode.hourly = sample == .hours
    Regions.shared.leave()
    generation += 1
  }

  @SwiftUI.State private var owner = CalendarDragCanvas()

  private func chip(_ title: String, _ rows: [Todo]) -> some View {
    Text(title).font(.callout.weight(.medium)).padding(.horizontal, 12).padding(.vertical, 8)
      .background(Color.accentColor.opacity(0.12), in: Capsule())
      .sourceDragSource(payload: { rows.map(\.referenceText).joined(separator: "\n") }, onBegin: { size in
        DragCard.shared.cornerRadius = size.height / 2
        DragSessionCoordinator.shared.beginTaskDrag(ids: rows.map(\.id), itemHeight: size.height,
          itemWidth: size.width, sourceKind: .other)
      }, onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) }, preview: { _ in Text(title).padding(8) })
  }

  @ViewBuilder private var surface: some View {
    if sample == .views {
      TaskViewStrip(w: w).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      CalendarPanel(w: w, calendar: calendar)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Picker("Receiver", selection: $native) { Text("Current").tag(false); Text("Candidate").tag(true) }
            .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 260)
          Spacer()
          Button("Reset", action: reset)
        }
        Picker("Sample", selection: $sample) {
          ForEach(Sample.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.labelsHidden().pickerStyle(.segmented)
        Text(sample.hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if sample != .views, originals.count >= 2 {
          HStack {
            Image(systemName: "hand.draw").foregroundStyle(.secondary)
            chip("Proofs", [originals[0]])
            chip("Proofs + Layout", Array(originals.prefix(2)))
          }
        }
        if !status.isEmpty { Text(status).foregroundStyle(.red) }
        if status.isEmpty, let error = w.error { Text(error).foregroundStyle(.red) }
      }.padding(14)
      Divider()
      surface.id(generation).frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 18) {
          if sample == .views {
            ForEach(w.savedViews, id: \.id) { Text($0.name) }
          } else {
            ForEach(w.items) { row in Text(row.name + "  " + (row.taskDate?.label ?? "Unscheduled")) }
            ForEach(calendar.events) { event in Text(event.title + "  " + TaskDate(event.start, end: event.end, timed: true).label) }
          }
        }.font(.caption.monospacedDigit()).padding(12)
      }
    }.environment(\.calendarDragCanvas, native ? owner : nil).overlay { DragLayer(owner: owner) }.onAppear(perform: seed).onChange(of: sample) { reset() }.onChange(of: native) { reset() }
  }
}
