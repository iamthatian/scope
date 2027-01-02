#if TASKS
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

  enum TaskLayout: String, CaseIterable {
    case list = "List"
    case calendar = "Calendar"
    case board = "Board"
    case timeline = "Timeline"
    case matrix = "Matrix"
    case graph = "Graph"
    case projects = "Projects"
    case overview = "Overview"

    var icon: String {
      switch self {
      case .calendar: "calendar"
      case .list: "list.bullet"
      case .board: "rectangle.split.3x1"
      case .timeline: "calendar.day.timeline.left"
      case .matrix: "square.grid.2x2"
      case .graph: "arrow.triangle.branch"
      case .projects: "square.stack.3d.up"
      case .overview: "doc.text"
      }
    }

    var reviewMode: ReviewView? {
      switch self {
      case .board: .board
      case .timeline: .timeline
      case .matrix: .matrix
      case .graph: .dependencies
      case .list, .calendar, .overview, .projects: nil
      }
    }
  }

  enum ReviewView: String, CaseIterable, Identifiable {
    case matrix = "Eisenhower matrix"
    case focus = "Focus"
    case migrate = "Import TickTick"
    case timeline = "Timeline"
    case board = "Board"
    case review = "Weekly review"
    case dependencies = "Dependencies"
    var id: String { rawValue }
  }

final class TaskReview: TaskFormController {
  let w: TaskList
  let mode: ReviewView
  private let embeddedOpen: ((Todo) -> Void)?
  private var reportDate = Date()
  private var subscription: AnyCancellable?
  init(w: TaskList, mode: ReviewView, embeddedOpen: ((Todo) -> Void)? = nil) {
    self.w = w
    self.mode = mode
    self.embeddedOpen = embeddedOpen
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let w = self.w
    let open = embeddedOpen ?? { [weak self] row in self?.close(); w.jump(row) }
    #if os(macOS)
    let child: NSViewController?
    #else
    let child: UIViewController?
    #endif
    switch mode {
    case .review:
      super.loadView()
      report()
      subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.report() }
      child = nil
    case .migrate: child = TickTickImport(w: w)
    case .focus: child = TaskFocusView(w: w)
    #if os(macOS)
    case .timeline:
      view = ScheduleGrid(w: w, marks: w.timelineMarks(), unscheduled: w.scheduleRows.filter { $0.scheduledStart == nil }.count, open: open)
      child = nil
    case .dependencies:
      view = GraphSheet(w: w, focus: w.graphFocus, projection: w.graphFocus == nil ? .dependencies : .all)
      child = nil
    case .matrix:
      view = PriorityMatrix(w: w, open: open)
      child = nil
    case .board:
      let board = BoardRoot(w: w, open: open)
      board.update(open: open, active: true, style: BoardStyle(paper: HaruColors.surfaceBase))
      view = board
      child = nil
    #else
    case .matrix: child = PriorityMatrix(w: w, open: open)
    case .timeline: child = TaskSchedule(w: w, open: open)
    case .dependencies: child = GraphSheet(w: w, focus: w.graphFocus, projection: w.graphFocus == nil ? .dependencies : .all)
    case .board: child = TaskBoard(w: w, open: open, embedded: true)
    #endif
    }
    if let child {
      addChild(child)
      view = child.view
      #if os(iOS)
      child.didMove(toParent: self)
      #endif
    }
    preferredContentSize = CGSize(width: mode == .dependencies ? 940 : 760, height: 610)
  }

  private func report() {
    form.clear()
    form.label("Weekly review", heading: true)
    form.date(reportDate) { [weak self] date in self?.reportDate = date; self?.report() }
    form.button("Done") { [weak self] in self?.close() }
    do {
      let result = try TaskAccess.report(day: reportDate, visible: w.visible.map(\.id))
      form.label("\(result.count) completions · " + Duration.seconds(result.focus).formatted(.time(pattern: .hourMinuteSecond)) + " focused")
      form.label("Estimated work     " + formatTaskDuration(result.estimates ?? 0))
      form.label("Time reserved     " + formatTaskDuration(Int((result.reserved ?? 0) / 60)))
      if let ongoing = result.ongoing, ongoing > 0 { form.label("Ongoing estimates     " + formatTaskDuration(ongoing)) }
      form.label("Focus sessions     \(result.sessionCount)")
      form.label("Longest focus interval     " + Duration.seconds(result.longest).formatted(.time(pattern: .hourMinuteSecond)))
      form.label("Skipped occurrences     \(result.skips)")
      if let info = result.insights?[""] { form.append(TaskInsights(info: info)) }
      for (name, ids) in [("Completed", result.done), ("Scheduled tasks", result.planned)] {
        form.label(name, heading: true)
        for id in ids {
          if let row = w.item(id) { form.button(row.name) { [weak self] in self?.close(); self?.w.jump(row) } }
        }
      }
    } catch { form.label(error.localizedDescription) }
  }
}

#if os(macOS)
final class SessionHistory: NSScrollView {
  private let content: SessionRows
  init(w: TaskList) {
    content = SessionRows(w: w)
    super.init(frame: .zero)
    hasVerticalScroller = true
    drawsBackground = false
    documentView = content
  }
  required init?(coder: NSCoder) { nil }
  override func layout() {
    super.layout()
    content.frame.size.width = max(0, contentSize.width - 40)
    content.frame = CGRect(x: 20, y: 0, width: content.frame.width, height: content.fittingSize.height)
  }
}
#else
final class SessionHistory: TaskFormController {
  init(w: TaskList) {
    super.init(nibName: nil, bundle: nil)
    form.append(SessionRows(w: w))
  }
  required init?(coder: NSCoder) { nil }
}

final class TaskSchedule: UIViewController {
  private let grid: ScheduleGrid
  init(w: TaskList, open: @escaping (Todo) -> Void) {
    grid = ScheduleGrid(w: w, marks: w.timelineMarks(), unscheduled: w.scheduleRows.filter { $0.scheduledStart == nil }.count, open: open)
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }
  override func loadView() {
    addChild(grid)
    view = grid.view
    grid.didMove(toParent: self)
  }
}

final class TaskDisplayPopover: TaskFormController {
  let w: TaskList
  init(w: TaskList) {
    self.w = w
    super.init(nibName: nil, bundle: nil)
    refresh()
  }
  required init?(coder: NSCoder) { nil }
  private func refresh() {
    form.clear()
    let model = TaskDisplayConfiguration(w)
    let segments = UISegmentedControl(items: model.layouts.map { UIImage(systemName: $0.icon) as Any })
    segments.selectedSegmentIndex = model.layouts.firstIndex(of: model.layout) ?? 0
    segments.addAction(UIAction { [weak self, weak segments] _ in
      guard let segments, model.layouts.indices.contains(segments.selectedSegmentIndex) else { return }
      self?.w.applyDisplay(.layout(model.layouts[segments.selectedSegmentIndex]))
      self?.refresh()
    }, for: .valueChanged)
    form.append(segments)
    for row in model.rows {
      switch row {
      case .choice(_, let name, let selection, let options):
        form.label(name)
        form.choice(name, options.map(\.title), index: options.firstIndex { $0.action == selection } ?? 0) { [weak self] index in
          self?.w.applyDisplay(options[index].action)
          self?.refresh()
        }
      case .toggle(let key, let title, let on):
        form.button(title, on ? "checkmark.circle.fill" : "circle") { [weak self] in self?.w.applyDisplay(.toggle(key, !on)); self?.refresh() }
      }
    }
    for group in model.groups {
      form.label(group.title, heading: true)
      for key in group.keys {
        let on = model.properties.contains(key)
        form.button(key.title, on ? "checkmark.circle.fill" : "circle") { [weak self] in
          self?.w.applyDisplay(.property(model.layout, key, !on)); self?.refresh()
        }
      }
    }
  }
}
#endif

private final class SessionRows: TaskForm {
  private let w: TaskList
  init(w: TaskList) {
    self.w = w
    super.init()
    if groupedSessions.isEmpty { label("No recorded focus sessions") }
    for group in groupedSessions {
      label(group.label + "    " + formatMinutes(group.totalMinutes), heading: true)
      for session in group.entries {
        let start = session.start.formatted(date: .omitted, time: .shortened)
        let end = session.end.formatted(date: .omitted, time: .shortened)
        let title = session.title + "    " + start + " – " + end
        if let id = session.taskID { button(title, "timer") { w.selected = id } } else { label(title) }
      }
    }
  }
  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { fatalError("Programmatic history") }
  #endif
    private struct Entry: Identifiable {
      let id: String
      let taskID: UUID?
      let title: String
      let listName: String?
      let start: Date
      let end: Date
    }

    private struct DayGroup: Identifiable {
      let day: Date
      let label: String
      let entries: [Entry]
      var id: Date { day }
      var totalMinutes: Int {
        entries.reduce(0) { $0 + max(1, Int($1.end.timeIntervalSince($1.start) / 60)) }
      }
    }

    private var groupedSessions: [DayGroup] {
      let taskEntries: [Entry] = w.items
        .filter { !$0.trashed }
        .flatMap { task in
          let listName = task.collectionID.map { w.catalog.label($0) }
          return (task.sessions ?? []).enumerated().map { index, session in
            Entry(
              id: "task-\(task.id.uuidString)-\(index)-\(session.end.timeIntervalSinceReferenceDate)",
              taskID: task.id,
              title: task.name,
              listName: listName,
              start: session.start,
              end: session.end
            )
          }
        }
      let standaloneEntries: [Entry] = w.standaloneFocusHistory.map { record in
        Entry(
          id: "standalone-\(record.id.uuidString)",
          taskID: nil,
          title: String(localized: "Independent session"),
          listName: nil,
          start: record.start,
          end: record.end
        )
      }
      let all = (taskEntries + standaloneEntries).sorted { $0.end > $1.end }
      let cal = Calendar.current
      let byDay = Dictionary(grouping: all) { cal.startOfDay(for: $0.end) }
      return byDay.keys.sorted(by: >).map { day in
        let title: String
        if cal.isDateInToday(day) {
          title = String(localized: "Today")
        } else if cal.isDateInYesterday(day) {
          title = String(localized: "Yesterday")
        } else if cal.isDate(day, equalTo: Date(), toGranularity: .year) {
          title = day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        } else {
          title = day.formatted(.dateTime.weekday(.wide).month(.abbreviated).day().year())
        }
        return DayGroup(day: day, label: title, entries: byDay[day] ?? [])
      }
    }

    private func formatMinutes(_ minutes: Int) -> String {
      if minutes >= 60 {
        let h = minutes / 60
        let m = minutes % 60
        return m > 0 ? "\(h)h \(m)m" : "\(h)h"
      }
      return "\(minutes)m"
    }
}
#endif
