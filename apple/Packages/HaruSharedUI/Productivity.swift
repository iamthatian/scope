import SwiftUI
import UniformTypeIdentifiers

private typealias ProductivityState<T> = SwiftUI.State<T>

private struct PlanFailure: Decodable, LocalizedError {
  let error: String
  var errorDescription: String? { error }
}
private func compute<R: Decodable>(_ request: [String: Any]) throws -> R {
  let data = try JSONSerialization.data(withJSONObject: request)
  let output = Data(haruCommand(input: String(decoding: data, as: UTF8.self)).utf8)
  if let failure = try? JSONDecoder().decode(PlanFailure.self, from: output) { throw failure }
  return try JSONDecoder().decode(R.self, from: output)
}

#if TASKS
  struct FocusPhase: Codable, Hashable {
    let start, end: Date
    let work: Bool
    let round: Int
    static func plan(_ task: Todo) throws -> [Self] {
      guard let at = task.focusStart, let minutes = task.pomodoro else { return [] }
      return try compute([
        "action": "focusPhases", "start": at.timeIntervalSinceReferenceDate, "minutes": minutes,
      ])
    }
  }
  struct FocusSessions: View {
    @ObservedObject var w: TaskList
    @AppStorage("taskFocusLength") private var length = 25
    @ProductivityState private var query = ""
    var body: some View {
      List {
        ForEach(w.items.filter { $0.focusStart != nil && !$0.trashed }) { row in
          Section(row.name) {
            if let start = row.focusStart {
              let phases = (try? FocusPhase.plan(row)) ?? []
              TimelineView(.periodic(from: .now, by: 1)) { clock in
                if let phase = phases.first(where: { $0.end > clock.date }) {
                  Text(
                    phase.work
                      ? "Focus · round \(phase.round) of 4" : "Break after round \(phase.round)")
                  Text(phase.end, style: .timer).font(.largeTitle.monospacedDigit())
                } else if phases.isEmpty {
                  Text(start, style: .timer).font(.largeTitle.monospacedDigit())
                } else {
                  Text("Four rounds complete")
                }
              }
              Button("Stop and save focus time") { w.change([row], "stop") }
            }
          }
        }
        Section("Start a Pomodoro") {
          Stepper("\(length) minutes × 4", value: $length, in: 1...120)
          Text(
            "Five-minute breaks between rounds and a 15-minute break at the end. Only focused time counts."
          ).font(.caption)
          TextField("Find a task", text: $query)
          ForEach(
            w.visible.filter {
              !$0.trashed && $0.completed == nil && $0.canceled == nil && $0.focusStart == nil
                && (query.isEmpty || $0.name.localizedCaseInsensitiveContains(query))
            }
          ) { row in
            Button(row.name, systemImage: "play.circle") {
              w.change([row], "focus", .number(length))
            }
          }
        }
        if let error = w.error { Text(error).foregroundStyle(.red) }
      }
    }
  }
  struct PriorityMatrix: View {
    @ObservedObject var w: TaskList
    let open: (Todo) -> Void
    private let headings = ["Do first", "Schedule", "Delegate", "Reconsider"]
    private let colors: [Color] = [.red, .blue, .orange, .secondary]
    var body: some View {
      let visible = Set(w.visible.map(\.id))
      ScrollView {
        Text(
          "Urgent tasks are due by tonight. Pinned tasks and medium or high priorities count as important."
        ).font(.caption).foregroundStyle(.secondary)
        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: 2),
          alignment: .leading, spacing: 12
        ) {
          ForEach(w.plan.matrix.indices, id: \.self) { i in
            let ids = w.plan.matrix[i].filter(visible.contains)
            VStack(alignment: .leading, spacing: 12) {
              Text(headings[i]).bold().foregroundStyle(colors[i])
              if ids.isEmpty { Text("No tasks").foregroundStyle(.secondary) }
              ForEach(ids, id: \.self) { id in
                if let task = w.item(id) {
                  Button {
                    open(task)
                  } label: {
                    Text(task.name).multilineTextAlignment(.leading)
                  }
                  .buttonStyle(.plain)
                  .contextMenu {
                    Button("Complete") { w.toggle(task) }
                    Button(task.pinned ? "Unpin" : "Pin") {
                      w.binding(task, \.pinned).wrappedValue.toggle()
                    }
                    Button("Due today") { w.change([task], "deadline", .date(.now)) }
                    Button("Clear deadline") { w.change([task], "deadline") }
                  }
                }
              }
            }.padding(12).frame(maxWidth: .infinity, minHeight: 165, alignment: .topLeading)
              .background(colors[i].opacity(0.08), in: .rect(cornerRadius: 14))
          }
        }
      }
    }
  }
  struct TickTickImport: View {
    struct Preview: Decodable {
      struct Item: Decodable {
        let title, body: String
        let planned, date, completed: Date?
        let priority, parent: Int?
        let closed: Bool
      }
      let rows: [Item]
      let skipped: Int
    }
    @ObservedObject var w: TaskList
    @ProductivityState private var source = ""
    @ProductivityState private var zone = ""
    @ProductivityState private var preview: Preview?
    @ProductivityState private var choosing = false
    @ProductivityState private var message: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
      List {
        Button("Choose TickTick backup CSV") { choosing = true }
        if let message { Text(message).foregroundStyle(.red) }
        if let preview {
          Text("\(preview.rows.count) tasks · \(preview.skipped) notes or empty rows skipped")
          Text(
            "Creates new areas, projects and tags. Original repeat and alert text stays in the description. Unsupported patterns remain text. Missing completion dates use the import date."
          ).font(.caption)
          Button("Import \(preview.rows.count) tasks") {
            do {
              var request = try Storage.Request(.tasks, "importTickTick")
              request.body = source
              request.parseZone = zone
              request.now = Date()
              _ = try Storage.perform(request, as: String.self)
              notify_post(Kind.tasks.scheme + ".changed")
              w.reload()
              dismiss()
            } catch { message = error.localizedDescription }
          }.disabled(w.hasDrafts)
          ForEach(preview.rows.indices, id: \.self) { i in Text(preview.rows[i].title) }
        }
      }.fileImporter(
        isPresented: $choosing, allowedContentTypes: [.commaSeparatedText, .plainText]
      ) { result in
        do {
          let url = try result.get()
          let scope = url.startAccessingSecurityScopedResource()
          defer { if scope { url.stopAccessingSecurityScopedResource() } }
          let text = try String(contentsOf: url, encoding: .utf8)
          zone = TimeZone.current.identifier
          preview = try compute(["action": "tickTick", "body": text, "zone": zone])
          source = text
          message = nil
        } catch {
          preview = nil
          message = error.localizedDescription
        }
      }
    }
  }
#endif

#if JOURNAL
  struct JournalTracking: View {
    struct Report: Decodable {
      struct Habit: Decodable {
        let name: String
        let week: [Bool]
        let done: Bool
        let streak, total: Int
      }
      struct Milestone: Decodable, Identifiable {
        let id: UUID
        let days: Int
      }
      var habits = [Habit]()
      var dates = [Milestone]()
    }
    @ObservedObject var w: Diary
    @ProductivityState private var title = ""
    @ProductivityState private var mode = "habit"
    @ProductivityState private var date = Date()
    @ProductivityState private var report = Report()
    @ProductivityState private var issue: String?
    @Environment(\.scenePhase) private var phase
    private var entries: [Entry] {
      w.items.filter {
        !$0.trashed && $0.tracking != nil && (w.journalID == nil || $0.collectionID == w.journalID)
      }
    }
    func refresh() {
      let f = DateFormatter()
      f.locale = Locale(identifier: "en_US_POSIX")
      f.calendar = Calendar(identifier: .gregorian)
      f.dateFormat = "yyyy-MM-dd"
      let rows = entries.map {
        [
          "day": f.string(from: $0.date), "id": $0.id.uuidString, "tracking": $0.tracking ?? "",
          "name": $0.body,
        ]
      }
      do {
        report = try compute(["action": "tracking", "today": f.string(from: Date()), "rows": rows])
        issue = nil
      } catch { issue = error.localizedDescription }
    }
    func add(_ name: String, _ kind: String, _ day: Date) {
      let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !clean.isEmpty else { return }
      if kind == "habit",
        entries.contains(where: {
          $0.tracking == kind && $0.body == clean
            && Calendar.current.isDate($0.date, inSameDayAs: day)
        })
      {
        issue = "Already logged on that day."
        return
      }
      w.save(Entry(date: day, tracking: kind, body: clean, collectionID: w.journalID))
      if w.error == nil {
        title = ""
        refresh()
      }
    }
    var body: some View {
      List {
        Section("Add a journal entry") {
          Picker("Track", selection: $mode) {
            Text("Habit check-in").tag("habit")
            Text("Countdown").tag("countdown")
            Text("Anniversary").tag("annual")
          }
          TextField("Name", text: $title)
          DatePicker("Date", selection: $date, displayedComponents: .date)
          Button("Save") { add(title, mode, date) }
            .disabled(
              title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || (mode == "habit" && date > Date() && !Calendar.current.isDateInToday(date)))
          if let issue = issue ?? w.error { Text(issue).foregroundStyle(.red) }
        }
        Section("Last seven days") {
          ForEach(report.habits, id: \.name) { habit in
            HStack {
              VStack(alignment: .leading) {
                Text(habit.name).font(.headline)
                HStack {
                  ForEach(0..<7, id: \.self) { i in
                    Circle().fill(habit.week[i] ? Color.accentColor : Color.secondary.opacity(0.2))
                      .frame(width: 12, height: 12)
                  }
                }.accessibilityLabel("\(habit.week.filter { $0 }.count) of seven days")
                Text("\(habit.streak) day streak · \(habit.total) days total").font(.caption)
              }
              Spacer()
              Button(habit.done ? "Logged" : "Log today") { add(habit.name, "habit", Date()) }
                .disabled(habit.done)
            }
          }
        }
        Section("Important dates") {
          ForEach(report.dates) { item in
            if let entry = w.item(item.id) {
              LabeledContent(
                entry.body,
                value: item.days == 0
                  ? "Today" : item.days > 0 ? "In \(item.days) days" : "\(-item.days) days ago")
            }
          }
        }
      }.navigationTitle("Habits and dates").onAppear { refresh() }
        .onChange(of: w.items) { refresh() }.onChange(of: phase) { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
          refresh()
        }
    }
  }
#endif

#if TASKS && os(iOS)
  import ActivityKit
  @MainActor enum FocusActivity {
    static func sync(_ phases: [UUID: [FocusPhase]]) {
      let current = Activity<HaruFocusAttributes>.activities
      for activity in current {
        if let rounds = phases[activity.attributes.taskID],
          rounds.first?.start == activity.attributes.started,
          let end = rounds.last?.end, end > Date()
        {
          continue
        }
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
      }
      guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
      for (id, rounds) in phases {
        guard let start = rounds.first?.start, let end = rounds.last?.end, end > Date(),
          !current.contains(where: { $0.attributes.taskID == id && $0.attributes.started == start })
        else { continue }
        let content = ActivityContent(
          state: HaruFocusAttributes.ContentState(boundaries: rounds.map(\.end)), staleDate: end)
        _ = try? Activity.request(
          attributes: HaruFocusAttributes(taskID: id, started: start), content: content,
          pushType: nil)
      }
    }
  }
#endif
