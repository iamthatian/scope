#if TASKS
  import SwiftUI

  enum TaskLinePriority: Int {
    case created, parent, secondary, add, effort, estimate, milestone, labels, project, priority, status, blocked, date
  }

  struct TaskRowDetail {
    let key: TaskPropertyKey
    let icon: String
    let value: String

    static func resolve(_ row: Todo, properties: Set<TaskPropertyKey>, grouping: String?,
      history: Bool) -> [TaskRowDetail] {
      var details = [TaskRowDetail]()
      if properties.contains(.section), grouping != "Section", let name = row.section, !name.isEmpty {
        details.append(.init(key: .section, icon: "rectangle.split.3x1", value: name))
      }
      if properties.contains(.connections), !row.links.isEmpty {
        details.append(.init(key: .connections, icon: "link", value: String(row.links.count)))
      }
      if properties.contains(.tracked), let sessions = row.sessions, !sessions.isEmpty {
        let seconds = sessions.reduce(0.0) { $0 + max(0, $1.end.timeIntervalSince($1.start)) }
        let value = seconds < 60 ? "\(Int(seconds))s" : formatTaskDuration(Int(seconds / 60))
        details.append(.init(key: .tracked, icon: "stopwatch", value: value))
      }
      if properties.contains(.modified) {
        details.append(.init(key: .modified, icon: "pencil", value: row.modified.formatted(date: .abbreviated, time: .omitted)))
      }
      if !history, properties.contains(.completed), let completion = row.completed {
        details.append(.init(key: .completed, icon: "checkmark", value: completion.formatted(date: .abbreviated, time: .omitted)))
      }
      return details
    }
  }

  struct TaskLabelPresentation {
    let name: String
    let tint: Color?
  }

  extension TaskList {
    // Membership order is persisted. Only resolve the bounded visible prefix.
    func labelPrefix(for row: Todo) -> [TaskLabelPresentation] {
      (row.tagIDs ?? []).prefix(3).map { id in
        let tag = propertyRecord(id)
        return TaskLabelPresentation(name: tag?.name ?? String(localized: "Unknown label"),
          tint: TagColor.resolved(tag?.color))
      }
    }

    func showsDestination(of row: Todo) -> Bool {
      if !query.isEmpty { return true }
      if let id = row.collectionID { return id != currentProject?.id }
      return scope != .inbox
    }
  }

  #if os(iOS)
  struct TaskInlineProperties: View {
    let w: TaskList
    let row: Todo
    let properties: Set<TaskPropertyKey>
    var inList = false
    var columnStage: Stage?

    // The plan still describes the source during a drop. Resolve a projected
    // stage in the card's own project so custom stage names and colors survive.
    private var displayedStage: Stage {
      guard let columnStage, row.status == columnStage.id,
        w.plan.stages?[row.id.uuidString] != columnStage.id else { return w.stage(row) }
      return w.availableStages(for: row).first { $0.id == columnStage.id } ?? columnStage
    }

    @SwiftUI.State private var showEmpty = false

    var hasEmptyProperties: Bool {
      let missingDate = properties.contains(.date) && row.taskDate == nil
      return (properties.contains(.project) && row.collectionID == nil)
        || (properties.contains(.labels) && (row.tagIDs ?? []).isEmpty)
        || (properties.contains(.milestone) && row.milestoneID == nil && w.project(row)?.milestones.isEmpty == false)
        || missingDate
        || (properties.contains(.estimate) && row.estimate == nil)
        || (properties.contains(.effort) && row.effort == nil)
    }

    var body: some View {
      Group {
          PhonePropertyStrip(source: self, expanded: $showEmpty)
      }
        .disabled(Privacy.shared.locked || (inList && w.selecting))
    }

    func propertyChips(showEmpty: Bool, properties: Set<TaskPropertyKey>) -> [PropertyControl] {
      var values: [PropertyControl] = []
      let statePresentation = w.statePresentation(for: row)
      if let statusText = statePresentation.statusLabel(mode: w.statusLabelMode),
        !properties.contains(.blocked) || statusText != w.availability(for: row)?.title,
        let stage = statePresentation.stage {
        values.append(PropertyControl(title: TaskPropertyKey.status.title, icon: stage.symbol, value: statusText, tint: stage.tint) { shown in
          let stages = w.availableStages(for: row)
          TaskStatusPickerPopover(
            stages: stages,
            currentStageID: stage.id,
            onSelect: { choice in
              shown.wrappedValue = false
              if choice.id != stage.id {
                w.change([row], "stage", .stage(choice))
              }
            },
            onDismiss: { shown.wrappedValue = false }
          )
        }
        .rank(.status))
      }
      if properties.contains(.priority) {
        let priority = row.priority ?? 0
        values.append(PropertyControl(
          title: TaskPropertyKey.priority.title, icon: "",
          value: [1: "Low", 2: "Medium", 3: "High"][priority], iconOnlyWhenEmpty: true,
          priorityGlyph: TaskPriorityGlyph(priority: priority),
          tint: priority == 3 ? HaruColors.priorityHigh
            : priority == 2 ? HaruColors.priorityMedium
            : priority == 1 ? HaruColors.priorityLow : .secondary
        ) { shown in
          ComposerPriorityPopover(selected: row.priority) { level in
            shown.wrappedValue = false
            w.change([row], "priority", level.map(TaskValue.number))
          }
        }
        .rank(priority == 0 ? .secondary : .priority))
      }
      if properties.contains(.date) {
        if showEmpty || row.taskDate != nil {
          values.append(dateProperty().rank(.date))
        }
      }
      if properties.contains(.project), showEmpty || (w.showsDestination(of: row) && (!inList || w.filter.grouping != "Project")) {
        values.append(projectProperty.rank(.project))
      }
      if properties.contains(.labels) {
        let labels = w.labelPrefix(for: row)
        for label in labels { values.append(labelsProperty(label).rank(.labels)) }
        let hidden = (row.tagIDs?.count ?? 0) - labels.count
        if hidden > 0 || (showEmpty && labels.isEmpty) {
          values.append(labelsProperty(nil, hidden: hidden).rank(.labels))
        }
      }
      if properties.contains(.milestone), showEmpty || row.milestoneID != nil,
        let milestones = w.project(row)?.milestones, !milestones.isEmpty
      {
        values.append(PropertyControl(
          title: TaskPropertyKey.milestone.title, icon: "diamond",
          value: milestones.first { $0.id == row.milestoneID }?.name
        ) { shown in
          HaruSelectionList(
            options: [HaruSelectionOption(id: "", title: "No milestone")]
              + milestones.map { HaruSelectionOption(id: $0.id, title: $0.name) },
            selectedIDs: [row.milestoneID ?? ""],
            onSelect: { id in
              shown.wrappedValue = false
              w.change([row], "milestone", id.isEmpty ? nil : .project(id))
            }, onDismiss: { shown.wrappedValue = false }
          ).frame(width: HaruMetrics.Menu.width)
        }
        .rank(.milestone))
      }
      if properties.contains(.estimate), showEmpty || row.estimate != nil {
        values.append(PropertyControl(title: TaskPropertyKey.estimate.title, icon: "clock", value: row.estimate.map { formatTaskDuration($0) }) { shown in
          ComposerDurationPopover(selected: row.estimate) { minutes in
            shown.wrappedValue = false
            w.binding(row, \.estimate).wrappedValue = minutes
          }
        }
        .rank(.estimate))
      }
      if properties.contains(.effort), showEmpty || row.effort != nil {
        values.append(PropertyControl(title: TaskPropertyKey.effort.title, icon: "chart.bar", value: row.effort.map { "\($0)pt" }) { shown in
          let scale = w.effectiveScale(for: row) == "Fibonacci" ? [1, 2, 3, 5, 8, 13] : [1, 2, 3, 4, 5]
          HaruSelectionList(
            options: [HaruSelectionOption(id: 0, title: "Clear effort")]
              + scale.map { HaruSelectionOption(id: $0, title: "\($0) pt") },
            selectedIDs: [row.effort ?? 0],
            onSelect: { points in
              shown.wrappedValue = false
              w.binding(row, \.effort).wrappedValue = points == 0 ? nil : points
            }, onDismiss: { shown.wrappedValue = false }
          ).frame(width: HaruMetrics.Menu.compactWidth)
        }
        .rank(.effort))
      }
      return values
    }

    private var projectProperty: PropertyControl {
      let list = w.propertyRecord(row.collectionID).flatMap {
        $0.trashed == true || $0.removed == true || $0.archived == true ? nil : $0
      }
      return PropertyControl(title: TaskPropertyKey.project.title,
        icon: list?.listIconName ?? "tray", value: row.collectionID.map { w.catalog.label($0) } ?? String(localized: "Inbox"), tint: list?.listTintColor ?? .secondary) { shown in
        HaruSelectionList(
          options: w.destinationOptions(),
          selectedIDs: [row.collectionID ?? "__inbox__"], searchable: true, searchPlaceholder: "Search projects…",
          onSelect: { id in
            shown.wrappedValue = false
            if id != (row.collectionID ?? "__inbox__") { w.assign(row, to: id == "__inbox__" ? nil : id) }
          }, onDismiss: { shown.wrappedValue = false }
        ).frame(width: HaruMetrics.Menu.width)
      }
    }

    private func labelsProperty(_ label: TaskLabelPresentation?, hidden: Int = 0) -> PropertyControl {
      let ids = row.tagIDs ?? []
      return PropertyControl(
        title: TaskPropertyKey.labels.title, icon: label == nil ? (hidden > 0 ? "" : "tag") : "circle.fill",
        value: label?.name ?? (hidden > 0 ? "+\(hidden)" : nil), tint: label?.tint ?? .secondary
      ) { _ in
        TagPickerPopover(
          catalog: w.catalog, selectedIDs: Set(ids), tint: Kind.tasks.tint,
          onToggle: { tag in
            guard let current = w.item(row.id) else { return }
            let applied = current.tagIDs?.contains(tag.id) == true
            w.organize([current], applied ? "untag" : "tag", name: tag.id)
          },
          onCreate: { name in
            if let tag = w.createTag(named: name), let current = w.item(row.id) {
              w.organize([current], "tag", name: tag.id)
            }
          }
        )
      }
    }

    private func dateProperty() -> PropertyControl {
      let overdue = row.completed == nil && row.canceled == nil && row.taskDate?.overdue() == true
      return PropertyControl(title: TaskPropertyKey.date.title, icon: "calendar",
        value: row.taskDate?.label, tint: overdue ? HaruColors.statusOverdue : .secondary
      ) { shown in
        TaskDateEditor(row.taskDate) { next in
          if w.change([row], "schedule", next.map(TaskValue.taskDate)) { shown.wrappedValue = false }
        }
      }
    }
  }

  struct PropertyControl: Identifiable {
    var priority: TaskLinePriority = .secondary
    // The unassigned flag has lower fit priority but is still the same editor.
    var id: TaskLinePriority { priority == .secondary ? .priority : priority }
    func rank(_ priority: TaskLinePriority) -> Self {
      var copy = self
      copy.priority = priority
      return copy
    }
    let title: String
    let icon: String
    let value: String?
    let iconOnlyWhenEmpty: Bool
    var priorityGlyph: TaskPriorityGlyph? = nil
    let tint: Color
    // Keep the idle control independent of the editor's view hierarchy.
    // The editor is constructed only after activation.
    let content: (Binding<Bool>) -> AnyView

    init<Panel: View>(title: String, icon: String, value: String?, iconOnlyWhenEmpty: Bool = false,
      priorityGlyph: TaskPriorityGlyph? = nil,
      tint: Color = .secondary, @ViewBuilder content: @escaping (Binding<Bool>) -> Panel) {
      self.title = title
      self.icon = icon
      self.value = value
      self.iconOnlyWhenEmpty = iconOnlyWhenEmpty
      self.priorityGlyph = priorityGlyph
      self.tint = tint
      self.content = { AnyView(content($0)) }
    }
  }

  #endif

  // Keep the control in the layout and accessibility tree. The native
  // tooltip region is needed only after first entry, including exit grace.
  #if os(macOS)
    private struct TaskHoverTip: ViewModifier {
      let title: () -> String
      let detail: String?
      let hover: (Bool) -> Void
      @Environment(\.haruTooltipCoordinator) private var coordinator
      @SwiftUI.State private var registered = false

      func body(content: Content) -> some View {
        if coordinator == nil {
          content.haruTooltip(title(), description: detail).onHover(perform: hover)
        } else {
          content
            .onHover { inside in
              hover(inside)
              if inside && !registered { registered = true }
            }
            .background {
              if registered {
                Color.clear
                  .haruTooltip(title(), description: detail)
                  .environment(\.replayTooltipEntry, true)
                  .allowsHitTesting(false)
                  .accessibilityHidden(true)
              }
            }
        }
      }
    }
  #endif

  extension View {
    @ViewBuilder func taskHoverTip(_ title: @autoclosure @escaping () -> String,
      description: String? = nil, hover: @escaping (Bool) -> Void = { _ in }) -> some View {
      #if os(macOS)
        modifier(TaskHoverTip(title: title, detail: description, hover: hover))
      #else
        onHover(perform: hover).haruTooltip(title(), description: description)
      #endif
    }
  }

#endif
