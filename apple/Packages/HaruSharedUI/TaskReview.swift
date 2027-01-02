#if TASKS
  import SwiftUI


  // Only the document reserves this space. The scroll viewport and controls span the pane.
  extension EnvironmentValues {
    @Entry var taskInspectorInset: CGFloat = 0
  }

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

  #if os(iOS)
  struct TaskDisplayButton: View {
    @ObservedObject var w: TaskList
    @SwiftUI.State private var showing = false

    var body: some View {
      Button { showing.toggle() } label: {
        Label("Display", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
          .haruToolPill(active: showing, tint: Kind.tasks.tint)
      }
      .buttonStyle(.plain)
      .haruTooltip(command: .display)
      .haruAnchoredPopover(id: "tasks-display", isPresented: $showing) {
          ViewThatFits(in: .vertical) {
            TaskDisplayPopover(w: w).fixedSize(horizontal: false, vertical: true)
            ScrollView { TaskDisplayPopover(w: w) }
          }
      }
    }
  }

  struct TaskDisplayPopover: View {
    @ObservedObject var w: TaskList

    var body: some View {
      let configuration = TaskDisplayConfiguration(w)
      let segments = configuration.layouts.map { layout in
        HaruSegmentedControl<TaskLayout>.Segment(layout, title: layout.rawValue, systemImage: layout.icon)
      }
      VStack(alignment: .leading, spacing: HaruMetrics.Display.sectionSpacing) {
        HaruSegmentedControl(segments: segments, selection: $w.layout, expand: true, iconOnly: true)
          .accessibilityElement(children: .contain)
          .accessibilityLabel("Layout")
        if !configuration.rows.isEmpty {
          VStack(spacing: configuration.layout == .timeline ? 10 : HaruMetrics.Display.rowSpacing) {
            ForEach(configuration.rows) { row in
              switch row {
              case .choice(let key, let label, let selection, let options):
                HStack {
                  Text(label).font(HaruTypography.compactControl).accessibilityHidden(true)
                  Spacer(minLength: 8)
                  HaruSelect(label: label, selection: selection,
                    options: options.map { HaruSelectionOption(id: $0.action, title: $0.title) },
                    variant: configuration.layout == .timeline ? .subtle : .inline, scale: .compact,
                    popoverID: "tasks-display-" + key.rawValue, allowNesting: true,
                    onSelect: { w.applyDisplay($0) })
                }
              case .toggle(let key, let label, let value):
                Toggle(label, isOn: Binding(get: { value }, set: { w.applyDisplay(.toggle(key, $0)) }))
                  .toggleStyle(HaruSwitchStyle(scale: .compact))
              }
            }
          }
        }
        ForEach(configuration.groups, id: \.keys) { group in
          SubtaskPropertyVisibility(title: LocalizedStringKey(group.title),
            selection: configuration.layout == .list ? $w.listProperties : $w.boardProperties, keys: group.keys)
        }
      }
      .padding(15)
      .frame(width: 316)
    }
  }
  #endif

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
  private final class ReviewState: ObservableObject {
    @Published var date = Date()
    @Published var result = TaskReport()
  }
  #if os(iOS)
  struct TaskLayouts<ListContent: View>: View {
    let w: TaskList
    let layout: TaskLayout
    @State private var visited = Set<TaskLayout>()
    @ViewBuilder let list: () -> ListContent
    let navigate: (Todo) -> Void
    @ViewBuilder private func surface<Content: View>(
      _ mode: TaskLayout, @ViewBuilder content: () -> Content
    ) -> some View {
      if layout == mode || visited.contains(mode) {
        content()
          .opacity(layout == mode ? 1 : 0)
          .allowsHitTesting(layout == mode)
          .accessibilityHidden(layout != mode)
          .animation(nil, value: layout)
      }
    }
    @ViewBuilder private var contents: some View {
        ZStack(alignment: .topLeading) {
          surface(.list) { list() }
          surface(.board) {
            VStack(alignment: .leading, spacing: 12) {
              TaskBoard(w: w, open: navigate, embedded: true)
            }.padding(.horizontal)
          }
          surface(.matrix) {
            VStack(alignment: .leading, spacing: 12) {
              PriorityMatrix(w: w, open: navigate)
            }.padding(.horizontal)
          }
        }
    }

    var body: some View {
      contents
      .task(id: w.rowsRevision) {
        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        await w.prepareBoard()
      }
      .onChange(of: layout, initial: true) {
        if !visited.contains(layout) { visited.insert(layout) }
      }
      .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
        visited = [layout]
        w.releaseLayoutCaches()
      }
    }
  }
  #endif

  struct TaskReview: View {
    @ObservedObject var w: TaskList
    let mode: ReviewView
    var matrixMargin: CGFloat = 0
    var embeddedOpen: ((Todo) -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state = ReviewState()
    var body: some View {
      if embeddedOpen != nil {
        content
      } else {
        NavigationStack {
          content.padding().navigationTitle(mode.rawValue)
            .toolbar { HaruButton("Done") { dismiss() } }
        }
        #if os(macOS)
          .frame(
            minWidth: 640, idealWidth: mode == .dependencies ? 940 : 760, minHeight: 440,
            idealHeight: 610)
        #endif
      }
    }
    private var content: some View {
      Group {
        switch mode {
        #if os(iOS)
        case .matrix: PriorityMatrix(w: w, open: open, margin: matrixMargin)
        #else
        case .matrix: EmptyView().onAppear { dismiss(); w.layout = .matrix }
        #endif
        case .focus: FocusSessions(w: w)
        case .migrate: TickTickImport(w: w)
        case .review:
          week.onAppear { load() }
            .onChange(of: state.date) { load() }
            .onChange(of: w.rowsRevision) { load() }
            .onChange(of: w.visible.map(\.id)) { load() }
        case .timeline:
          TaskSchedule(w: w, open: open)
        #if os(iOS)
        case .board: TaskBoard(w: w, open: open)
        #else
        case .board: EmptyView().onAppear { dismiss(); w.layout = .board }
        #endif
        case .dependencies:
          HaruGraphView(w: w, projection: w.graphFocus == nil ? .dependencies : .all,
                        focus: w.graphFocus, embeddedOpen: embeddedOpen)
            .id(w.graphFocus)
        }
      }
    }
    func load() {
      guard mode == .review else { return }
      do {
        state.result = try TaskAccess.report(day: state.date, visible: w.visible.map(\.id))
      } catch { w.error = error.localizedDescription }
    }
    func open(_ task: Todo) {
      if let embeddedOpen {
        embeddedOpen(task)
        return
      }
      dismiss()
      w.jump(task)
    }
    @ViewBuilder func row(_ id: UUID) -> some View {
      if let task = w.item(id) {
        RecordAction(title: task.name) { open(task) }
      }
    }
    var week: some View {
      List {
        HaruPropertyRow(label: "Week containing", labelWidth: 120) {
          HaruDatePicker(
            label: "Week containing",
            date: state.date,
            variant: .subtle,
            scale: .compact,
            popoverID: "review-week-date"
          ) { state.date = $0 }
        }
        Text(
          "\(state.result.count) completions · "
            + Duration.seconds(state.result.focus).formatted(.time(pattern: .hourMinuteSecond))
            + " focused")
        LabeledContent("Estimated work", value: formatTaskDuration(state.result.estimates ?? 0))
        LabeledContent("Time reserved", value: formatTaskDuration(Int((state.result.reserved ?? 0) / 60)))
        if let ongoing = state.result.ongoing, ongoing > 0 {
          LabeledContent("Ongoing estimates", value: formatTaskDuration(ongoing))
        }
        LabeledContent("Focus sessions", value: String(state.result.sessionCount))
        LabeledContent(
          "Longest focus interval",
          value: Duration.seconds(state.result.longest).formatted(.time(pattern: .hourMinuteSecond))
        )
        LabeledContent("Skipped occurrences", value: String(state.result.skips))
        if let info = state.result.insights?[""] { TaskInsights(info: info) }
        Section("Completed") { ForEach(state.result.done, id: \.self) { row($0) } }
        Section("Scheduled tasks") { ForEach(state.result.planned, id: \.self) { row($0) } }
      }
    }
  }

  struct SessionHistory: View {
    @ObservedObject var w: TaskList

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

    var body: some View {
      let groups = groupedSessions
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 16) {
          if groups.isEmpty {
            Text("No recorded focus sessions")
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, alignment: .center)
              .padding(.top, 40)
          }
          ForEach(groups) { group in
            VStack(alignment: .leading, spacing: 6) {
              HStack {
                Text(group.label)
                  .font(.system(size: 13, weight: .semibold))
                  .foregroundStyle(.primary.opacity(0.86))
                Spacer()
                Text(formatMinutes(group.totalMinutes))
                  .font(.system(size: 12, weight: .medium).monospacedDigit())
                  .foregroundStyle(.secondary)
              }
              .padding(.horizontal, 8)
              ForEach(group.entries) { entry in
                let mins = max(1, Int(entry.end.timeIntervalSince(entry.start) / 60))
                Button {
                  if let taskID = entry.taskID { w.selected = taskID }
                } label: {
                  HStack(spacing: 10) {
                    Image(systemName: "timer")
                      .font(.system(size: 12))
                      .foregroundStyle(Kind.tasks.tint)
                    VStack(alignment: .leading, spacing: 2) {
                      Text(entry.title)
                        .font(.system(size: 13.5))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                      if let listName = entry.listName, !listName.isEmpty {
                        Text(listName)
                          .font(.caption)
                          .foregroundStyle(.secondary)
                          .lineLimit(1)
                      }
                    }
                    Spacer()
                    Text("\(entry.start.formatted(date: .omitted, time: .shortened)) – \(entry.end.formatted(date: .omitted, time: .shortened))")
                      .font(.caption.monospacedDigit())
                      .foregroundStyle(.tertiary)
                    Text(formatMinutes(mins))
                      .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                      .foregroundStyle(.secondary)
                      .frame(minWidth: 36, alignment: .trailing)
                  }
                  .padding(.horizontal, 10)
                  .padding(.vertical, 7)
                  .background(HaruColors.primaryTone(opacity: 0.035), in: RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(entry.taskID == nil)
              }
            }
          }
        }
        .padding(20)
      }
    }
  }
#endif
