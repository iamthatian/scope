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
  @MainActor struct TaskInlineProperties {
    let w: TaskList
    let row: Todo
    let properties: Set<TaskPropertyKey>
    var inList = false
    var columnStage: Stage?

    var hasEmptyProperties: Bool {
      let missingDate = properties.contains(.date) && row.taskDate == nil
      return (properties.contains(.project) && row.collectionID == nil)
        || (properties.contains(.labels) && (row.tagIDs ?? []).isEmpty)
        || (properties.contains(.milestone) && row.milestoneID == nil && w.project(row)?.milestones.isEmpty == false)
        || missingDate
        || (properties.contains(.estimate) && row.estimate == nil)
        || (properties.contains(.effort) && row.effort == nil)
    }

    func propertyChips(showEmpty: Bool, properties: Set<TaskPropertyKey>) -> [PropertyControl] {
      var values: [PropertyControl] = []
      if properties.contains(.priority) {
        let priority = row.priority ?? 0
        values.append(PropertyControl(
          title: TaskPropertyKey.priority.title, icon: "",
          value: [1: "Low", 2: "Medium", 3: "High"][priority], iconOnlyWhenEmpty: true,
          priorityGlyph: TaskPriorityGlyph(priority: priority),
          tint: priority == 3 ? HaruColors.priorityHigh
            : priority == 2 ? HaruColors.priorityMedium
            : priority == 1 ? HaruColors.priorityLow : .secondary
        )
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
        )
        .rank(.milestone))
      }
      if properties.contains(.estimate), showEmpty || row.estimate != nil {
        values.append(PropertyControl(title: TaskPropertyKey.estimate.title, icon: "clock", value: row.estimate.map { formatTaskDuration($0) })
        .rank(.estimate))
      }
      if properties.contains(.effort), showEmpty || row.effort != nil {
        values.append(PropertyControl(title: TaskPropertyKey.effort.title, icon: "chart.bar", value: row.effort.map { "\($0)pt" })
        .rank(.effort))
      }
      return values
    }

    private var projectProperty: PropertyControl {
      let list = w.propertyRecord(row.collectionID).flatMap {
        $0.trashed == true || $0.removed == true || $0.archived == true ? nil : $0
      }
      return PropertyControl(title: TaskPropertyKey.project.title,
        icon: list?.listIconName ?? "tray", value: row.collectionID.map { w.catalog.label($0) } ?? String(localized: "Inbox"), tint: list?.listTintColor ?? .secondary)
    }

    private func labelsProperty(_ label: TaskLabelPresentation?, hidden: Int = 0) -> PropertyControl {
      return PropertyControl(
        title: TaskPropertyKey.labels.title, icon: label == nil ? (hidden > 0 ? "" : "tag") : "circle.fill",
        value: label?.name ?? (hidden > 0 ? "+\(hidden)" : nil), tint: label?.tint ?? .secondary
      )
    }

    private func dateProperty() -> PropertyControl {
      let overdue = row.completed == nil && row.canceled == nil && row.taskDate?.overdue() == true
      return PropertyControl(title: TaskPropertyKey.date.title, icon: "calendar",
        value: row.taskDate?.label, tint: overdue ? HaruColors.statusOverdue : .secondary
      )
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
    init(title: String, icon: String, value: String?, iconOnlyWhenEmpty: Bool = false,
      priorityGlyph: TaskPriorityGlyph? = nil,
      tint: Color = .secondary) {
      self.title = title
      self.icon = icon
      self.value = value
      self.iconOnlyWhenEmpty = iconOnlyWhenEmpty
      self.priorityGlyph = priorityGlyph
      self.tint = tint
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
