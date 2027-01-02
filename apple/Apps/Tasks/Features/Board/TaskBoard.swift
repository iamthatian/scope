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
        sequential: catalog.groups(.project).filter { catalog.effectiveSequential(for: $0.id) }.map(\.id),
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
          let stage = self.stage(row)
          if mode == "Status" && boardUsesBinaryCompletion {
            key = row.completed != nil ? "done" : (row.canceled != nil ? "canceled" : "ready")
          } else if mode == "Status" && boardUsesCanonicalStages {
            key = stage.category
          } else {
            key = stageIDs?[row.id.uuidString] ?? stage.id
          }
          if known.insert(stage.id).inserted { stages.append(stage) }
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
      /// True for an aggregate board's canonical category column; its id is a
      /// workflow category, not a stage belonging to one project.
      var canonical: Bool = false
    }

  @MainActor protocol BoardOperations {
    var w: TaskList { get }
    var projection: BoardProjection { get nonmutating set }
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
        if w.boardUsesBinaryCompletion {
          return w.binaryBoardStages.map {
            Column(id: $0.category, title: $0.name, stage: $0, canonical: true)
          }
        }
        let canonical = w.boardUsesCanonicalStages
        let stages = canonical
          ? w.canonicalBoardStages
          : (w.currentProject.map { w.catalog.effectiveStages(for: $0.id) } ?? Stage.standard)
        return stages.filter { s in
          hidden || !s.hidden || (w.scope == .canceled && s.category == "canceled")
            || (w.plan.requestedStages?.contains(s.id) == true)
        }.map {
          Column(id: canonical ? $0.category : $0.id, title: $0.name, stage: $0,
            canonical: canonical)
        }
      }
    }

    /// Preflight used during hover and by commit. Whole selection only.
    @MainActor
    func boardCanDrop(_ values: [String], column c: Column) -> Bool {
      w.boardCanDrop(values, column: c)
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
    /// Canonical destination for a column drop. Passing a card inserts before
    /// it; omitting one appends after the column's remaining cards.
    @MainActor
    func boardDestination(_ c: Column, beforeCardID: UUID? = nil) -> TaskDropDestination {
      let active = DragSessionCoordinator.shared.activeTaskIDSet
      let remaining = (projection.cards[c.id] ?? []).filter { !active.contains($0.id) }
      let index: Int
      if let beforeCardID, let found = remaining.firstIndex(where: { $0.id == beforeCardID }) {
        index = found
      } else {
        index = remaining.count
      }
      return TaskDropDestination(
        containerID: c.id,
        parentID: nil,
        beforeID: index < remaining.count ? remaining[index].id : nil,
        afterID: index > 0 ? remaining[index - 1].id : nil,
        depth: 0
      )
    }

    /// Both hover placement and the write are derived from one destination.
    /// Metadata/grouping and board rank are submitted in a single task move
    /// transaction, so manual order is retained when a card changes column.
    @MainActor
    func commitBoardDrop(_ values: [String], to destination: TaskDropDestination?, column c: Column) -> Bool {
      let events = w.droppedCalendarEvents(from: values)
      if !events.isEmpty {
        let ok = w.createTasks(from: events)
        DragSessionCoordinator.shared.endDrag(committed: ok)
        return ok
      }
      let dropped = w.droppedTasks(from: values)
      let normalized = normalizeTaskSelection(dropped, all: w.tasksByID)
      guard !normalized.isEmpty else { return false }
      let target = destination?.containerID == c.id ? destination! : boardDestination(c)
      return commitBoardMove(normalized, to: target, column: c)
    }

    @MainActor
    private func commitBoardMove(_ normalized: [Todo], to destination: TaskDropDestination, column c: Column) -> Bool {
      if grouping == "Tag" {
        return !c.id.isEmpty && w.organizeDrop(normalized, "tag", name: c.id)
      }

      var moving = normalized
      var spec = TaskMoveSpec()
      var actionLabel = "move"
      var metadataChanged = false

      switch grouping {
      case "Section":
        let target: String? = c.id.isEmpty ? nil : c.id
        let changed = moving.contains { ($0.section?.isEmpty == false ? $0.section : nil) != target }
        if changed {
          spec.section = target.map { .set($0) } ?? .clear
          moving = moving.map { row in
            var next = row
            next.section = target
            return next
          }
          actionLabel = "section"
          metadataChanged = true
        }
      case "Priority":
        let level = Int(c.id) ?? 0
        let changed = moving.contains { ($0.priority ?? 0) != level }
        if changed {
          spec.priority = level > 0 ? .set(level) : .clear
          moving = moving.map { row in
            var next = row
            next.priority = level > 0 ? level : nil
            return next
          }
          actionLabel = "priority"
          metadataChanged = true
        }
      case "Project":
        let target: String? = c.id.isEmpty ? nil : c.id
        let changed = moving.contains { ($0.collectionID?.isEmpty == false ? $0.collectionID : nil) != target }
        if changed {
          spec.project = target.map { .set($0) } ?? .clear
          moving = moving.map { row in
            var next = row
            next.project = target ?? ""
            return next
          }
          actionLabel = "project"
          metadataChanged = true
        }
      case "Milestone":
        let compatible = moving.allSatisfy {
          c.id.isEmpty || w.project($0)?.milestones.contains(where: { $0.id == c.id }) == true
        }
        guard compatible else {
          w.error = "Choose a milestone in this task’s project."
          return false
        }
        let target: String? = c.id.isEmpty ? nil : c.id
        let changed = moving.contains { $0.milestoneID != target }
        if changed {
          spec.milestone = target.map { .set($0) } ?? .clear
          moving = moving.map { row in
            var next = row
            next.milestoneID = target
            return next
          }
          actionLabel = "milestone"
          metadataChanged = true
        }
      default:
        guard let plan = w.boardDropStagePlan(moving.map(\.id), column: c) else {
          w.error = c.canonical || w.boardUsesCanonicalStages
            ? "These tasks do not share a stage in this workflow. Move them separately."
            : "This stage belongs to another project."
          return false
        }
        if let destination = plan.destination {
          // Every moved row finishes in the same stage id, so the storage
          // transaction can update status and board rank atomically.
          spec.stage = destination
          let updates = plan.updates
          moving = moving.map { row in
            guard let next = updates[row.id] else { return row }
            var copy = row
            copy.status = next.id
            return copy
          }
          actionLabel = "stage"
          metadataChanged = true
        }
      }

      let movingIDs = Set(moving.map(\.id))
      let existing = (projection.cards[c.id] ?? []).filter { !movingIDs.contains($0.id) }
      let requestsOrder = w.filter.sort == nil
      var insertion = 0
      if let before = destination.beforeID, let index = existing.firstIndex(where: { $0.id == before }) {
        insertion = index
      } else if let after = destination.afterID, let index = existing.firstIndex(where: { $0.id == after }) {
        insertion = index + 1
      } else if destination.beforeID != nil || destination.afterID != nil {
        // The anchor is no longer in this column; append rather than lose the drop.
        insertion = existing.count
      }

      if requestsOrder {
        spec.orderField = "boardRank"
        spec.siblingIDs = existing.map(\.id.uuidString)
        if let before = destination.beforeID, existing.contains(where: { $0.id == before }) {
          spec.anchorID = before.uuidString
          spec.after = false
        } else if let after = destination.afterID, existing.contains(where: { $0.id == after }) {
          spec.anchorID = after.uuidString
          spec.after = true
        } else {
          spec.anchorID = nil
          spec.after = false
        }
        var desired = existing.map(\.id)
        desired.insert(contentsOf: moving.map(\.id), at: min(insertion, desired.count))
        if !metadataChanged && desired == (projection.cards[c.id] ?? []).map(\.id) {
          return false
        }
      } else if !metadataChanged {
        return false
      }

      guard w.commitTaskDrop(moving, spec: spec, actionLabel: actionLabel, finish: { _ in load() })
      else { return false }

      // Keep the optimistic projection in the same order the atomic write
      // requested. The next load replaces it with the persisted rows.
      var preview = projection.cards
      for key in preview.keys { preview[key]?.removeAll { movingIDs.contains($0.id) } }
      var rows = preview[c.id] ?? []
      let slots = moving.map { BoardSlot([$0], at: 0) }
      rows.insert(contentsOf: slots, at: min(insertion, rows.count))
      preview[c.id] = rows
      projection.cards = preview
      return true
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
        if c.canonical || w.boardUsesCanonicalStages {
          let projectId = ctx.projectId
          let stages = projectId.map { w.catalog.effectiveStages(for: $0) } ?? Stage.standard
          let category = c.id
          let stage = stages.first { $0.id == category }
            ?? {
              let matches = stages.filter { $0.category == category }
              return matches.count == 1 ? matches[0] : nil
            }()
            ?? Stage.standard.first { $0.id == category }
          ctx.statusId = stage?.id ?? category
        } else {
          ctx.statusId = c.id
        }
      }
      return ctx
    }
  }
#endif
