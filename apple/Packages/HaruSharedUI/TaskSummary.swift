#if TASKS
  import SwiftUI

  struct TaskSection: Identifiable {
    let day: Date?
    var label: String? = nil
    var stage: Stage? = nil
    var listID: String? = nil
    var milestoneID: String? = nil
    var id: String {
      listID ?? stage?.id ?? label ?? day.map { String($0.timeIntervalSinceReferenceDate) } ?? "all"
    }
    // Each TaskLine carries a section for drops. Comparing two sections must
    // never compare thousands of Todo values for every visible line.
    private final class Contents {
      let rows: [Todo]
      init(_ rows: [Todo]) { self.rows = rows }

      deinit {
        // A table can be the final owner of a large obsolete projection.
        // Release the value buffer off the layout path without retaining views.
        if rows.count >= 1024 {
          DispatchQueue.global(qos: .utility).async { [rows] in withExtendedLifetime(rows) {} }
        }
      }
    }
    private let contents: Contents
    var rows: [Todo] { contents.rows }

    // Reuse only the exact cached task snapshot. A rebuilt section may
    // contain new values for the same IDs, and habits change independently.
    func sharesTaskSnapshot(with other: TaskSection) -> Bool {
      contents === other.contents && habits.isEmpty && other.habits.isEmpty
        && day == other.day && label == other.label && stage == other.stage && listID == other.listID
        && milestoneID == other.milestoneID
    }

    init(day: Date?, label: String? = nil, stage: Stage? = nil, listID: String? = nil,
         milestoneID: String? = nil, rows: [Todo], habits: [HabitProgress] = []) {
      self.day = day
      self.label = label
      self.stage = stage
      self.listID = listID
      self.milestoneID = milestoneID
      contents = Contents(rows)
      self.habits = habits
    }
    var habits: [HabitProgress] = []
  }

  extension TaskList {
    func headingDay(for row: Todo) -> Date? {
      if scope == .today, filter.grouping == nil, filter.sort == nil, let date = row.planned,
        date < Calendar.current.startOfDay(for: .now)
      {
        return date
      }
      guard scope == .upcoming, (filter.grouping ?? "None") == "None" else { return nil }
      return plan.upcoming?[row.id.uuidString]
    }

    // Keep task-only sections for selection, drag ordering and keyboard navigation.
    func listSections(with habits: [HabitProgress]) -> (sections: [TaskSection], remainder: [HabitProgress]) {
      var result = sections
      guard !habits.isEmpty else { return (result, []) }
      if scope == .upcoming && filter.grouping == nil {
        let calendar = Calendar.current
        let byDay = Dictionary(grouping: habits) { calendar.startOfDay(for: $0.date) }
        for (day, rows) in byDay {
          if let i = result.firstIndex(where: { $0.day == day }) {
            result[i].habits = rows
          } else {
            result.append(TaskSection(day: day, rows: [], habits: rows))
          }
        }
        result.sort { ($0.day ?? .distantPast) < ($1.day ?? .distantPast) }
        return (result, [])
      }
      if filter.grouping == "Project" {
        var remainder: [HabitProgress] = []
        for row in habits {
          guard let id = row.record.habit?.listID, let list = catalog.activeGroup(id) else {
            remainder.append(row)
            continue
          }
          let label = catalog.label(list.id)
          if let i = result.firstIndex(where: { $0.label == label }) {
            result[i].habits.append(row)
          } else {
            result.append(TaskSection(day: nil, label: label, rows: [], habits: [row]))
          }
        }
        return (result, remainder)
      }
      return (result, habits)
    }

    /// Tasks completed today (including recurring occurrences completed today), excluding trashed, canceled, or archived-list items.
    var todayCompletedTasks: [Todo] {
      let cal = Calendar.current
      let start = cal.startOfDay(for: .now)
      let end = cal.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
      let archived = catalog.archivedListIDs()
      return items.filter { row in
        guard !row.trashed, row.canceled == nil else { return false }
        if let cid = row.collectionID, archived.contains(cid) { return false }
        if let done = row.completed, done >= start, done < end { return true }
        if let hist = row.history, hist.contains(where: { !$0.skipped && $0.at >= start && $0.at < end }) {
          return true
        }
        return false
      }.sorted {
        let a = $0.completed ?? $0.history?.last(where: { !$0.skipped })?.at ?? $0.modified
        let b = $1.completed ?? $1.history?.last(where: { !$0.skipped })?.at ?? $1.modified
        return a > b
      }
    }

    /// Progress count for Today: completed tasks today vs. total (open in Today + completed today).
    var todayProgress: (completed: Int, total: Int) {
      let completed = todayCompletedTasks.count
      let open = matchingRows.filter { $0.completed == nil && $0.canceled == nil }.count
      return (completed, open + completed)
    }

    func buildSections() -> [TaskSection] {
      let rows = matchingRows
      if let mode = filter.grouping, mode != "None" {
        if mode == "Tag" {
          var byTag = [String: [Todo]]()
          var untagged = [Todo]()
          let activeTags = Dictionary(
            uniqueKeysWithValues: catalog.groups(.tag).map { ($0.id, catalog.label($0.id)) })
          for row in rows {
            let names = (row.tagIDs ?? []).compactMap { activeTags[$0] }
            if names.isEmpty {
              untagged.append(row)
            } else {
              for name in Set(names) {
                byTag[name, default: []].append(row)
              }
            }
          }
          var result = byTag.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
          }.map { TaskSection(day: nil, label: $0, rows: byTag[$0] ?? []) }
          if !untagged.isEmpty {
            result.append(TaskSection(day: nil, label: "No label", rows: untagged))
          }
          return result
        }
        if mode == "Status" {
          var orderedStages = currentProject.map { catalog.effectiveStages(for: $0.id) } ?? Stage.standard
          var known = Set(orderedStages.map(\.id))
          for row in rows {
            let s = stage(row)
            if known.insert(s.id).inserted { orderedStages.append(s) }
          }
          let byStage = Dictionary(grouping: rows) { stage($0).id }
          return orderedStages.compactMap { s in
            guard let groupRows = byStage[s.id], !groupRows.isEmpty else { return nil }
            return TaskSection(day: nil, label: s.name, stage: s, rows: groupRows)
          }
        }
        if mode == "Priority" {
          let labels = ["High", "Medium", "Low", "No priority"]
          let byPriority = Dictionary(grouping: rows) { row -> String in
            ["No priority", "Low", "Medium", "High"][row.priority ?? 0]
          }
          return labels.compactMap { label in
            guard let groupRows = byPriority[label], !groupRows.isEmpty else { return nil }
            return TaskSection(day: nil, label: label, rows: groupRows)
          }
        }
        switch mode {
        case "Section":
          let groups = Dictionary(grouping: rows) {
            ($0.section?.isEmpty == false ? $0.section! : "No section")
          }
          return groups.keys.sorted().map { TaskSection(day: nil, label: $0, rows: groups[$0] ?? []) }
        case "Milestone":
          var milestoneIDs = [String: String]()
          let groups = Dictionary(grouping: rows) { row -> String in
            let milestone = project(row)?.milestones.first { $0.id == row.milestoneID }
            if let milestone { milestoneIDs[milestone.name] = milestone.id }
            return milestone?.name ?? "No milestone"
          }
          return groups.keys.sorted().map {
            TaskSection(day: nil, label: $0, milestoneID: milestoneIDs[$0], rows: groups[$0] ?? [])
          }
        default:
          let groups = Dictionary(grouping: rows) { row -> String in
            row.collectionID.map { catalog.label($0) } ?? "Inbox"
          }
          return groups.keys.sorted().map { label in
            let listID = rows.first {
              ($0.collectionID.map { catalog.label($0) } ?? "Inbox") == label
            }?.collectionID
            return TaskSection(day: nil, label: label, listID: listID, rows: groups[label] ?? [])
          }
        }
      }
      if !group.isEmpty, currentListHasChildren, includeSublists, filter.grouping == nil {
        let descendantIDs = catalog.listDescendantIDs(of: group)
        let byList = Dictionary(grouping: rows) { $0.collectionID ?? "" }
        var sections = [TaskSection]()
        // Direct tasks in the parent list appear first naturally, without a redundant group header.
        if let directRows = byList[group], !directRows.isEmpty {
          sections.append(TaskSection(day: nil, label: nil, listID: group, rows: directRows))
        }
        // Collapsible sublist groups follow in deterministic hierarchy order, omitting empty sublists.
        let parentAncestorsCount = catalog.listAncestors(of: group).count
        for childID in descendantIDs {
          guard let childRows = byList[childID], !childRows.isEmpty,
            let child = catalog.activeGroup(childID)
          else { continue }
          let relAncestors = catalog.listAncestors(of: childID)
            .dropFirst(parentAncestorsCount + 1)
            .map(\.name)
          let title = relAncestors.isEmpty
            ? child.name
            : (relAncestors + [child.name]).joined(separator: " / ")
          sections.append(TaskSection(day: nil, label: title, listID: childID, rows: childRows))
        }
        if !sections.isEmpty {
          return sections
        }
      }
      if scope == .today, group.isEmpty, filter.sort == nil {
        let start = Calendar.current.startOfDay(for: .now)
        let completedToday = showCompletedInList ? todayCompletedTasks : []
        let completedIDs = Set(completedToday.map(\.id))
        let activeRows = showCompletedInList
          ? rows.filter { $0.completed == nil && !completedIDs.contains($0.id) }
          : rows
        let groups = Dictionary(grouping: activeRows) { row -> Int in
          if let due = row.date, due < start { return 0 }
          if let plan = row.planned, plan < start { return 1 }
          return 2
        }
        var result = [TaskSection]()
        if groups[0] != nil || groups[1] != nil {
          result = groups.keys.sorted().map {
            TaskSection(
              day: nil, label: ["Overdue", "Carried over", "Today"][$0], rows: groups[$0] ?? [])
          }
        } else if !activeRows.isEmpty {
          result = [TaskSection(day: nil, rows: activeRows)]
        }
        if !completedToday.isEmpty {
          result.append(TaskSection(day: nil, label: "Completed", rows: completedToday))
        }
        if !result.isEmpty {
          return result
        }
      }
      if isHistory, filter.sort == nil {
        let cal = Calendar.current
        let grouped = Dictionary(grouping: rows) { row in
          cal.startOfDay(for: row.completed ?? row.canceled ?? row.modified)
        }
        return grouped.keys.sorted(by: >).map { day in
          let title: String
          if cal.isDateInToday(day) {
            title = "Today"
          } else if cal.isDateInYesterday(day) {
            title = "Yesterday"
          } else if cal.isDate(day, equalTo: Date(), toGranularity: .year) {
            title = day.formatted(.dateTime.month(.abbreviated).day())
          } else {
            title = day.formatted(.dateTime.month(.abbreviated).day().year())
          }
          let sortedRows = (grouped[day] ?? []).sorted {
            ($0.completed ?? $0.canceled ?? $0.modified) > ($1.completed ?? $1.canceled ?? $1.modified)
          }
          return TaskSection(day: nil, label: title, rows: sortedRows)
        }
      }
      guard scope == .upcoming, let dates = plan.upcoming else {
        return [TaskSection(day: nil, rows: rows)]
      }
      let groups = Dictionary(grouping: rows) {
        Calendar.current.startOfDay(for: dates[$0.id.uuidString] ?? earliestUpcoming)
      }
      return groups.keys.sorted().map { TaskSection(day: $0, rows: groups[$0] ?? []) }
    }

    func creationContext(for section: TaskSection) -> TaskCreationContext {
      let projectID = group.isEmpty ? nil : group
      let todayPlanned: Double? = scope == .today ? Date().timeIntervalSinceReferenceDate : nil

      if let day = section.day {
        return TaskCreationContext(
          origin: .upcoming,
          projectId: projectID,
          planned: day.timeIntervalSinceReferenceDate
        )
      }
      if let listID = section.listID {
        return TaskCreationContext(
          origin: .project,
          projectId: listID,
          planned: todayPlanned
        )
      }
      if let stage = section.stage {
        let openStatus = (stage.category == "done" || stage.category == "canceled") ? nil : stage.id
        return TaskCreationContext(
          origin: .listGroup,
          projectId: projectID,
          statusId: openStatus,
          planned: todayPlanned
        )
      }
      if let mode = filter.grouping, mode != "None", let label = section.label {
        switch mode {
        case "Priority":
          let p = ["No priority": 0, "Low": 1, "Medium": 2, "High": 3][label] ?? 0
          return TaskCreationContext(
            origin: .listGroup,
            projectId: projectID,
            planned: todayPlanned,
            priority: p > 0 ? p : nil
          )
        case "Tag":
          if let tag = catalog.groups(.tag).first(where: { catalog.label($0.id) == label }) {
            return TaskCreationContext(
              origin: .listGroup,
              projectId: projectID,
              planned: todayPlanned,
              labelIds: [tag.id]
            )
          }
          return TaskCreationContext(
            origin: .listGroup,
            projectId: projectID,
            planned: todayPlanned
          )
        case "Project":
          if label == "Inbox" {
            return TaskCreationContext(origin: .inbox, planned: todayPlanned)
          }
          if let proj = catalog.groups(.project).first(where: { catalog.label($0.id) == label }) {
            return TaskCreationContext(
              origin: .project,
              projectId: proj.id,
              planned: todayPlanned
            )
          }
          return TaskCreationContext(
            origin: .listGroup,
            projectId: projectID,
            planned: todayPlanned
          )
        case "Section":
          return TaskCreationContext(
            origin: .listGroup,
            projectId: projectID,
            planned: todayPlanned,
            section: label == "No section" ? nil : label
          )
        case "Milestone":
          let milestoneID = currentProject?.planning?.milestones.first(where: { $0.name == label })?.id
          return TaskCreationContext(
            origin: .listGroup,
            projectId: projectID,
            planned: todayPlanned,
            milestoneId: milestoneID
          )
        default:
          return TaskCreationContext(
            origin: .listGroup,
            projectId: projectID,
            planned: todayPlanned
          )
        }
      }
      if scope == .today {
        return TaskCreationContext(
          origin: .today,
          projectId: projectID,
          planned: Date().timeIntervalSinceReferenceDate
        )
      }
      return currentCreationContext()
    }
  }

  struct TaskDates {
    let row: Todo
    let scope: Scope
    var sectionDate: Date? = nil
    private func day(_ date: Date) -> String {
      let calendar = Calendar.current
      if calendar.isDateInToday(date) { return "today" }
      if calendar.isDateInTomorrow(date) { return "tomorrow" }
      if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
        return date.formatted(.dateTime.month().day())
      }
      return date.formatted(date: .abbreviated, time: .omitted)
    }
    var overdue: Bool {
        row.date.map { $0 < Calendar.current.startOfDay(for: Date()) } == true
        && row.completed == nil && row.canceled == nil
    }
    var summary: String {
      let planned = row.planned.flatMap {
        date -> String? in
        if scope == .today && Calendar.current.isDateInToday(date) { return nil }
        if let sectionDate, Calendar.current.isDate(date, inSameDayAs: sectionDate) { return nil }
        return "Planned " + day(date)
      }
      let deadline = row.date.map { (overdue ? "Overdue " : "Due ") + day($0) }
      return [planned, deadline].compactMap { $0 }.joined(separator: " · ")
    }
  }

  struct TaskSummary: View {
    let row: Todo
    let scope: Scope
    var sectionDate: Date? = nil
    var body: some View {
      let dates = TaskDates(row: row, scope: scope, sectionDate: sectionDate)
      let overdue = dates.overdue
      let text = dates.summary
      if !text.isEmpty {
        Text(text).font(.callout)
          .foregroundStyle(overdue ? HaruColors.statusOverdue : .secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  struct CalendarEventDropPayload: Equatable {
    let title: String
    let start: Date?
    let duration: Int?

    static let scheme = "haru-cal-event"

    var encoded: String {
      var components = URLComponents()
      components.scheme = Self.scheme
      components.host = "drop"
      var items = [URLQueryItem(name: "title", value: title)]
      if let start {
        items.append(URLQueryItem(name: "start", value: String(start.timeIntervalSinceReferenceDate)))
      }
      if let duration, duration > 0 {
        items.append(URLQueryItem(name: "duration", value: String(duration)))
      }
      components.queryItems = items
      return components.string ?? title
    }

    static func decode(_ text: String) -> CalendarEventDropPayload? {
      guard let components = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
        components.scheme == Self.scheme,
        let title = components.queryItems?.first(where: { $0.name == "title" })?.value,
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return nil }
      let start = components.queryItems?.first(where: { $0.name == "start" })?.value
        .flatMap(Double.init)
        .map(Date.init(timeIntervalSinceReferenceDate:))
      let duration = components.queryItems?.first(where: { $0.name == "duration" })?.value
        .flatMap(Int.init)
      return CalendarEventDropPayload(title: title, start: start, duration: duration)
    }
  }

  struct TaskDragPreview: View {
    let title: String
    var count: Int = 1
    var icon: String = "circle"
    var tint: Color = Kind.tasks.tint

    var body: some View {
      HStack(spacing: 7) {
        Image(systemName: icon)
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(tint)
        Text(title)
          .font(.system(size: 12.5, weight: .medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .frame(maxWidth: 240, alignment: .leading)
        if count > 1 {
          Text("+\(count - 1)")
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(HaruColors.onPrimaryAction)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(tint, in: Capsule())
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(.regularMaterial, in: .rect(cornerRadius: 8))
      .overlay(
        RoundedRectangle(cornerRadius: 8)
          .stroke(tint.opacity(0.35), lineWidth: 1)
      )
      .shadow(color: HaruColors.blackOverlay(opacity: 0.14), radius: 6, y: 2)
    }
  }

  extension TaskList {
    func droppedTasks(from values: [String], includeTrashed: Bool = false) -> [Todo] {
      let drag = DragSessionCoordinator.shared
      if values.count == 1, values.first == drag.localPayload, !drag.activeTaskIDs.isEmpty {
        let rows = orderedItems(drag.activeTaskIDs).filter { includeTrashed || !$0.trashed }
        return normalizeTaskSelection(rows, all: tasksByID)
      }
      var result: [Todo] = []
      var seen = Set<UUID>()
      let lines = values.flatMap { $0.split(whereSeparator: \.isNewline).map(String.init) }
      for raw in lines {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let id = EntityRef.taskID(trimmed), let row = item(id),
          includeTrashed || !row.trashed
        else { continue }
        if !row.trashed && selecting && selection.contains(row.id) {
          for selectedRow in visible where selection.contains(selectedRow.id) && !selectedRow.trashed {
            if seen.insert(selectedRow.id).inserted { result.append(selectedRow) }
          }
        } else if seen.insert(row.id).inserted {
          result.append(row)
        }
      }
      return normalizeTaskSelection(result, all: tasksByID)
    }

    func droppedCalendarEvents(from values: [String]) -> [CalendarEventDropPayload] {
      values
        .flatMap { $0.split(whereSeparator: \.isNewline).map(String.init) }
        .compactMap { CalendarEventDropPayload.decode($0) }
    }

    @discardableResult
    func moveTasks(_ tasks: [Todo], to section: TaskSection) -> Bool {
      guard !tasks.isEmpty else { return false }
      if let stage = section.stage {
        let needingChange = tasks.filter { self.stage($0).id != stage.id }
        guard !needingChange.isEmpty else { return false }
        let compatible = needingChange.filter { row in
          (project(row)?.stages ?? Stage.standard).contains(where: { $0.id == stage.id })
        }
        guard !compatible.isEmpty else {
          error = "This stage belongs to another project."
          return false
        }
        return changeFromDrop(compatible, "stage", .stage(stage))
      }
      if let day = section.day {
        let needingChange = tasks.filter { row in
          guard let planned = row.planned else { return true }
          return !Calendar.current.isDate(planned, inSameDayAs: day)
        }
        guard !needingChange.isEmpty else { return false }
        return changeFromDrop(needingChange, "schedule", .date(day))
      }
      if let listID = section.listID {
        let needingChange = tasks.filter { $0.collectionID != listID }
        guard !needingChange.isEmpty else { return false }
        return changeFromDrop(needingChange, "project", .project(listID))
      }
      if let mode = filter.grouping, mode != "None", let label = section.label {
        switch mode {
        case "Priority":
          let level: Int? = ["High": 3, "Medium": 2, "Low": 1][label]
          let needingChange = tasks.filter { $0.priority != level }
          guard !needingChange.isEmpty else { return false }
          return changeFromDrop(needingChange, "priority", level.map { .number($0) })
        case "Project":
          if label == "Inbox" {
            let needingChange = tasks.filter { $0.collectionID != nil }
            guard !needingChange.isEmpty else { return false }
            return changeFromDrop(needingChange, "project")
          }
          guard let proj = catalog.groups(.project).first(where: { catalog.label($0.id) == label })
          else { return false }
          let needingChange = tasks.filter { $0.collectionID != proj.id }
          guard !needingChange.isEmpty else { return false }
          return changeFromDrop(needingChange, "project", .project(proj.id))
        case "Section":
          let targetSection = label == "No section" ? nil : label
          let needingChange = tasks.filter { ($0.section?.isEmpty == false ? $0.section : nil) != targetSection }
          guard !needingChange.isEmpty else { return false }
          return changeFromDrop(needingChange, "section", targetSection.map { .text($0) })
        case "Milestone":
          if label == "No milestone" {
            let needingChange = tasks.filter { $0.milestoneID != nil }
            guard !needingChange.isEmpty else { return false }
            return changeFromDrop(needingChange, "milestone")
          }
          var moved = false
          for task in tasks {
            if let milestone = project(task)?.milestones.first(where: { $0.name == label }),
              task.milestoneID != milestone.id
            {
              moved = change([task], "milestone", .project(milestone.id)) || moved
            }
          }
          return moved
        case "Tag":
          if label == "No label" {
            var changed = false
            for task in tasks {
              for tagID in task.tagIDs ?? [] {
                changed = organize([task], "untag", name: tagID) || changed
              }
            }
            return changed
          }
          guard let tag = catalog.groups(.tag).first(where: { catalog.label($0.id) == label })
          else { return false }
          let needingChange = tasks.filter { !($0.tagIDs?.contains(tag.id) == true) }
          guard !needingChange.isEmpty else { return false }
          return organizeDrop(needingChange, "tag", name: tag.id)
        default:
          return false
        }
      }
      if scope == .today, section.label == "Today" {
        let today = Date()
        let needingChange = tasks.filter { row in
          guard let planned = row.planned else { return true }
          return !Calendar.current.isDateInToday(planned)
        }
        guard !needingChange.isEmpty else { return false }
        return changeFromDrop(needingChange, "schedule", .date(today))
      }
      return false
    }

    @discardableResult
    func reorderTasks(_ dragged: [Todo], relativeTo target: Todo, after: Bool = false) -> Bool {
      guard filter.sort == nil else { return false }
      let draggedIDs = Set(dragged.map(\.id))
      guard !draggedIDs.contains(target.id) else { return false }
      let siblings = visible.filter { $0.parentID == target.parentID }
      let moving = siblings.filter { draggedIDs.contains($0.id) }
      guard !moving.isEmpty else { return false }
      var reordered = siblings.filter { !draggedIDs.contains($0.id) }
      guard let targetIndex = reordered.firstIndex(where: { $0.id == target.id }) else {
        return false
      }
      let insertIndex = after ? min(reordered.count, targetIndex + 1) : targetIndex
      reordered.insert(contentsOf: moving, at: insertIndex)
      if reordered.map(\.id) == siblings.map(\.id) { return false }
      let (spec, _) = makeMoveSpec(for: moving, to: nil, parentID: nil, anchorID: target.id,
        after: after, includeOrdering: true)
      return commitTaskMove(moving, spec: spec)
    }

    @discardableResult
    func createTasks(
      from events: [CalendarEventDropPayload],
      in section: TaskSection? = nil,
      projectID: String? = nil,
      plannedOverride: Date? = nil
    ) -> Bool {
      guard !events.isEmpty else { return false }
      var created: [Todo] = []
      for event in events {
        var task = Todo(
          title: event.title,
          planned: plannedOverride ?? section?.day ?? event.start,
          duration: event.duration,
          revision: 1,
          collectionID: projectID ?? section?.listID ?? (group.isEmpty ? nil : group)
        )
        if let stage = section?.stage {
          task.status = stage.id
        } else if let mode = filter.grouping, let label = section?.label {
          switch mode {
          case "Priority":
            task.priority = ["High": 3, "Medium": 2, "Low": 1][label]
          case "Project":
            if label == "Inbox" {
              task.collectionID = nil
            } else if let proj = catalog.groups(.project).first(where: { catalog.label($0.id) == label }) {
              task.collectionID = proj.id
            }
          case "Section":
            task.section = label == "No section" ? nil : label
          case "Tag":
            if let tag = catalog.groups(.tag).first(where: { catalog.label($0.id) == label }) {
              task.tagIDs = [tag.id]
            }
          default:
            break
          }
        } else if scope == .today && task.planned == nil {
          task.planned = Date()
        } else if scope == .inbox {
          task.collectionID = nil
        }
        created.append(task)
      }
      let captured = created
      return submitDrop(action: "capture", write: { try TaskAccess.create(captured) })
    }
  }
#endif
