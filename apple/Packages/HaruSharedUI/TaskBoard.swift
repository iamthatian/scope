#if TASKS
  import Foundation
  #if HARU_BENCH
    import QuartzCore
  #endif

  // Share one immutable task snapshot across columns, including multi-tag
  // cards. The lazy stacks can diff IDs without copying rich task records.
  struct BoardSlot: Identifiable {
    private let rows: [Todo]
    private let index: Int
    let id: UUID
    var task: Todo { rows[index] }
    var boardRank: Int? { rows[index].boardRank }

    init(_ rows: [Todo], at index: Int) {
      self.rows = rows
      self.index = index
      id = rows[index].id
    }
  }

  struct BoardProjection {
    var isEmpty = true
    var cards = [String: [BoardSlot]]()
    var stages = [Stage]()
    var sections = [String]()
    var expires = Date.distantFuture
  }

  // Only immutable values cross the actor boundary. The two-pane schedule
  // cache stays on the main actor, even when preparing a speculative query.
  private struct BoardRequest {
    let items: [Todo]
    let scope: String
    let end: Date
    let sequential: [String]
    let filter: SearchFilter
    let workflows: [String: [Stage]]
    let deadlines: [String: Date]
    let includeClosed: Bool
    let generation: Int?

    var query: Storage.ScheduleQuery {
      var query = Storage.scheduleQuery(scope: scope, until: end, sequential: sequential,
        filter: filter, workflows: workflows, deadlineEnds: deadlines, includeClosed: includeClosed)
      query.boardOnly = true
      return query
    }
  }

  // Publish the immutable result on the worker itself. A synchronous mount
  // can claim queued work or join a running query without awaiting MainActor.
  final class BoardWork: @unchecked Sendable {
    let key: Data
    let generation: Int?
    private let lock = NSLock()
    private var result: Result<Storage.TaskPlan, Error>?

    init(key: Data, generation: Int?) {
      self.key = key
      self.generation = generation
    }

    fileprivate func run(_ request: BoardRequest) throws -> Storage.TaskPlan {
      try lock.withLock {
        if let result { return try result.get() }
        let value = Result { try request.query.run(request.items, generation: generation, cache: nil) }
        result = value
        return try value.get()
      }
    }
  }

  extension TaskList {
    private var boardRequest: BoardRequest {
      let end = Calendar.current.dateInterval(of: .day, for: Date())!.end
      return BoardRequest(items: items, scope: group.isEmpty ? scope.rawValue : "Project", end: end,
        sequential: catalog.groups(.project).filter { $0.sequential == true }.map(\.id),
        filter: filter, workflows: workflows, deadlines: deadlineEnds(end),
        includeClosed: [.all, .today, .upcoming, .inbox].contains(scope), generation: scheduleGeneration)
    }

    private var cachedBoard: BoardProjection? {
      guard let cached = boardCache, cached.grouping == boardGrouping, cached.hidden == boardHidden,
        cached.filter == filter, cached.value.expires > Date(), attentionDrilldown == nil,
        filter.grouping != "Status" else { return nil }
      return cached.value
    }

    func prepareBoard() async {
      guard !isHistory, scope != .trash, layout != .board, cachedBoard == nil, !items.isEmpty,
        attentionDrilldown == nil, filter.grouping != "Status", !searchLoading else { return }
      let revision = rowsRevision
      let request = boardRequest
      if boardCanUseListPlan(until: request.end) {
        _ = projectBoard(boardListRows(), end: request.end)
        return
      }
      let query = request.query
      guard let key = try? query.encoded() else { return }
      if let generation = request.generation, let cached = scheduleCache.lookup(key, generation: generation) {
        _ = projectBoard((matching(cached), nil), end: request.end)
        return
      }
      if boardWork?.key == key, boardWork?.generation == request.generation { return }
      let job = BoardWork(key: key, generation: request.generation)
      boardWork = job
      defer { if boardWork === job { boardWork = nil } }
      let work = Task.detached(priority: .utility) { try job.run(request) }
      guard let result = try? await work.value, !Task.isCancelled, boardWork === job, revision == rowsRevision,
        request.filter == filter, request.end > Date(), cachedBoard == nil else { return }
      if let generation = request.generation {
        scheduleCache.install(result, request: key, generation: generation, query: query)
      }
      _ = projectBoard((matching(result), nil), end: request.end)
    }

    func boardProjection() throws -> BoardProjection {
      if let cachedBoard { return cachedBoard }
      let request = boardRequest
      #if HARU_BENCH
        let start = CACurrentMediaTime()
      #endif
      let reuse = boardCanUseListPlan(until: request.end)
      let schedule: Storage.TaskPlan
      if reuse {
        schedule = plan
      } else if let job = boardWork, job.generation == request.generation, job.key == (try request.query.encoded()) {
        schedule = try job.run(request)
        if let generation = request.generation {
          scheduleCache.install(schedule, request: job.key, generation: generation, query: request.query)
        }
      } else {
        schedule = try request.query.run(request.items, generation: request.generation, cache: scheduleCache)
      }
      #if HARU_BENCH
        let scheduled = CACurrentMediaTime()
      #endif
      let result = projectBoard(reuse ? boardListRows() : (matching(schedule), nil), end: request.end)
      #if HARU_BENCH
        if ProcessInfo.processInfo.environment["HARU_DENSE_SWITCH"] != nil {
          print(String(format: "Board schedule %.2f ms, projection %.2f ms",
                       (scheduled - start) * 1000, (CACurrentMediaTime() - scheduled) * 1000))
        }
      #endif
      return result
    }

    private func projectBoard(_ source: (rows: [Todo], indices: [Int]?), end: Date) -> BoardProjection {
      let rows = source.rows
      let showArchived = boardHidden
      let now = Date()
      let calendar = Calendar.current
      var expires = end
      var hasRank = false
      var stages = [Stage]()
      var known = Set<String>()
      let stageIDs = self.plan.stages
      let mode = boardGrouping
      var buckets = [String: [BoardSlot]]()
      for offset in 0..<(source.indices?.count ?? rows.count) {
        let index = source.indices?[offset] ?? offset
        let row = rows[index]
        let slot = BoardSlot(rows, at: index)
        if !showArchived, let closed = row.completed ?? row.canceled,
          let days = propertyRecord(row.collectionID)?.planning?.archiveDays, days > 0 {
          if let cutoff = calendar.date(byAdding: .day, value: -days, to: now), closed < cutoff { continue }
          if let expiry = calendar.date(byAdding: .day, value: days, to: closed) {
            expires = min(expires, expiry)
          }
        }
        if row.boardRank != nil { hasRank = true }
        let key: String
        switch mode {
        case "Section": key = row.section ?? ""
        case "Priority": key = String(row.priority ?? 0)
        case "Project": key = row.collectionID ?? ""
        case "Milestone": key = row.milestoneID ?? ""
        case "Tag":
          if let tags = row.tagIDs, !tags.isEmpty {
            for tag in Set(tags) where !tag.isEmpty { buckets[tag, default: []].append(slot) }
            continue
          }
          key = ""
        default:
          key = stageIDs?[row.id.uuidString] ?? "ready"
          if known.insert(key).inserted { stages.append(self.stage(row)) }
        }
        buckets[key, default: []].append(slot)
      }
      if hasRank && filter.sort == nil {
        for key in buckets.keys {
          buckets[key]?.sort { ($0.boardRank ?? Int.max) < ($1.boardRank ?? Int.max) }
        }
      }
      let names = mode == "Section" ? buckets.keys.filter {
        !$0.trimmingCharacters(in: .whitespaces).isEmpty
      }.sorted() : []
      let value = BoardProjection(isEmpty: buckets.isEmpty, cards: buckets, stages: stages,
                                  sections: names, expires: expires)
      boardCache = (boardGrouping, boardHidden, filter, value)
      return value
    }
  }

  struct TaskBoardColumn: Identifiable {
      var id: String
      var title: String
      var stage: Stage?
    }

  @MainActor protocol BoardOperations {
    var w: TaskList { get }
    var projection: BoardProjection { get nonmutating set }
    var targetedColumnID: String? { get }
    var targetedCardID: UUID? { get }
    func load()
  }

  extension BoardOperations {
    typealias Column = TaskBoardColumn
    var grouping: String { w.boardGrouping }
    var lanes: String { w.boardLanes }
    var hidden: Bool { w.boardHidden }
    var columns: [Column] {
      switch grouping {
      case "Section":
        let names = projection.sections
        return [Column(id: "", title: "No section")] + names.map { Column(id: $0, title: $0) }
      case "Priority":
        return (0...3).reversed().map {
          Column(id: String($0), title: ["No priority", "Low", "Medium", "High"][$0])
        }
      case "Project":
        return [Column(id: "", title: "Inbox")]
          + w.catalog.groups(.project).map { Column(id: $0.id, title: $0.name) }
      case "Milestone":
        return [Column(id: "", title: "No milestone")]
          + w.catalog.groups(.project).filter { w.group.isEmpty || w.group == $0.id }.flatMap { p in
            (p.planning?.milestones ?? []).map { m in
              Column(id: m.id, title: w.group.isEmpty ? p.name + " / " + m.name : m.name)
            }
          }
      case "Tag":
        return [Column(id: "", title: "No label")]
          + w.catalog.groups(.tag).map { Column(id: $0.id, title: $0.name) }
      default:
        var stages = w.currentProject?.planning?.stages ?? Stage.standard
        var known = Set(stages.map(\.id))
        for stage in projection.stages where known.insert(stage.id).inserted { stages.append(stage) }
        return stages.filter { s in
          hidden || !s.hidden || (w.scope == .canceled && s.category == "canceled")
            || (w.plan.requestedStages?.contains(s.id) == true)
        }.map {
          Column(id: $0.id, title: $0.name, stage: $0)
        }
      }
    }
    func move(_ r: Todo, within cards: [BoardSlot], column key: String, to index: Int) -> Bool {
      guard w.filter.sort == nil, let start = cards.firstIndex(where: { $0.id == r.id }),
        cards.indices.contains(index), start != index
      else { return false }
      var spec = TaskMoveSpec()
      spec.orderField = "boardRank"
      spec.siblingIDs = cards.map { $0.id.uuidString }
      spec.anchorID = cards[index].id.uuidString
      spec.after = start < index
      guard w.commitTaskDrop([r], spec: spec, actionLabel: "boardRank", finish: { _ in load() })
      else { return false }
      var reordered = cards
      reordered.insert(reordered.remove(at: start), at: index)
      let laneIDs = Set(cards.map(\.id))
      var replacement = reordered.makeIterator()
      projection.cards[key] = projection.cards[key]?.map { laneIDs.contains($0.id) ? (replacement.next() ?? $0) : $0 }
      return true
    }
    func drop(_ task: Todo, _ c: Column) -> Bool {
      switch grouping {
      case "Section":
        return w.change([task], "section", c.id.isEmpty ? nil : .text(c.id))
      case "Priority":
        return w.change([task], "priority", c.id == "0" ? nil : .number(Int(c.id) ?? 0))
      case "Project": return w.change([task], "project", c.id.isEmpty ? nil : .project(c.id))
      case "Milestone":
        guard c.id.isEmpty || w.project(task)?.milestones.contains(where: { $0.id == c.id }) == true
        else {
          w.error = "Choose a milestone in this task’s project."
          return false
        }
        return w.change([task], "milestone", c.id.isEmpty ? nil : .project(c.id))
      case "Tag": return !c.id.isEmpty && w.organize([task], "tag", name: c.id)
      default:
        guard let s = c.stage, w.stage(task).id != s.id else { return false }
        if !(w.project(task)?.stages ?? Stage.standard).contains(where: { $0.id == s.id }) {
          w.error = "This stage belongs to another project."
          return false
        }
        return w.change([task], "stage", .stage(s))
      }
    }
    func dropTasks(_ dropped: [Todo], into c: Column) -> Bool {
      let normalized = normalizeTaskSelection(dropped, all: w.tasksByID)
      guard !normalized.isEmpty else { return false }
      func transfer(_ moving: [Todo], spec: TaskMoveSpec, actionLabel: String) -> Bool {
        guard w.commitTaskDrop(moving, spec: spec, actionLabel: actionLabel, finish: { _ in load() })
        else { return false }
        let ids = Set(moving.map(\.id))
        var preview = projection.cards
        for key in preview.keys { preview[key]?.removeAll { ids.contains($0.id) } }
        preview[c.id, default: []].append(contentsOf: moving.map { row in
          var next = row
          if let stage = c.stage { next.status = stage.id }
          return BoardSlot([next], at: 0)
        })
        projection.cards = preview
        return true
      }
      switch grouping {
      case "Section":
        var spec = TaskMoveSpec()
        spec.section = c.id.isEmpty ? .clear : .set(c.id)
        return transfer(normalized, spec: spec, actionLabel: "section")
      case "Priority":
        let level = Int(c.id) ?? 0
        var spec = TaskMoveSpec()
        spec.priority = level > 0 ? .set(level) : .clear
        return transfer(normalized, spec: spec, actionLabel: "priority")
      case "Project":
        var spec = TaskMoveSpec()
        spec.project = c.id.isEmpty ? .clear : .set(c.id)
        return transfer(normalized, spec: spec, actionLabel: "project")
      case "Milestone":
        let compatible = normalized.filter {
          c.id.isEmpty || w.project($0)?.milestones.contains(where: { $0.id == c.id }) == true
        }
        guard !compatible.isEmpty else {
          w.error = "Choose a milestone in this task’s project."
          return false
        }
        var spec = TaskMoveSpec()
        spec.milestone = c.id.isEmpty ? .clear : .set(c.id)
        return transfer(compatible, spec: spec, actionLabel: "milestone")
      case "Tag":
        return !c.id.isEmpty && w.organizeDrop(normalized, "tag", name: c.id)
      default:
        guard let s = c.stage else { return false }
        let needing = normalized.filter { w.stage($0).id != s.id }
        guard !needing.isEmpty else { return false }
        let compatible = needing.filter {
          (w.project($0)?.stages ?? Stage.standard).contains(where: { $0.id == s.id })
        }
        guard !compatible.isEmpty else {
          w.error = "This stage belongs to another project."
          return false
        }
        var spec = TaskMoveSpec()
        spec.stage = s
        return transfer(compatible, spec: spec, actionLabel: "stage")
      }
    }
    func columnContext(_ c: Column) -> TaskCreationContext {
      var ctx = TaskCreationContext(
        origin: .boardGroup,
        projectId: w.group.isEmpty ? w.filter.collection : w.group
      )
      switch grouping {
      case "Section":
        ctx.section = c.id.isEmpty ? nil : c.id
      case "Priority":
        let p = Int(c.id) ?? 0
        ctx.priority = p > 0 ? p : nil
      case "Project":
        ctx.projectId = c.id.isEmpty ? nil : c.id
      case "Milestone":
        if !c.id.isEmpty,
          let owner = w.catalog.groups(.project).first(where: {
            $0.planning?.milestones.contains(where: { $0.id == c.id }) == true
          })
        {
          ctx.projectId = owner.id
          ctx.milestoneId = c.id
        }
      case "Tag":
        if !c.id.isEmpty { ctx.labelIds = [c.id] }
      default:
        ctx.statusId = c.id
      }
      return ctx
    }
    // A stage change needs the same card contents during hover and while
    // waiting for storage. Leave the source mounted for the drag session.
    func incomingCard(_ column: Column, existing: [BoardSlot]) -> Todo? {
      let drag = DragSessionCoordinator.shared
      guard targetedColumnID == column.id, lanes == "None",
        drag.activeTaskIDs.count == 1, let id = drag.activeTaskIDs.first,
        !existing.contains(where: { $0.id == id }), var row = w.item(id),
        let stage = column.stage, stage.category != "done", stage.category != "canceled",
        (w.project(row)?.stages ?? Stage.standard).contains(where: { $0.id == stage.id })
      else { return nil }
      row.status = stage.id
      return row
    }

    func commitColumnDrop(_ values: [String], column c: Column) -> Bool {
      let events = w.droppedCalendarEvents(from: values)
      if !events.isEmpty {
        let ok = w.createTasks(from: events)
        DragSessionCoordinator.shared.endDrag(committed: ok)
        return ok
      }
      let dropped = w.droppedTasks(from: values)
      let ok = dropTasks(dropped, into: c)
      DragSessionCoordinator.shared.endDrag(committed: ok)
      return ok
    }

    // Keep the drop targets keyed to the original lane. Hovering an item
    // previews the very same rotation that move(_:within:column:to:) commits.
    func previewCards(_ cards: [BoardSlot]) -> [UUID: Todo] {
      guard let target = targetedCardID, w.filter.sort == nil else { return [:] }
      let ids = DragSessionCoordinator.shared.activeTaskIDs
      guard ids.count == 1, let from = cards.firstIndex(where: { $0.id == ids.first }),
        let to = cards.firstIndex(where: { $0.id == target }), from != to else { return [:] }
      var result = [target: cards[from].task]
      for i in min(from, to)..<max(from, to) {
        let a = cards[i], b = cards[i + 1]
        if from < to { result[a.id] = b.task } else { result[b.id] = a.task }
      }
      return result
    }

    func commitCardDrop(_ values: [String], id: UUID, cards: [BoardSlot], column c: Column) -> Bool {
      let dropped = w.droppedTasks(from: values)
      guard !dropped.isEmpty,
        let index = cards.firstIndex(where: { $0.id == id })
      else {
        DragSessionCoordinator.shared.endDrag(committed: false)
        return false
      }
      let ok: Bool
      if dropped.count == 1, let task = dropped.first, cards.contains(where: { $0.id == task.id }) {
        ok = move(task, within: cards, column: c.id, to: index)
      } else {
        ok = dropTasks(dropped, into: c)
      }
      DragSessionCoordinator.shared.endDrag(committed: ok)
      return ok
    }
  }
#endif
