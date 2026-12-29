#if TASKS
  import SwiftUI

  enum TaskLinePriority: Int {
    case created, parent, secondary, add, effort, estimate, milestone, labels, project, planned, priority, status, blocked, due, date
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
      let missingDate = properties.contains(.date)
        ? row.planned == nil && row.date == nil
        : (properties.contains(.planned) && row.planned == nil)
          || (properties.contains(.due) && row.date == nil)
      return (properties.contains(.project) && row.collectionID == nil)
        || (properties.contains(.labels) && (row.tagIDs ?? []).isEmpty)
        || (properties.contains(.milestone) && row.milestoneID == nil && w.project(row)?.milestones.isEmpty == false)
        || missingDate
        || (properties.contains(.estimate) && row.duration == nil)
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
      if properties.contains(.status) {
        let stage = displayedStage
        values.append(PropertyControl(title: TaskPropertyKey.status.title, icon: stage.symbol, value: stage.name, tint: stage.tint) { shown in
          let stages = w.availableStages(for: row)
          HaruSelectionList(
            options: stages.map {
              HaruSelectionOption(id: $0.id, title: $0.name, systemImage: $0.symbol, color: $0.tint)
            },
            selectedIDs: [stage.id],
            onSelect: { id in
              shown.wrappedValue = false
              if id != stage.id, let choice = stages.first(where: { $0.id == id }) {
                w.change([row], "stage", .stage(choice))
              }
            }, onDismiss: { shown.wrappedValue = false }
          ).frame(width: 220)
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
        if showEmpty || w.taskDatePresentation(for: row) != nil {
          values.append(dateProperty().rank(.date))
        }
      } else {
        if properties.contains(.planned), showEmpty || row.planned != nil { values.append(dateProperty(planned: true).rank(.planned)) }
        if properties.contains(.due), showEmpty || row.date != nil { values.append(dateProperty(planned: false).rank(.due)) }
      }
      if properties.contains(.project), showEmpty || row.collectionID != nil,
        showEmpty || row.collectionID != w.currentProject?.id { values.append(projectProperty.rank(.project)) }
      if properties.contains(.labels), showEmpty || row.tagIDs?.isEmpty == false { values.append(labelsProperty.rank(.labels)) }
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
          ).frame(width: 240)
        }
        .rank(.milestone))
      }
      if properties.contains(.estimate), showEmpty || row.duration != nil {
        values.append(PropertyControl(title: TaskPropertyKey.estimate.title, icon: "clock", value: row.duration.map { "\($0)m" }) { shown in
          ComposerDurationPopover(selected: row.duration) { minutes in
            shown.wrappedValue = false
            w.binding(row, \.duration).wrappedValue = minutes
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
          ).frame(width: 180)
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
        icon: list?.listIconName ?? "tray", value: row.collectionID.map { w.catalog.label($0) }) { shown in
        HaruSelectionList(
          options: w.destinationOptions(),
          selectedIDs: [row.collectionID ?? "__inbox__"], searchable: true, searchPlaceholder: "Search projects…",
          onSelect: { id in
            shown.wrappedValue = false
            if id != (row.collectionID ?? "__inbox__") { w.assign(row, to: id == "__inbox__" ? nil : id) }
          }, onDismiss: { shown.wrappedValue = false }
        ).frame(width: 260)
      }
    }

    private var labelsProperty: PropertyControl {
      let ids = row.tagIDs ?? []
      let first = w.propertyRecord(ids.first)
      let suffix = ids.count > 1 ? " +\(ids.count - 1)" : ""
      return PropertyControl(
        title: TaskPropertyKey.labels.title, icon: first == nil ? "tag" : "circle.fill",
        value: first.map { $0.name + suffix }, tint: TagColor.resolved(first?.color) ?? .secondary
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
      let presentation = w.taskDatePresentation(for: row)
      let field = presentation?.field ?? .planned
      let command = field == .planned ? "schedule" : "deadline"
      let date = presentation?.date
      let overdue = field == .due && row.completed == nil && row.canceled == nil
        && date.map { $0 < Calendar.current.startOfDay(for: .now) } == true
      return PropertyControl(
        title: TaskPropertyKey.date.title,
        icon: presentation?.hasAdditional == true ? "calendar.badge.clock" : "calendar",
        value: date.map { $0.formatted(.dateTime.month().day()) + (presentation?.hasAdditional == true ? " +" : "") },
        tint: overdue ? HaruColors.statusOverdue : .secondary
      ) { shown in
        HaruDatePickerContent(
          selectedDate: date, configuration: .init(allowsClearing: date != nil),
          onClear: {
            shown.wrappedValue = false
            w.change([row], command)
          }, onDismiss: { shown.wrappedValue = false },
          onSelect: { next in
            shown.wrappedValue = false
            w.change([row], command, .date(next))
          }
        )
      }
    }

    private func dateProperty(planned: Bool) -> PropertyControl {
      let date = planned ? row.planned : row.date
      let command = planned ? "schedule" : "deadline"
      let overdue = !planned && row.completed == nil && row.canceled == nil
        && date.map { $0 < Calendar.current.startOfDay(for: .now) } == true
      return PropertyControl(
        title: planned ? TaskPropertyKey.planned.title : TaskPropertyKey.due.title, icon: planned ? "calendar" : "flag.checkered",
        value: date.map { $0.formatted(.dateTime.month().day()) },
        tint: overdue ? HaruColors.statusOverdue : .secondary
      ) { shown in
        HaruDatePickerContent(
          selectedDate: date, configuration: .init(allowsClearing: date != nil),
          onClear: {
            shown.wrappedValue = false
            w.change([row], command)
          }, onDismiss: { shown.wrappedValue = false },
          onSelect: { next in
            shown.wrappedValue = false
            w.change([row], command, .date(next))
          }
        )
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
