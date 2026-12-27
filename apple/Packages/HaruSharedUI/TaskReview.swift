#if TASKS
  import SwiftUI
  import Charts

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
    @Published var projects = false
    @Published var editing: CollectionRecord?

    @Published var result = TaskReport()
  }
  struct TaskReview: View {
    @ObservedObject var w: TaskList
    let mode: ReviewView
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state = ReviewState()
    var body: some View {
      NavigationStack {
        Group {
          switch mode {
          case .matrix: PriorityMatrix(w: w, open: open)
          case .focus: FocusSessions(w: w)
          case .migrate: TickTickImport(w: w)
          case .review: week
          case .timeline:
            VStack {
              Picker("Timeline", selection: $state.projects) {
                Text("Tasks").tag(false)
                Text("Projects").tag(true)
              }.pickerStyle(.segmented).labelsHidden()
              if state.projects { projectTimeline } else { timeline }
            }
          case .board: TaskBoard(w: w, open: open)
          case .dependencies: HaruGraphView(w: w, projection: .dependencies)
          }
        }.padding().navigationTitle(mode.rawValue)
          .sheet(item: $state.editing) { p in
            ProjectOverview(w: w, project: p, plan: p.planning ?? ProjectPlan())
          }
          .toolbar { Button("Done") { dismiss() } }
          .onChange(of: w.catalog.records) { load() }.onAppear { load() }.onChange(of: state.date) {
            load()
          }.onChange(of: w.items) { load() }
      }
      #if os(macOS)
        .frame(
          minWidth: 640, idealWidth: mode == .board || mode == .dependencies ? 940 : 700, minHeight: 440, idealHeight: 590)
      #endif
    }
    func load() {
      guard mode == .review || mode == .timeline else { return }
      do {
        state.result = try TaskAccess.report(day: state.date, visible: w.visible.map(\.id))
      } catch { w.error = error.localizedDescription }
    }
    func open(_ task: Todo) {
      dismiss()
      w.jump(task)
    }
    @ViewBuilder func row(_ id: UUID) -> some View {
      if let task = w.item(id) {
        Button {
          open(task)
        } label: {
          Text(task.name).frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(.plain)
      }
    }
    var week: some View {
      List {
        DatePicker("Week containing", selection: $state.date, displayedComponents: .date)
        Text(
          "\(state.result.count) completions · "
            + Duration.seconds(state.result.focus).formatted(.time(pattern: .hourMinuteSecond))
            + " focused")
        LabeledContent("Focus sessions", value: String(state.result.sessionCount))
        LabeledContent("Longest focus interval", value: Duration.seconds(state.result.longest).formatted(.time(pattern: .hourMinuteSecond)))
        LabeledContent("Skipped occurrences", value: String(state.result.skips))
        if let info = state.result.insights?[""] { TaskInsights(info: info) }
        Section("Completed") { ForEach(state.result.done, id: \.self) { row($0) } }
        Section("Planned or due") { ForEach(state.result.planned, id: \.self) { row($0) } }
      }
    }
    var projectTimeline: some View {
      let projects = w.catalog.groups(.project).sorted {
        ($0.planning?.start ?? Date.distantFuture) < ($1.planning?.start ?? Date.distantFuture)
      }
      return List {
        if projects.isEmpty { Text("Create a project to plan milestones and dependencies.") }
        Chart {
          ForEach(projects) { p in
            if let info = p.planning, let start = info.start ?? info.target,
              let end = info.target ?? info.start
            {
              BarMark(
                xStart: .value("Start", start), xEnd: .value("Target", end),
                y: .value("Project", p.name), height: .fixed(8)
              )
              .foregroundStyle(Kind.tasks.tint.opacity(0.5))
              PointMark(x: .value("Target", end), y: .value("Project", p.name))
              ForEach(info.milestones) { m in
                if let day = m.target {
                  PointMark(x: .value("Milestone", day), y: .value("Project", p.name)).symbol(
                    .diamond
                  ).foregroundStyle(.orange)
                }
              }
            }
          }
        }.frame(height: max(100, CGFloat(projects.count) * 42))
        ForEach(projects) { p in
          VStack(alignment: .leading, spacing: 6) {
            Button {
              state.editing = p
            } label: {
              HStack {
                Text(p.name).font(.headline)
                Spacer()
                Text(p.planning?.status ?? "Active").foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption)
              }
            }.buttonStyle(.plain)
            if let target = p.planning?.target {
              Text("Target  " + target.formatted(date: .abbreviated, time: .omitted)).font(.caption)
            }
            ForEach(p.planning?.requires ?? [], id: \.self) { key in
              Button {
                state.editing = projects.first { $0.id == key }
              } label: {
                Label("Depends on " + w.catalog.label(key), systemImage: "arrow.turn.down.right")
              }.buttonStyle(.borderless)
            }
          }
        }
      }
    }
    var timeline: some View {
      let intervals = state.result.timeline
      return ScrollView {
        if intervals.isEmpty {
          Text("No scheduled tasks in this view.")
        } else {
          Chart {
            ForEach(Array(intervals.enumerated()), id: \.element.id) { index, item in
              let y = intervals.count - index
              BarMark(
                xStart: .value("Start", item.start), xEnd: .value("End", item.end),
                y: .value("Task", y), height: .fixed(6)
              ).foregroundStyle(.tint.opacity(0.4))
              PointMark(x: .value("Start", item.start), y: .value("Task", y))
              if let due = item.deadline {
                PointMark(x: .value("Due", due), y: .value("Task", y)).symbol(.diamond)
                  .foregroundStyle(.orange)
              }
            }
          }.chartYAxis {
            AxisMarks(values: Array(1...intervals.count)) { value in
              AxisGridLine()
              AxisValueLabel {
                if let y = value.as(Int.self), (1...intervals.count).contains(y) {
                  Text(w.item(intervals[intervals.count - y].id)?.name ?? "").lineLimit(1).frame(
                    maxWidth: 110)
                }
              }
            }
          }.chartYScale(domain: 0...(intervals.count + 1)).frame(
            height: CGFloat(intervals.count * 34 + 70))
          Text("● Start   ◆ Deadline").font(.caption).foregroundStyle(.secondary)
          ForEach(intervals) { item in
            VStack(alignment: .leading) {
              Text(item.start, style: .date).font(.caption)
              row(item.id).font(.headline)
              ForEach(item.prerequisites, id: \.self) { id in
                HStack {
                  Image(systemName: "arrow.turn.down.right")
                  row(id)
                }
              }
            }.padding(.vertical, 5)
          }
        }
      }
    }
  }
#endif
