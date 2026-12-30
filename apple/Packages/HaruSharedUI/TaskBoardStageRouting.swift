#if TASKS
  import Foundation

  extension TaskList {
    /// Aggregate all-tasks boards group by canonical workflow category. A
    /// project board without an active workflow scheme (or Inbox) uses binary
    /// Incomplete / Complete columns. A project board with a workflow scheme
    /// exposes that project's actual configured stages.
    var boardUsesBinaryCompletion: Bool {
      guard boardGrouping == "Status" else { return false }
      if !group.isEmpty {
        return !catalog.hasWorkflow(for: group)
      }
      return scope == .inbox
    }

    var boardUsesCanonicalStages: Bool {
      boardGrouping == "Status" && group.isEmpty && scope != .inbox
    }

    var binaryBoardStages: [Stage] {
      [
        Stage(id: "ready", name: String(localized: "Incomplete"), category: "ready", color: "gray"),
        Stage(id: "done", name: String(localized: "Complete"), category: "done", color: "mint"),
      ]
    }

    var canonicalBoardStages: [Stage] {
      [
        Stage(id: "backlog", name: "Backlog", category: "backlog", color: "gray"),
        Stage(id: "ready", name: "Todo", category: "ready", color: "gray"),
        Stage(id: "started", name: "In progress", category: "started", color: "blue"),
        Stage(id: "done", name: "Done", category: "done", color: "green"),
        Stage(id: "canceled", name: "Canceled", category: "canceled", color: "gray")
      ]
    }

    /// Resolve the stage a task should enter for a canonical category. A task
    /// already in that category keeps its current stage (it is a reorder, not
    /// a status change). Otherwise prefer the canonical stage id, then a
    /// project's unique stage in the category; anything ambiguous is rejected
    /// rather than silently choosing an arbitrary stage.
    func canonicalBoardStage(for row: Todo, category: String) -> Stage? {
      let current = stage(row)
      if current.category == category { return current }
      let stages = workflowStages(for: row)
      if let exact = stages.first(where: { $0.id == category }) { return exact }
      let matches = stages.filter { $0.category == category }
      return matches.count == 1 ? matches[0] : nil
    }

    /// Exact project-specific stage, or nil when the task's workflow does not
    /// own that stage.
    func projectBoardStage(for row: Todo, column target: Stage) -> Stage? {
      let current = stage(row)
      if current.id == target.id { return current }
      return workflowStages(for: row).first { $0.id == target.id }
    }

    struct BoardDropStagePlan {
      /// The single stage written for the whole transaction, or nil when the
      /// drop only reorders/regroups without a status change.
      let destination: Stage?
      /// Rows whose status changes, paired with their resolved project stage.
      let updates: [UUID: Stage]
      var changesStage: Bool { destination != nil && !updates.isEmpty }
    }

    /// Resolve one drop for every dragged task. Nil means forbidden. The whole
    /// selection is accepted or rejected; incompatible members are never
    /// filtered down to a partial move. Because the storage move applies one
    /// stage per transaction, a selection whose projects resolve to different
    /// final stage ids is rejected instead of choosing an arbitrary stage.
    func boardDropStagePlan(_ ids: [UUID], column: TaskBoardColumn) -> BoardDropStagePlan? {
      guard !ids.isEmpty else { return nil }
      guard boardGrouping == "Status" else {
        return BoardDropStagePlan(destination: nil, updates: [:])
      }
      let rows = ids.compactMap { item($0) }.filter { !$0.trashed }
      guard rows.count == ids.count else { return nil }
      if column.canonical || boardUsesCanonicalStages || boardUsesBinaryCompletion {
        var updates = [UUID: Stage]()
        var destination: Stage?
        for row in rows {
          guard let resolved = canonicalBoardStage(for: row, category: column.id) else { return nil }
          if resolved.id != stage(row).id {
            updates[row.id] = resolved
            if let destination, destination.id != resolved.id { return nil }
            destination = resolved
          }
        }
        if let destination {
          let finals = rows.map { updates[$0.id] ?? stage($0) }
          guard finals.allSatisfy({ $0.id == destination.id }) else { return nil }
        }
        return BoardDropStagePlan(destination: destination, updates: updates)
      }
      guard let target = column.stage else { return nil }
      var updates = [UUID: Stage]()
      for row in rows {
        guard projectBoardStage(for: row, column: target) != nil else { return nil }
        if stage(row).id != target.id { updates[row.id] = target }
      }
      return BoardDropStagePlan(destination: updates.isEmpty ? nil : target, updates: updates)
    }

    /// Whole-selection compatibility for a board column, used during hover so
    /// a forbidden destination never looks accepted.
    func boardCanMove(_ ids: [UUID], column: TaskBoardColumn) -> Bool {
      if boardGrouping == "Milestone" {
        return !ids.isEmpty && ids.allSatisfy { id in
          guard let row = item(id), !row.trashed else { return false }
          return column.id.isEmpty
            || project(row)?.milestones.contains(where: { $0.id == column.id }) == true
        }
      }
      return boardDropStagePlan(ids, column: column) != nil
    }

    /// Validate raw drop payloads. Calendar events create new tasks and have
    /// no project-stage constraint.
    func boardCanDrop(_ values: [String], column: TaskBoardColumn) -> Bool {
      if !droppedCalendarEvents(from: values).isEmpty { return true }
      let dropped = droppedTasks(from: values)
      let normalized = normalizeTaskSelection(dropped, all: tasksByID)
      guard !normalized.isEmpty else { return false }
      return boardCanMove(normalized.map(\.id), column: column)
    }
  }
#endif
