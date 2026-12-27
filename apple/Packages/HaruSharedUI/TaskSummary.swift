#if TASKS
  import SwiftUI

  struct TaskSection: Identifiable {
    let day: Date?
    var label: String? = nil
    var id: String { label ?? day.map { String($0.timeIntervalSinceReferenceDate) } ?? "all" }
    let rows: [Todo]
  }

  extension TaskList {
    func headingDay(for row: Todo) -> Date? {
      guard scope == .upcoming, (filter.grouping ?? "None") == "None" else { return nil }
      return plan.upcoming?[row.id.uuidString]
    }

    var sections: [TaskSection] {
      let rows = matchingRows
      if let mode = filter.grouping, mode != "None" {
        let groups = Dictionary(grouping: rows) { row -> String in
          switch mode {
          case "Status": return stage(row).name
          case "Priority": return ["No priority", "Low", "Medium", "High"][row.priority ?? 0]
          case "Milestone":
            return project(row)?.milestones.first { $0.id == row.milestoneID }?.name
              ?? "No milestone"
          default: return row.collectionID.map { catalog.label($0) } ?? "Inbox"
          }
        }
        return groups.keys.sorted().map { TaskSection(day: nil, label: $0, rows: groups[$0] ?? []) }
      }
      guard scope == .upcoming, let dates = plan.upcoming else {
        return [TaskSection(day: nil, rows: rows)]
      }
      let groups = Dictionary(grouping: rows) {
        Calendar.current.startOfDay(for: dates[$0.id.uuidString] ?? earliestUpcoming)
      }
      return groups.keys.sorted().map { TaskSection(day: $0, rows: groups[$0] ?? []) }
    }
  }

  struct CaptureDate: View {
    @ObservedObject var w: TaskList
    private typealias CalendarState<Value> = SwiftUI.State<Value>
    @CalendarState private var choosing = false
    var body: some View {
      let day = w.captureDate
      let label =
        Calendar.current.isDateInTomorrow(day)
        ? "Tomorrow" : day.formatted(date: .abbreviated, time: .omitted)
      Button {
        choosing = true
      } label: {
        Label(label, systemImage: "calendar").foregroundStyle(Kind.tasks.tint)
      }.buttonStyle(.borderless).help("Choose a planned day for the new task")
        .accessibilityLabel("Plan for " + label)
        .popover(isPresented: $choosing) {
          DatePicker(
            "Plan for",
            selection: Binding(
              get: { w.captureDate },
              set: {
                w.upcomingDate = $0
                choosing = false
              }), in: w.earliestUpcoming..., displayedComponents: .date
          )
          .datePickerStyle(.graphical).padding()
          #if os(iOS)
            .presentationDetents([.medium, .large])
          #endif
        }
    }
  }

  struct TaskSummary: View {
    let row: Todo
    let scope: Scope
    var sectionDate: Date? = nil
    private func day(_ date: Date) -> String {
      let calendar = Calendar.current
      if calendar.isDateInToday(date) { return "today" }
      if calendar.isDateInTomorrow(date) { return "tomorrow" }
      if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
        return date.formatted(.dateTime.month().day())
      }
      return date.formatted(date: .abbreviated, time: .omitted)
    }
    var body: some View {
      let overdue =
        row.date.map { $0 < Calendar.current.startOfDay(for: Date()) } == true
        && row.completed == nil && row.canceled == nil
      let planned = row.planned.flatMap {
        date -> String? in
        if scope == .today && Calendar.current.isDateInToday(date) { return nil }
        if let sectionDate, Calendar.current.isDate(date, inSameDayAs: sectionDate) { return nil }
        return "Planned " + day(date)
      }
      let deadline = row.date.map { (overdue ? "Overdue " : "Due ") + day($0) }
      let summary = [planned, deadline].compactMap { $0 }.joined(separator: " · ")
      if !summary.isEmpty {
        Text(summary).font(.callout).foregroundStyle(overdue ? Color.red : .secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
#endif
