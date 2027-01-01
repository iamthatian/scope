#if TASKS && os(macOS)
import AppKit

extension TaskList {
  // Resolve expensive details only on entry, never while measuring rows.
  func propertyPreview(_ key: TaskLinePriority, for row: Todo) -> HaruTooltipContent? {
    switch key {
    case .project:
      guard let list = propertyRecord(row.collectionID) else { return nil }
      return listPreview(list)
    case .labels:
      let labels = (row.tagIDs ?? []).compactMap { propertyRecord($0)?.name }
      guard !labels.isEmpty else { return nil }
      return .init(title: String(localized: "Edit labels"), description: labels.joined(separator: "\n"))
    case .date:
      var facts = [HaruTooltipDetail]()
      func add(_ name: String, _ date: Date?, _ icon: String) {
        guard let date else { return }
        let time: Date.FormatStyle.TimeStyle = date == Calendar.current.startOfDay(for: date) ? .omitted : .shortened
        facts.append(.init(label: name, value: date.formatted(date: .complete, time: time), systemImage: icon))
      }
      if let date = row.taskDate {
        facts.append(.init(label: String(localized: "Due date"), value: date.label, systemImage: "calendar"))
      }
      add(String(localized: "Reminder"), row.reminder, "bell")
      guard !facts.isEmpty else { return nil }
      return .init(title: String(localized: "Edit dates"), details: facts)
    default: return nil
    }
  }
}

struct BoardChip {
  let id: TaskLinePriority
  let title: String
  let icon: String
  let value: String?
  var tint: NSColor = .secondaryLabelColor
  var iconOnlyWhenEmpty = false
}

@MainActor struct BoardFields {
  let w: TaskList
  let row: Todo
  let properties: Set<TaskPropertyKey>
  let columnStage: Stage?
  var section: TaskSection? = nil
  var leadingControls = false

  var stage: Stage {
    guard let columnStage, row.status == columnStage.id, w.plan.stages?[row.id.uuidString] != columnStage.id
    else { return w.stage(row) }
    return w.availableStages(for: row).first { $0.id == columnStage.id } ?? columnStage
  }

  var priorityGlyph: TaskPriorityGlyph {
    TaskPriorityGlyph(priority: row.priority)
  }

  var lifecycleGlyph: TaskLifecycleGlyph {
    w.lifecycleGlyph(for: row)
  }

  var statePresentation: TaskStatePresentation {
    let stages = w.effectiveWorkflowStages(for: row)
    return TaskStatePresentation.resolve(
      taskName: row.name,
      completed: row.completed != nil,
      canceled: row.canceled != nil,
      workflowStages: stages,
      resolvedStage: stages != nil ? stage : nil
    )
  }

  var showsPriority: Bool {
    properties.contains(.priority)
  }

  var hasEmptyProperties: Bool {
    let dates = properties.contains(.date) && row.taskDate == nil
    return dates
      || (properties.contains(.project) && row.collectionID == nil)
      || (properties.contains(.labels) && (row.tagIDs ?? []).isEmpty)
      || (properties.contains(.milestone) && row.milestoneID == nil && w.project(row)?.milestones.isEmpty == false)
      || (properties.contains(.estimate) && row.estimate == nil)
      || (properties.contains(.effort) && row.effort == nil)
  }

  private func line(_ title: String, _ icon: String? = nil, color: NSColor = .secondaryLabelColor) -> NSAttributedString {
    let text = NSMutableAttributedString()
    if let icon, let image = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?
      .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
        .applying(.init(paletteColors: [color]))) {
      let item = NSTextAttachment()
      item.image = image
      item.bounds = CGRect(x: 0, y: -2, width: image.size.width, height: image.size.height)
      text.append(NSAttributedString(attachment: item))
    }
    text.append(NSAttributedString(string: (icon == nil ? "" : "  ") + title,
      attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: color]))
    return text
  }

  var identifier: NSAttributedString? {
    guard properties.contains(.identifier), let name = w.catalog.identifier(for: row, inList: true) else { return nil }
    return NSAttributedString(string: name, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular),
      .foregroundColor: NSColor.secondaryLabelColor])
  }
  var parent: NSAttributedString? {
    guard properties.contains(.parent), let id = row.parentID, let task = w.item(UUID(uuidString: id)) else { return nil }
    return line(task.name, "arrow.turn.down.right")
  }
  var badges: NSAttributedString? {
    let condition = properties.contains(.blocked) ? w.availability(for: row) : nil
    let blocked = condition != nil
    let children = properties.contains(.subtasks) ? w.plan.children?[row.id.uuidString] : nil
    guard blocked || children != nil else { return nil }
    let result = NSMutableAttributedString()
    if let condition, condition != .blocked {
      result.append(line(condition.title, condition.symbol))
    } else if blocked {
      let color = boardColor(HaruColors.statusBlocked)
      let attachment = NSTextAttachment()
      let barrier = TaskGlyphImages.blocked(size: 11, tint: color)
      attachment.image = barrier
      attachment.bounds = CGRect(x: 0, y: -1.5, width: barrier.size.width, height: barrier.size.height)
      result.append(NSAttributedString(attachment: attachment))
      result.append(NSAttributedString(string: " " + String(localized: "Blocked"),
        attributes: [.font: NSFont.systemFont(ofSize: 10.5, weight: .medium), .foregroundColor: color]))
    }
    if let n = children {
      if blocked { result.append(line("   ")) }
      result.append(line("\(n[0])/\(n[1])", "checklist"))
    }
    return result
  }

  func chips(showEmpty: Bool) -> [BoardChip] {
    var result = [BoardChip]()
    func add(_ id: TaskLinePriority, _ key: TaskPropertyKey, _ icon: String, _ value: String?,
      _ tint: NSColor = .secondaryLabelColor) {
      result.append(BoardChip(id: id, title: key.title, icon: icon, value: value, tint: tint,
        iconOnlyWhenEmpty: id == .priority || id == .date))
    }
    // Priority and lifecycle are leading structural controls. Status text and
    // priority pills are never repeated in the trailing property flow.
    if properties.contains(.date) {
      if let date = row.taskDate {
        let overdue = row.completed == nil && row.canceled == nil && date.overdue()
        add(.date, .date, "calendar", date.label, overdue ? boardColor(HaruColors.statusOverdue) : .secondaryLabelColor)
      } else if showEmpty {
        add(.date, .date, "calendar", nil)
      }
    }
    let sourceIsSectionContext = section != nil && section?.listID == row.collectionID
      && (row.collectionID != nil || w.filter.grouping == "Project")
    if properties.contains(.project), !sourceIsSectionContext, showEmpty || w.showsDestination(of: row) {
      let list = w.propertyRecord(row.collectionID)
      add(.project, .project, list?.listIconName ?? "tray",
        row.collectionID.map { w.catalog.shortLabel($0) } ?? String(localized: "Inbox"),
        list.map { boardColor($0.listTintColor) } ?? .secondaryLabelColor)
    }
    if properties.contains(.labels), !leadingControls {
      let labels = w.labelPrefix(for: row)
      for label in labels {
        add(.labels, .labels, "circle.fill", label.name, label.tint.map(boardColor) ?? .secondaryLabelColor)
      }
      let hidden = (row.tagIDs?.count ?? 0) - labels.count
      if hidden > 0 { add(.labels, .labels, "", "+\(hidden)") }
      if showEmpty && labels.isEmpty { add(.labels, .labels, "tag", nil) }
    }
    let milestoneIsSectionContext = section?.milestoneID != nil
      && section?.milestoneID == row.milestoneID
    if properties.contains(.milestone), !milestoneIsSectionContext,
      showEmpty || row.milestoneID != nil,
      let milestones = w.project(row)?.milestones, !milestones.isEmpty {
      add(.milestone, .milestone, "diamond", milestones.first { $0.id == row.milestoneID }?.name)
    }
    if properties.contains(.estimate), showEmpty || row.estimate != nil {
      add(.estimate, .estimate, "clock", row.estimate.map { formatTaskDuration($0) })
    }
    if properties.contains(.effort), showEmpty || row.effort != nil {
      add(.effort, .effort, "chart.bar", row.effort.map { "\($0) pt" })
    }
    return result
  }
}
#endif
