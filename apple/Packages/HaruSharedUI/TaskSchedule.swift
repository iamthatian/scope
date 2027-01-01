#if TASKS
import SwiftUI

extension TaskList {
  var scheduleScope: String { viewPlaceKey }
  var scheduleGrouping: String {
    get {
      if let saved = timelineGroup { return saved }
      return group.isEmpty ? "List" : "None"
    }
    set { timelineGroup = newValue }
  }
  var scheduleRows: [Todo] {
    matchingRows.filter { !$0.trashed && $0.canceled == nil &&
      ($0.completed == nil || timelineCompleted || recentlyCompleted.contains($0.id)) }
  }

  func editSchedule(_ rows: [Todo], edge: ScheduleEdit.Edge, days: Int) {
    guard days != 0, !rows.isEmpty, !Privacy.shared.locked else { return }
    let current = tasksByID
    guard rows.allSatisfy({ current[$0.id]?.revision == $0.revision && !$0.trashed }) else {
      error = String(localized: "A task changed during the drag. Please try again.")
      return
    }
    if !change(rows, "schedule", .interval(.init(edge: edge, days: days))) { reload() }
  }
}

struct ScheduleDisplay: View {
  @ObservedObject var w: TaskList
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HaruPropertyRow(label: "Group by", labelWidth: 72) {
        HaruSelect(label: "Group by", selection: w.scheduleGrouping,
          options: ["None", "List", "Section", "Status", "Priority"].map {
            HaruSelectionOption(id: $0, title: $0)
          }, variant: .subtle, scale: .compact, popoverID: "schedule-group", expand: true,
          allowNesting: true) { w.scheduleGrouping = $0 }
      }
      HaruPropertyRow(label: "Scale", labelWidth: 72) {
        let options = [HaruSelectionOption<Double?>(id: nil, title: "Default")]
          + ScheduleZoom.allCases.map { HaruSelectionOption<Double?>(id: Double($0.rawValue), title: $0.title) }
        HaruSelect(label: "Scale", selection: w.timelineScale, options: options,
          variant: .subtle, scale: .compact, popoverID: "schedule-scale", expand: true,
          allowNesting: true) { w.timelineScale = $0 }
      }
      HaruSwitch(title: "Color by list", isOn: $w.timelineColors, scale: .compact)
      HaruSwitch(title: "Show completed", isOn: $w.timelineCompleted, scale: .compact)
      HaruSwitch(title: "Shade weekends", isOn: $w.timelineWeekends, scale: .compact)
    }
  }
}

struct TaskSchedule: View {
  @ObservedObject var w: TaskList
  let open: (Todo) -> Void
  var body: some View {
    let rows = w.scheduleRows
    let lists = Dictionary(uniqueKeysWithValues: w.catalog.groups(.project).map { ($0.id, $0) })
    let grouping = w.scheduleGrouping
    let tasks = rows.flatMap { marks($0, list: lists[$0.collectionID ?? ""], grouping: grouping) }
    ScheduleGrid(w: w, marks: tasks + w.habitScheduleMarks(),
      unscheduled: rows.lazy.filter { $0.scheduledStart == nil && $0.completed == nil }.count, open: open)
      .id(w.scheduleScope)
      .overlay {
        if rows.isEmpty && w.hasActiveFilter && !w.searchLoading {
          TaskFilterEmptyState(w: w).padding().background(.regularMaterial, in: .rect(cornerRadius: 12))
        }
      }
      #if os(iOS)
      .sheet(isPresented: $w.arrangingTasks) {
        ScheduleArrangement(w: w).presentationDetents([.medium, .large]).haruTooltipHost()
      }
      #endif
  }

  private func marks(_ row: Todo, list: CollectionRecord?, grouping: String) -> [ScheduleMark] {
    guard let date = row.taskDate else { return [] }
    let id = row.id.uuidString
    let heading: String
    let group: String
    switch grouping {
    case "List":
      heading = list?.name ?? String(localized: "Inbox")
      group = list?.id ?? "inbox"
    case "Section":
      heading = row.section ?? String(localized: "No section")
      group = heading
    case "Status":
      let stage = w.stage(row)
      heading = stage.name
      group = stage.id
    case "Priority":
      heading = String(localized: "Priority \(row.priority ?? 0)")
      group = heading
    default: heading = ""; group = ""
    }
    let tint = w.timelineColors && list?.color != nil ? list?.listTintColor ?? .secondary : Color.secondary
    let result = [ScheduleMark(id: id, title: row.name, start: date.start, last: date.last,
      kind: date.end == nil ? .deadline : .work, task: row, group: group, heading: heading, tint: tint)]
    return result
  }
}

struct TaskCompletionButton: View {
  @ObservedObject var w: TaskList
  let row: Todo
  var size: CGFloat = 14
  var body: some View {
    #if os(iOS)
      let hitTarget: CGFloat = max(32, size + 12)
    #else
      let hitTarget: CGFloat = max(20, size + 6)
    #endif
    TaskStateControl(
      w: w,
      row: row,
      size: size,
      hitTarget: hitTarget,
      disabled: Privacy.shared.locked
    )
  }
}

struct ScheduleArrangement: View {
  @ObservedObject var w: TaskList
  @SwiftUI.State private var search = ""
  @SwiftUI.State private var selection = Set<UUID>()
  var body: some View {
    let rows = w.scheduleRows.filter { $0.scheduledStart == nil && $0.completed == nil }
    let selected = rows.filter { selection.contains($0.id) }
    VStack(spacing: 12) {
      HStack {
        Text("Unscheduled").font(.headline)
        Spacer()
        #if os(macOS)
        Button("Details") { w.arrangingTasks = false }
        #endif
        HaruButton("Close", systemImage: "xmark") {
          w.arrangingTasks = false
          #if os(macOS)
          w.rightSidebarVisible = false
          #endif
        }.labelStyle(.iconOnly)
      }.buttonStyle(.plain)
      HaruSearchField(text: $search, placeholder: "Search tasks")
      if !selected.isEmpty {
        HaruButton("Due date", systemImage: "calendar") { w.present(.schedule, selected) }
      }
      ScrollView {
        LazyVStack(spacing: 4) {
          ForEach(rows.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { row in
            let dragRows = selection.contains(row.id) ? selected : [row]
            let scope = DropPresentationID(paneID: ObjectIdentifier(w), surface: "schedule-arrangement")
            HStack(spacing: 7) {
              TaskCompletionButton(w: w, row: row)
              RecordAction(title: row.name, lines: 2, callout: true) {
                if !selection.insert(row.id).inserted { selection.remove(row.id) }
              }
              HaruButton("Due date", systemImage: "calendar") { w.present(.schedule, [row]) }.fixedSize()
            }
            .padding(6).background(Kind.tasks.tint.opacity(selection.contains(row.id) ? 0.12 : 0), in: .rect(cornerRadius: 6))
            .sourceDragSource(
              payload: { dragRows.map(\.referenceText).joined(separator: "\n") },
              onBegin: { size in
                DragSessionCoordinator.shared.beginTaskDrag(
                  ids: dragRows.map(\.id),
                  itemHeight: size.height,
                  itemWidth: size.width,
                  sourceKind: .other,
                  sourceScope: scope
                )
              },
              onEnd: { DragSessionCoordinator.shared.endDrag(committed: $0) },
              preview: { size in
                CalendarUnscheduledTaskPreview(name: row.name, showsBlockButton: false, measured: size)
              }
            )
          }
        }
      }
    }.padding(14).font(.callout)
  }
}
#endif
