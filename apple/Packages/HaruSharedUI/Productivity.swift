import SwiftUI
import UniformTypeIdentifiers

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
  struct FocusSessions: View {
    @ObservedObject var w: TaskList
    var body: some View {
      TaskFocusView(w: w)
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
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // Only the entered quadrant needs a new row. Keep the source mounted
    // until the move is accepted, and ignore unrelated drag proposals.
    private struct MatrixTarget<Content: View>: View {
      let target: DropProposal
      @ViewBuilder let content: ([UUID]?) -> Content
      @ProductivityState private var hover: [UUID]?

      var body: some View {
        let drag = DragSessionCoordinator.shared
        content(hover)
          .onReceive(drag.$proposal.combineLatest(drag.$activeTaskIDs)) { proposal, ids in
            let next = proposal == target ? ids : nil
            if hover != next { hover = next }
          }
      }
    }

    private func projected(_ base: [[Todo]], target: Int, ids: [UUID], committed: Bool) -> [[Todo]] {
      var rows = base
      guard rows.indices.contains(target) else { return rows }
      let moving = Set(ids)
      var additions = [UUID: Todo]()
      for source in rows.indices where source != target {
        for var row in rows[source] where moving.contains(row.id) {
          if source % 2 != target % 2 { row.date = target.isMultiple(of: 2) ? .now : nil }
          additions[row.id] = row
        }
        if committed { rows[source].removeAll { moving.contains($0.id) } }
      }
      rows[target].append(contentsOf: ids.compactMap { additions[$0] })
      return rows
    }

    var body: some View {
      let base = w.matrixRows()
      let quadrants = pendingMatrix.map { projected(base, target: $0.target, ids: $0.ids, committed: true) } ?? base
      GeometryReader { size in
        let width = size.size.width - inspectorInset - margin * 2
        let count = width < 310 || typeSize.isAccessibilitySize ? 1 : 2
        ScrollView {
          LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), alignment: .topLeading), count: count),
            spacing: 12
          ) {
            ForEach(quadrants.indices, id: \.self) { index in
              let target = DropProposal.containerHighlight(targetID: "matrix-\(index)")
              MatrixTarget(target: target) { hover in
                let tasks = pendingMatrix == nil && hover?.isEmpty == false
                  ? projected(base, target: index, ids: hover ?? [], committed: false)[index]
                  : quadrants[index]
                quadrant(index, tasks: tasks, compact: count == 2 && width < 520,
                  target: target, highlighted: hover?.isEmpty == true)
              }
            }
          }.padding(2)
            .padding(.horizontal, margin)
            .padding(.trailing, inspectorInset)
        }
      }
    }

    private func quadrant(_ i: Int, tasks: [Todo], compact: Bool,
      target: DropProposal, highlighted: Bool) -> some View {
      return LazyVStack(alignment: .leading, spacing: 8) {
        HStack {
          if !compact { Circle().fill(colors[i]).frame(width: 9, height: 9) }
          Text(headings[i]).font(compact ? .subheadline.bold() : .headline).foregroundStyle(
            compact ? colors[i] : Color.primary)
          Text(tasks.count, format: .number).foregroundStyle(.secondary)
          Spacer()
          if w.canCapture {
            Button {
              let ctx = TaskCreationContext(
                origin: .listGroup,
                projectId: w.group.isEmpty ? nil : w.group,
                priority: i < 2 ? 2 : 1
              )
              w.openComposer(ctx)
              if i.isMultiple(of: 2) {
                w.composer.setDeadline(.now)
              }
            } label: {
              Image(systemName: "plus").frame(width: 32, height: 32)
            }
            .haruTooltip("Add to " + headings[i]).accessibilityLabel("Add to " + headings[i])
          }
        }
        Text(
          compact
            ? [
              "Important · Due", "Important · Later", "Low priority · Due", "Low priority · Later",
            ][i]
            : rules[i]
        )
        .font(.caption).foregroundStyle(.secondary)
        ForEach(tasks) { task in
          HStack(alignment: .firstTextBaseline, spacing: compact ? 5 : 8) {
            TaskRowSymbol(name: "circle", label: "Complete " + task.name, size: 16,
              tint: HaruColors.secondaryTone(opacity: 0.65)) { w.toggle(task) }
              .haruTooltip("Complete " + task.name)
            PhoneMatrixRow(w: w, task: task, compact: compact, open: open)
              .alignmentGuide(.firstTextBaseline) { dimensions in
                min(dimensions.height, UIFont.preferredFont(forTextStyle: compact ? .subheadline : .body).ascender)
              }
            .haruTooltip(task.name)
            .haruContextMenu { taskActions(task, in: i) }
            if !compact {
              HaruActionPopover {
                taskActions(task, in: i)
              } label: {
                Image(systemName: "ellipsis").frame(width: 28, height: 32)
              }
              .haruTooltip("Move or edit " + task.name).fixedSize()
                .accessibilityLabel("Move or edit " + task.name)
            }
          }
          .padding(.vertical, 4)
          .contentShape(Rectangle())
          .haruDraggable(
            payload: { dragRows(task).map(\.referenceText).joined(separator: "\n") },
            onBegin: { drag.beginTaskDrag(ids: dragRows(task).map(\.id)) },
            onEnd: { drag.endDrag(committed: $0) }
          ) {
            TaskRowDragPreview(row: task, count: dragRows(task).count, width: 240)
          }
        }
        if tasks.isEmpty {
          Text("No tasks").foregroundStyle(.secondary).padding(.vertical)
        }
      }.buttonStyle(.plain).padding(compact ? 10 : 14)
        .frame(maxWidth: .infinity, minHeight: compact ? 130 : 156, alignment: .topLeading)
        .background(Paper(sidebar: true), in: .rect(cornerRadius: 12))
        .contentShape(Rectangle())
        .overlay {
          RoundedRectangle(cornerRadius: 12)
            .strokeBorder(highlighted ? HaruColors.accent : HaruColors.primaryTone(opacity: 0.07),
              lineWidth: highlighted ? 2 : 0.75)
            .allowsHitTesting(false)
        }
        .animation(reduceMotion || !highlighted ? nil : DragDropTuning.displacementSpring, value: highlighted)
        .onDrop(
          of: [.plainText, .utf8PlainText, .text, .url],
          delegate: SpatialStringDropDelegate(
            onEntered: { _ in _ = updateTarget(target, quadrant: i) },
            onUpdated: { _ in updateTarget(target, quadrant: i) },
            onExited: { drag.clearProposalIfMatching { $0 == target } },
            onPerform: { values, _ in
              let committed = move(w.droppedTasks(from: values), to: i)
              drag.endDrag(committed: committed)
              return committed
            }
          )
        )
    }

    private func dragRows(_ task: Todo) -> [Todo] {
      guard w.selecting, w.selection.contains(task.id) else { return [task] }
      return normalizeTaskSelection(w.visible.filter { w.selection.contains($0.id) }, all: w.tasksByID)
    }

    private func updateTarget(_ target: DropProposal, quadrant: Int)
      -> SpatialStringDropDelegate.DropProposalResult
    {
      if drag.isDragging && !drag.activeTaskIDs.contains(where: { !w.plan.matrix[quadrant].contains($0) }) {
        drag.clearProposalIfMatching { $0 == target }
        return .forbidden
      }
      drag.updateProposal(target)
      return .move
    }

    @ViewBuilder private func taskActions(_ task: Todo, in i: Int) -> some View {
      HaruButton(task.pinned ? "Unpin" : "Pin") {
        w.binding(task, \.pinned).wrappedValue.toggle()
      }
      HaruButton("Due today") { w.change([task], "deadline", .date(.now)) }
      HaruButton("Clear deadline") { w.change([task], "deadline") }
      Section("Move to") {
        ForEach(headings.indices, id: \.self) { j in
          if i != j { HaruButton(verbatim: headings[j]) { move([task], to: j) } }
        }
      }
    }
    @discardableResult
    func move(_ tasks: [Todo], to i: Int) -> Bool {
      guard headings.indices.contains(i), w.plan.matrix.indices.contains(i) else { return false }
      let visible = Set(w.visible.map(\.id))
      let eligible = Set(w.plan.matrix.indices.filter { $0 != i }.flatMap { w.plan.matrix[$0] })
      let moving = tasks.filter { visible.contains($0.id) && eligible.contains($0.id) }
      guard !moving.isEmpty, let end = Calendar.current.dateInterval(of: .day, for: .now)?.end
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
