#if TASKS && os(macOS)
import AppKit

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

  var stage: Stage {
    guard let columnStage, row.status == columnStage.id, w.plan.stages?[row.id.uuidString] != columnStage.id
    else { return w.stage(row) }
    return w.availableStages(for: row).first { $0.id == columnStage.id } ?? columnStage
  }

  var hasEmptyProperties: Bool {
    (properties.contains(.project) && row.collectionID == nil)
      || (properties.contains(.labels) && (row.tagIDs ?? []).isEmpty)
      || (properties.contains(.milestone) && row.milestoneID == nil && w.project(row)?.milestones.isEmpty == false)
      || (properties.contains(.planned) && row.planned == nil)
      || (properties.contains(.due) && row.date == nil)
      || (properties.contains(.estimate) && row.duration == nil)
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
    let blocked = properties.contains(.blocked) && row.completed == nil && row.canceled == nil && w.plan.blocked.contains(row.id)
    let children = properties.contains(.subtasks) ? w.plan.children?[row.id.uuidString] : nil
    guard blocked || children != nil else { return nil }
    let result = NSMutableAttributedString()
    if blocked { result.append(line(String(localized: "Blocked"), "lock.fill", color: boardColor(HaruColors.statusWaiting))) }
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
        iconOnlyWhenEmpty: id == .priority))
    }
    if properties.contains(.status) {
      let choice = stage
      add(.status, .status, choice.symbol, choice.name, boardColor(choice.tint))
    }
    if properties.contains(.priority) {
      let p = row.priority ?? 0
      add(.priority, .priority, p == 0 ? "flag" : "flag.fill", [1: "Low", 2: "Medium", 3: "High"][p],
        p == 3 ? boardColor(HaruColors.priorityHigh) : p == 2 ? boardColor(HaruColors.priorityMedium)
        : p == 1 ? boardColor(HaruColors.priorityLow) : .secondaryLabelColor)
    }
    if properties.contains(.planned), showEmpty || row.planned != nil {
      add(.planned, .planned, "calendar", row.planned?.formatted(.dateTime.month().day()))
    }
    if properties.contains(.due), showEmpty || row.date != nil {
      let overdue = row.completed == nil && row.canceled == nil && row.date.map { $0 < Calendar.current.startOfDay(for: .now) } == true
      add(.due, .due, "flag.checkered", row.date?.formatted(.dateTime.month().day()),
        overdue ? boardColor(HaruColors.statusOverdue) : .secondaryLabelColor)
    }
    if properties.contains(.project), showEmpty || (row.collectionID != nil && row.collectionID != w.currentProject?.id) {
      let list = w.propertyRecord(row.collectionID).flatMap {
        $0.trashed == true || $0.removed == true || $0.archived == true ? nil : $0
      }
      add(.project, .project, list?.listIconName ?? "tray", row.collectionID.map { w.catalog.label($0) })
    }
    if properties.contains(.labels), showEmpty || row.tagIDs?.isEmpty == false {
      let ids = row.tagIDs ?? []
      let first = w.propertyRecord(ids.first)
      let suffix = ids.count > 1 ? " +\(ids.count - 1)" : ""
      add(.labels, .labels, first == nil ? "tag" : "circle.fill", first.map { $0.name + suffix },
        TagColor.resolved(first?.color).map(boardColor) ?? .secondaryLabelColor)
    }
    if properties.contains(.milestone), showEmpty || row.milestoneID != nil,
      let milestones = w.project(row)?.milestones, !milestones.isEmpty {
      add(.milestone, .milestone, "diamond", milestones.first { $0.id == row.milestoneID }?.name)
    }
    if properties.contains(.estimate), showEmpty || row.duration != nil {
      add(.estimate, .estimate, "clock", row.duration.map { "\($0)m" })
    }
    if properties.contains(.effort), showEmpty || row.effort != nil {
      add(.effort, .effort, "chart.bar", row.effort.map { "\($0)pt" })
    }
    return result
  }
}
#endif
