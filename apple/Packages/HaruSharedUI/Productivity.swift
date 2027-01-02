import SwiftUI
import UniformTypeIdentifiers
#if os(iOS)
  import UIKit
#endif

private typealias ProductivityState<T> = SwiftUI.State<T>

private func compute<R: Decodable>(_ operation: HaruOperation) throws -> R {
  let output = try haruExecute(operation: operation, context: nil, key: nil)
  return try JSONDecoder().decode(R.self, from: output)
}

#if TASKS
  struct FocusPhase: Codable, Hashable {
    let start, end: Date
    let work: Bool
    let round: Int
    static func plan(_ task: Todo) throws -> [Self] {
      guard let at = task.focusStart else { return [] }
      return try plan(start: at, rounds: task.pomodoro, countdown: task.countdownMinutes)
    }
    static func plan(start at: Date, rounds: Int?, countdown: Int?) throws -> [Self] {
      if let countdown {
        return [Self(start: at, end: at.addingTimeInterval(Double(countdown) * 60), work: true, round: 1)]
      }
      guard let minutes = rounds else { return [] }
      return try compute(
        .focusPhases(start: at.timeIntervalSinceReferenceDate, minutes: UInt32(clamping: minutes)))
    }
  }

  struct FocusLabel: View {
    @ObservedObject var w: TaskList

    var body: some View {
      HStack(spacing: 4) {
        Image(systemName: w.focusPausedAt == nil ? "timer" : "pause.circle")
        if let task = w.activeFocusTask, let start = task.focusStart {
          clock(start, (try? FocusPhase.plan(task)) ?? [])
        } else if let session = w.standaloneFocus {
          clock(session.start, session.phases)
        }
      }
      .foregroundStyle(Kind.tasks.tint)
    }

    private func clock(_ start: Date, _ phases: [FocusPhase]) -> some View {
      FocusClock(start: start, phases: phases, pausedAt: w.focusPausedAt)
    }
  }

  // MenuBarExtra renders its label outside the normal window update cycle.
  // A TimelineView there can continuously invalidate the AppKit status button.
  private struct FocusClock: View {
    let start: Date
    let phases: [FocusPhase]
    let pausedAt: Date?
    @SwiftUI.State private var tick = Date()

    var body: some View {
      let now = pausedAt ?? tick
      let deadline = phases.first { $0.end > now }?.end ?? phases.last?.end
      let seconds = max(0, Int(deadline?.timeIntervalSince(now).rounded(.up) ?? now.timeIntervalSince(start)))
      Text(String(format: "%02d:%02d", seconds / 60, seconds % 60))
        .monospacedDigit().lineLimit(1).frame(width: 58)
        .task(id: pausedAt) {
          guard pausedAt == nil else { return }
          while !Task.isCancelled {
            tick = Date()
            try? await Task.sleep(for: .seconds(1))
          }
        }
    }
  }

  struct FocusSessions: View {
    @ObservedObject var w: TaskList
    var body: some View {
      TaskFocusView(w: w, target: w.requestedFocusTask)
        .onDisappear { w.focusRequest = nil }
        .onChange(of: w.hasActiveFocus) {
          if !w.hasActiveFocus { w.review = nil }
        }
    }
  }
  #if os(iOS)
  struct PriorityMatrix: View {
    @Environment(\.taskInspectorInset) private var inspectorInset
    @ObservedObject var w: TaskList
    let open: (Todo) -> Void
    var margin: CGFloat = 0
    private let headings = ["Do first", "Schedule", "Delegate", "Reconsider"]
    private let rules = [
      "Important · Due today or earlier", "Important · Later or undated",
      "Lower priority · Due today or earlier", "Lower priority · Later or undated",
    ]
    private let colors: [Color] = [
      HaruColors.priorityHigh, HaruColors.priorityLow,
      HaruColors.priorityMedium, HaruColors.statusNeutral,
    ]
    @SwiftUI.State private var pendingMatrix: (target: Int, ids: [UUID])?
    private var drag: DragSessionCoordinator { .shared }
    private var dragScope: DropPresentationID {
      DropPresentationID(paneID: ObjectIdentifier(w), surface: "matrix")
    }
    @Environment(\.dynamicTypeSize) private var typeSize
    @ProductivityState private var hovered: Int?
    @ProductivityState private var suppressed = Set<UUID>()

    var body: some View {
      let base = w.matrixRows()
      let quadrants = pendingMatrix.map { w.projectedMatrix(base, target: $0.target, ids: $0.ids) } ?? base
      GeometryReader { size in
        let width = size.size.width - inspectorInset - margin * 2
        let count = width < 310 || typeSize.isAccessibilitySize ? 1 : 2
        viewport(quadrants, columns: count, compact: count == 2 && width < 520)
          .padding(2)
          .padding(.horizontal, margin)
          .padding(.trailing, inspectorInset)
      }
      .onReceive(drag.$stateRevision) { _ in
        let next = drag.suppressedSourceTaskIDs(in: dragScope)
        if suppressed != next { suppressed = next }
        if !drag.isDragging { hovered = nil }
      }
    }

    private func viewport(_ quadrants: [[Todo]], columns: Int, compact: Bool) -> some View {
      typealias Item = PhoneMatrixViewport.Item
      let hidden = pendingMatrix == nil ? suppressed : []
      let incoming = pendingMatrix == nil ? drag.activeTaskIDs : []
      var sections = [[Item]]()
      var records = [UUID: (Int, Todo)]()
      var counts = [Int]()
      for (index, tasks) in quadrants.enumerated() {
        var items = [Item.header(index)]
        var count = 0
        for task in tasks {
          records[task.id] = (index, task)
          items.append(.task(task.id))
          if !hidden.contains(task.id) { count += 1 }
        }
        if hovered == index && !incoming.isEmpty {
          let position = w.matrixInsertionIndex(for: incoming, into: tasks)
          items.insert(.gap(index), at: position + 1)
          count += incoming.count
        }
        sections.append(items)
        counts.append(count)
      }
      return PhoneMatrixViewport(sections: sections, columns: columns, compact: compact,
        highlighted: hovered, content: { item, reused in
          switch item {
          case .header(let index):
            let header = reused as? PhoneTaskHeader ?? PhoneTaskHeader()
            header.title.text = headings[index]
            header.title.font = .preferredFont(forTextStyle: compact ? .subheadline : .headline)
            let color = UIColor(colors[index])
            header.title.textColor = compact ? color : .label
            header.icon.isHidden = compact
            header.icon.image = UIImage(systemName: "circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 9))
            header.icon.tintColor = color
            header.count.text = counts[index].formatted()
            header.subtitle.isHidden = false
            header.subtitle.text = compact
              ? ["Important · Due", "Important · Later", "Low priority · Due", "Low priority · Later"][index]
              : rules[index]
            header.empty.isHidden = counts[index] != 0
            header.add.isHidden = !w.canCapture
            header.add.accessibilityLabel = "Add to " + headings[index]
            header.addAction = {
              w.openComposer(TaskCreationContext(origin: .listGroup,
                projectId: w.group.isEmpty ? nil : w.group, priority: index < 2 ? 2 : 1))
              if index.isMultiple(of: 2) { w.composer.setTaskDate(TaskDate(.now)) }
            }
            return header
          case .task(let id):
            guard let (index, task) = records[id] else { return UIView() }
            let row = reused as? PhoneMatrixRow ?? PhoneMatrixRow()
            row.menu = { taskActions(task, in: index) }
            row.dragRows = { dragRows(task) }
            row.scope = dragScope
            row.suppressed = hidden.contains(id)
            row.update(w: w, task: task, compact: compact, open: open)
            return row
          case .gap:
            let gap = reused as? PhoneTaskGap ?? PhoneTaskGap()
            gap.height = max(compact ? 28 : 40, drag.draggedItemHeight ?? (compact ? 36 : 52))
            return gap
          }
        }, hover: { index in
          if let index, hovered == index { return true }
          if let previous = hovered {
            drag.clearProposalIfMatching(from: dragScope) { $0 == .containerHighlight(targetID: "matrix-\(previous)") }
            hovered = nil
          }
          guard let index, !drag.isDragging || w.canMoveToMatrix(drag.activeTaskIDs, to: index) else { return false }
          drag.updateProposal(.containerHighlight(targetID: "matrix-\(index)"), from: dragScope)
          hovered = index
          return true
        }, drop: { index, values in
          let committed = move(w.droppedTasks(from: values), to: index)
          if drag.localPayload == nil { drag.endDrag(committed: committed) }
          return committed
        })
    }

    private func dragRows(_ task: Todo) -> [Todo] {
      guard w.selecting, w.selection.contains(task.id) else { return [task] }
      return normalizeTaskSelection(w.visible.filter { w.selection.contains($0.id) }, all: w.tasksByID)
    }

    private func taskActions(_ task: Todo, in i: Int) -> UIMenu {
      let destinations = headings.indices.filter { $0 != i }.map { j in
        UIAction(title: headings[j]) { _ in move([task], to: j) }
      }
      return UIMenu(children: [
        UIAction(title: task.pinned ? String(localized: "Unpin") : String(localized: "Pin")) { _ in
          w.update(task.id) { $0.pinned.toggle() }
        },
        UIAction(title: String(localized: "Due today")) { _ in w.change([task], "deadline", .date(.now)) },
        UIAction(title: String(localized: "Clear deadline")) { _ in w.change([task], "deadline") },
        UIMenu(title: String(localized: "Move to"), children: destinations),
      ])
    }
    @discardableResult
    func move(_ tasks: [Todo], to i: Int) -> Bool {
      guard headings.indices.contains(i), w.plan.matrix.indices.contains(i) else { return false }
      let moving = tasks
      guard w.canMoveToMatrix(moving.map(\.id), to: i),
        let end = Calendar.current.dateInterval(of: .day, for: .now)?.end
      else { return false }
      var spec = TaskMoveSpec()
      spec.matrix = .init(quadrant: i, dayEnd: end)
      guard w.commitTaskDrop(moving, spec: spec, toastDestination: headings[i],
        finish: { _ in pendingMatrix = nil }) else { return false }
      pendingMatrix = (i, moving.map(\.id))
      return true
    }
  }
  #endif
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
        HaruButton("Choose TickTick backup CSV") { choosing = true }
        if let message { Text(message).foregroundStyle(HaruColors.validationError) }
        if let preview {
          Text("\(preview.rows.count) tasks · \(preview.skipped) notes or empty rows skipped")
          Text(
            "Creates new areas, projects and labels. Original repeat and alert text stays in the description. Unsupported patterns remain text. Missing completion dates use the import date."
          ).font(.caption)
          HaruButton("Import \(preview.rows.count) tasks") {
            do {
              let request = try Storage.Request(
                .tasks, .importTickTick(body: source, parseZone: zone), now: Date())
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
          preview = try compute(.tickTick(body: text, zone: zone))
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
        report = try compute(
          .tracking(rows: JSONEncoder().encode(rows), today: f.string(from: Date())))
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
          HaruPropertyRow(label: "Track", labelWidth: 72) {
            HaruSelect(
              label: "Track",
              selection: mode,
              options: [
                HaruSelectionOption(id: "habit", title: "Habit check-in", systemImage: "checkmark.circle"),
                HaruSelectionOption(id: "countdown", title: "Countdown", systemImage: "hourglass"),
                HaruSelectionOption(id: "annual", title: "Anniversary", systemImage: "sparkles"),
              ],
              variant: .subtle,
              scale: .compact,
              popoverID: "productivity-track-mode"
            ) { mode = $0 }
          }
          TextField("Name", text: $title)
          HaruPropertyRow(label: "Date", labelWidth: 72) {
            HaruDatePicker(
              label: "Date",
              date: date,
              variant: .subtle,
              scale: .compact,
              popoverID: "productivity-track-date",
              configuration: .journal
            ) { date = $0 }
          }
          HaruButton("Save") { add(title, mode, date) }
            .disabled(
              title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || (mode == "habit" && date > Date() && !Calendar.current.isDateInToday(date)))
          if let issue = issue ?? w.error { Text(issue).foregroundStyle(HaruColors.validationError) }
        }
        Section("Last seven days") {
          ForEach(report.habits, id: \.name) { habit in
            HStack {
              VStack(alignment: .leading) {
                Text(habit.name).font(.headline)
                HStack {
                  ForEach(0..<7, id: \.self) { i in
                    Circle().fill(habit.week[i] ? HaruColors.accent : HaruColors.secondaryTone(opacity: 0.2))
                      .frame(width: 12, height: 12)
                  }
                }.accessibilityLabel("\(habit.week.filter { $0 }.count) of seven days")
                Text("\(habit.streak) day streak · \(habit.total) days total").font(.caption)
              }
              Spacer()
              HaruButton(habit.done ? "Logged" : "Log today") { add(habit.name, "habit", Date()) }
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
