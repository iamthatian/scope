#if TASKS
  import SwiftUI

  // MARK: - Task Row Geometry

  /// Single source of truth for the permanent leading-edge geometry of task list rows.
  /// Selection stays pinned to the leading lane independently of nesting depth, while
  /// priority, lifecycle, and title shift strictly by `depth * indentation`.
  enum TaskRowMetrics {
    static let rowHighlightInset: CGFloat = 14
    static let leadingInset: CGFloat = 8
    static let rowLeading: CGFloat = rowHighlightInset + leadingInset
    static let selectionLane: CGFloat = 24
    static let selectionGlyph: CGFloat = 14
    static let priorityLane: CGFloat = 24
    static let priorityGlyph: CGFloat = 12
    static let completionLane: CGFloat = 22
    static let completionGlyph: CGFloat = 16
    static var indentation: CGFloat { DragDropTuning.indentStep }
    static let titleSpacing: CGFloat = 6
    static let propertySpacing: CGFloat = 5
    static let rowHeight: CGFloat = 34
    static let maxVisualDepth: Int = 6

    static func clampedDepth(_ depth: Int) -> Int {
      min(max(0, depth), maxVisualDepth)
    }

    static var selectionCenterX: CGFloat {
      rowLeading + selectionLane / 2
    }

    static func outlineX(depth: Int) -> CGFloat {
      rowLeading + selectionLane + CGFloat(clampedDepth(depth)) * indentation
    }

    static func hierarchyGuideX(parentDepth: Int) -> CGFloat {
      outlineX(depth: parentDepth) + indentation / 2
    }

    static func priorityCenterX(depth: Int) -> CGFloat {
      outlineX(depth: depth) + priorityLane / 2
    }

    static func completionCenterX(depth: Int, showsPriority: Bool = false) -> CGFloat {
      outlineX(depth: depth) + (showsPriority ? priorityLane : 0) + completionLane / 2
    }

    static func titleX(depth: Int, showsPriority: Bool = false) -> CGFloat {
      outlineX(depth: depth) + (showsPriority ? priorityLane : 0) + completionLane + titleSpacing
    }
  }

  /// Resolved leading layout shared by the native list, inline creators, drag
  /// previews, rename fields and accessibility frames.
  struct TaskLeadingLayout: Equatable {
    let showsPriority: Bool

    var priorityWidth: CGFloat {
      showsPriority ? TaskRowMetrics.priorityLane : 0
    }

    func priorityX(depth: Int) -> CGFloat {
      TaskRowMetrics.outlineX(depth: depth)
    }

    func priorityCenterX(depth: Int) -> CGFloat {
      priorityX(depth: depth) + TaskRowMetrics.priorityLane / 2
    }

    func completionX(depth: Int) -> CGFloat {
      priorityX(depth: depth) + priorityWidth
    }

    func completionCenterX(depth: Int) -> CGFloat {
      completionX(depth: depth) + TaskRowMetrics.completionLane / 2
    }

    func contentX(depth: Int) -> CGFloat {
      completionX(depth: depth) + TaskRowMetrics.completionLane + TaskRowMetrics.titleSpacing
    }

    /// Leading edge of the task's visual bounds (immediately before the first
    /// permanent priority/status control, excluding the transient selection
    /// checkbox gutter at x=27..41). Shared by drag snapshot, insertion
    /// placeholder and settlement destination (row hover/selection highlights
    /// encompass the checkbox gutter via `TaskRowMetrics.rowHighlightInset`).
    func visualStartX(depth: Int) -> CGFloat {
      priorityX(depth: depth) - 4
    }

    func visualRect(depth: Int, width: CGFloat, y: CGFloat, height: CGFloat) -> CGRect {
      let startX = visualStartX(depth: depth)
      let trailingInset = TaskRowMetrics.rowHighlightInset
      return CGRect(
        x: startX,
        y: y,
        width: max(0, width - startX - trailingInset),
        height: height
      )
    }
  }

  /// Rows are occurrences in a section's visible preorder, including composers and slots.
  struct TaskHierarchyIndex {
    struct Node: Equatable {
      let section: Int
      let depth: Int
      let task: UUID?
      var parentID: UUID? = nil
    }

    let nodes: [Node?]
    let parents: [Int?]
    let ends: [Int]

    init(_ nodes: [Node?] = []) {
      self.nodes = nodes
      var parents = Array<Int?>(repeating: nil, count: nodes.count)
      var ends = Array(nodes.indices)
      var stack: [Int] = []
      for (row, node) in nodes.enumerated() {
        while let last = stack.last {
          if let node, let ancestor = nodes[last], ancestor.section == node.section,
            ancestor.depth + 1 == node.depth, ancestor.task == node.parentID { break }
          ends[stack.removeLast()] = row - 1
        }
        guard let node else { continue }
        parents[row] = stack.last
        if node.task != nil { stack.append(row) }
      }
      for row in stack { ends[row] = nodes.count - 1 }
      self.parents = parents
      self.ends = ends
    }

    func owner(at row: Int, collapsed: Set<UUID>) -> Int? {
      guard nodes.indices.contains(row), let node = nodes[row] else { return nil }
      if ends[row] > row { return row }
      if let id = node.task, collapsed.contains(id) { return nil }
      return parents[row]
    }
  }

  struct TaskHierarchyGeometry {
    let wash: CGRect
    let guide: CGRect

    init(depth: Int, parent: CGRect, last: CGRect, placeholder: Bool,
      width: CGFloat, rtl: Bool, scale: CGFloat, backingOriginX: CGFloat = 0) {
      var rect = TaskLeadingLayout(showsPriority: false).visualRect(depth: depth,
        width: width, y: parent.minY + 1, height: max(0, last.maxY - parent.minY - 2))
      if rtl { rect.origin.x = width - rect.maxX }
      wash = rect
      let logical = TaskRowMetrics.hierarchyGuideX(parentDepth: depth)
      let x = rtl ? width - logical : logical
      let start = parent.maxY + 2
      let limit = rect.maxY - 8
      let end = placeholder ? limit : min(limit,
        last.minY + (TaskRowMetrics.rowHeight + TaskRowMetrics.completionGlyph) / 2)
      // A filled one-pixel rect has butt ends and no stroke-cap overhang.
      guide = CGRect(x: (floor(x * scale + backingOriginX) - backingOriginX) / scale,
        y: start, width: 1 / scale, height: max(0, end - start))
    }
  }

  // MARK: - Subtree Selection Normalization

  /// Removes any task whose ancestor is also present in `tasks`, preserving relative order.
  /// Prevents duplicating or flattening subtrees during multi-selection drags.
  func normalizeTaskSelection(_ tasks: [Todo], all: [UUID: Todo]) -> [Todo] {
    let selectedIDs = Set(tasks.map { $0.id.uuidString })
    return tasks.filter { row in
      var currentParent = row.parentID
      var guardCount = 0
      while let pid = currentParent, !pid.isEmpty {
        if selectedIDs.contains(pid) { return false }
        guardCount += 1
        if guardCount > 64 { break }
        currentParent = UUID(uuidString: pid).flatMap { all[$0]?.parentID }
      }
      return true
    }
  }

  /// Returns true if `candidateID` is `ancestorID` or a descendant of `ancestorID`.
  func isTaskDescendant(_ candidateID: UUID, ofAny ancestorIDs: Set<UUID>, all: [UUID: Todo]) -> Bool {
    if ancestorIDs.contains(candidateID) { return true }
    var current = all[candidateID]?.parentID
    var guardCount = 0
    while let pid = current, !pid.isEmpty {
      if let uuid = UUID(uuidString: pid), ancestorIDs.contains(uuid) {
        return true
      }
      guardCount += 1
      if guardCount > 64 { break }
      current = UUID(uuidString: pid).flatMap { all[$0]?.parentID }
    }
    return false
  }

  // A filtered root can still have a parent in storage.
  func taskChildDepth(_ parent: UUID, all: [UUID: Todo]) -> Int? {
    taskChildDepth(parent) { all[$0] }
  }

  private func taskChildDepth(_ parent: UUID, lookup: (UUID) -> Todo?) -> Int? {
    var seen = Set<UUID>()
    var current: UUID? = parent
    while let id = current {
      guard seen.insert(id).inserted, let row = lookup(id), !row.trashed else { return nil }
      current = row.parentID.flatMap(UUID.init(uuidString:))
    }
    return seen.count
  }

  /// Computes the maximum relative depth below `roots` across all descendants
  /// (including collapsed ones), with cycle protection.
  func taskSubtreeDepth(_ roots: [Todo], all: [UUID: Todo]) -> Int {
    guard !roots.isEmpty else { return 0 }
    var childrenByParent: [String: [UUID]] = [:]
    for task in all.values {
      if let pid = task.parentID, !pid.isEmpty {
        childrenByParent[pid, default: []].append(task.id)
      }
    }
    var deepest = 0
    var visited = Set<UUID>()
    var stack: [(UUID, Int)] = roots.map { ($0.id, 0) }
    while let (id, relDepth) = stack.popLast() {
      guard visited.insert(id).inserted else { continue }
      if relDepth > deepest { deepest = relDepth }
      if let kids = childrenByParent[id.uuidString] {
        for kid in kids { stack.append((kid, relDepth + 1)) }
      }
    }
    return deepest
  }

  // MARK: - Task List Spatial Drop Resolver

  struct TaskListDropDecision: Equatable {
    let proposal: DropProposal
    let destination: TaskDropDestination?
    let isValid: Bool
    let isNestingIntoTarget: Bool
    let resolvedIndentLevel: Int

    var targetParentID: String? { destination?.parentID }
    var anchorID: UUID? { destination?.anchorID }
    var after: Bool { destination?.insertAfter ?? false }
  }

  enum ListDropIntent: Equatable {
    case ordinary
    case appendChild(parentID: UUID)
  }

  enum TaskListDropResolver {
    // Preserve the list's existing move limit independently of the drawing clamp.
    static let maximumMoveDepth = Int(haruMaxTaskDepth())

    static func resolve(
      draggedIDs: Set<UUID>,
      targetRow: Todo,
      targetDepth: Int,
      rowHeight: CGFloat,
      location: CGPoint,
      allByID: [UUID: Todo],
      isManuallySorted: Bool,
      isGrouped: Bool,
      sectionID: String?,
      previousProposal: DropProposal = .none,
      intent: ListDropIntent = .ordinary,
      draggedSubtreeDepth: Int = 0
    ) -> TaskListDropDecision {
      let containerID = sectionID ?? ""
      // Reject dropping onto self or any descendant of a dragged task.
      if targetRow.trashed || !draggedIDs.isEmpty && isTaskDescendant(targetRow.id, ofAny: draggedIDs, all: allByID) {
        return TaskListDropDecision(
          proposal: .invalid,
          destination: nil,
          isValid: false,
          isNestingIntoTarget: false,
          resolvedIndentLevel: targetDepth
        )
      }

      // Linear sorting/grouping rule:
      // - Auto-sorted + ungrouped: disallow arbitrary reordering.
      // - Auto-sorted + grouped: allow cross-group move (highlight section, auto-position).
      if !isManuallySorted {
        if isGrouped, let sectionID {
          return TaskListDropDecision(
            proposal: .containerHighlight(targetID: sectionID),
            destination: nil,
            isValid: true,
            isNestingIntoTarget: false,
            resolvedIndentLevel: targetDepth
          )
        }
        return TaskListDropDecision(
          proposal: .invalid,
          destination: nil,
          isValid: false,
          isNestingIntoTarget: false,
          resolvedIndentLevel: targetDepth
        )
      }

      let safeHeight = max(24, rowHeight)
      // Only retain the edge while still over the same row. Fresh entries
      // and ordinary clicks never inherit the previous target's deadband.
      var threshold = safeHeight * 0.5
      if case .taskDestination(let previous) = previousProposal,
        previous.containerID == containerID {
        let previousTarget = previous.beforeID ?? previous.afterID
        if previousTarget == targetRow.id {
          let margin = min(5, safeHeight * 0.1)
          threshold += previous.insertAfter ? -margin : margin
        }
      }
      let placeAfter = location.y >= threshold

      let invalid = TaskListDropDecision(proposal: .invalid, destination: nil, isValid: false,
        isNestingIntoTarget: false, resolvedIndentLevel: targetDepth)
      let nesting = intent != .ordinary
      let parent = nesting ? targetRow.id.uuidString : targetRow.parentID
      var depth = targetDepth + (nesting ? 1 : 0)
      if let parent {
        guard let id = UUID(uuidString: parent), let actual = taskChildDepth(id, all: allByID)
        else { return invalid }
        depth = max(depth, actual)
      }
      if depth + max(0, draggedSubtreeDepth) > maximumMoveDepth,
        nesting || draggedIDs.contains(where: { allByID[$0]?.parentID != parent }) { return invalid }
      if case .appendChild(let id) = intent {
        guard id == targetRow.id else { return invalid }
        let nestedIndent = targetDepth + 1
        let destination = TaskDropDestination(
          containerID: containerID,
          parentID: targetRow.id.uuidString,
          beforeID: nil,
          afterID: nil,
          depth: nestedIndent
        )
        return TaskListDropDecision(
          proposal: .taskDestination(destination),
          destination: destination,
          isValid: true,
          isNestingIntoTarget: true,
          resolvedIndentLevel: nestedIndent
        )
      }

      // Standard sibling reorder at the target row's hierarchy level.
      let destination = TaskDropDestination(
        containerID: containerID,
        parentID: targetRow.parentID,
        beforeID: placeAfter ? nil : targetRow.id,
        afterID: placeAfter ? targetRow.id : nil,
        depth: targetDepth
      )
      return TaskListDropDecision(
        proposal: .taskDestination(destination),
        destination: destination,
        isValid: true,
        isNestingIntoTarget: false,
        resolvedIndentLevel: targetDepth
      )
    }
  }

  // MARK: - Faithful Drag Previews

  /// Row-faithful task drag preview that preserves the task's completion indicator,
  /// title, priority tint, and compact metadata while clamping wide rows cleanly.
  struct TaskRowDragPreview: View {
    let row: Todo
    var count: Int = 1
    var width: CGFloat? = nil

    private var isCompleted: Bool { row.completed != nil }
    private var isCanceled: Bool { row.canceled != nil }

    private var circleColor: Color {
      if isCompleted { return Kind.tasks.tint }
      if isCanceled { return .secondary }
      return .secondary
    }

    private var maxPreviewWidth: CGFloat {
      if let width {
        return min(max(width, 180), 300)
      }
      return 280
    }

    var body: some View {
      HStack(spacing: 8) {
        if let priority = row.priority {
          TaskPriorityGlyphView(glyph: TaskPriorityGlyph(priority: priority), size: 12)
            .frame(width: 18)
        }
        Image(
          systemName: isCanceled
            ? "xmark.circle"
            : isCompleted ? "checkmark.circle.fill" : "circle"
        )
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(circleColor)

        Text(row.name)
          .font(.system(size: 13.5, weight: .medium))
          .foregroundStyle(isCompleted || isCanceled || row.title.isEmpty ? .secondary : .primary)
          .strikethrough(isCompleted || isCanceled, color: .secondary)
          .lineLimit(1)

        if let duration = row.estimate {
          Text("\(duration)m")
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
        }

        if count > 1 {
          Text("\(count)")
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(HaruColors.onPrimaryAction)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(Kind.tasks.tint, in: Capsule())
        }
      }
      .padding(.horizontal, 11)
      .padding(.vertical, 7)
      .frame(minWidth: 120, maxWidth: maxPreviewWidth, alignment: .leading)
      .fixedSize(horizontal: true, vertical: true)
      .background(Paper(), in: .rect(cornerRadius: DragDropTuning.previewCornerRadius))
      .overlay(
        RoundedRectangle(cornerRadius: DragDropTuning.previewCornerRadius)
          .stroke(HaruColors.primaryTone(opacity: 0.14), lineWidth: 0.8)
      )
      .background {
        if count > 1 {
          RoundedRectangle(cornerRadius: DragDropTuning.previewCornerRadius)
            .fill(Paper(sidebar: true))
            .overlay(
              RoundedRectangle(cornerRadius: DragDropTuning.previewCornerRadius)
                .stroke(HaruColors.primaryTone(opacity: 0.1), lineWidth: 0.75)
            )
            .offset(x: 4, y: 4)
            .opacity(0.85)
        }
      }
      .shadow(color: HaruColors.blackOverlay(opacity: 0.22), radius: 8, y: 3)
      .padding(10)
    }
  }

  /// Faithful calendar event drag preview preserving calendar accent color,
  /// title, and time/duration identity.
  struct CalendarEventDragPreview: View {
    let title: String
    let timeText: String?
    let durationMinutes: Int?
    let tint: Color

    var body: some View {
      HStack(spacing: 8) {
        RoundedRectangle(cornerRadius: 1.5)
          .fill(tint)
          .frame(width: 3, height: 24)

        VStack(alignment: .leading, spacing: 1) {
          Text(title)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
          if let timeText {
            HStack(spacing: 5) {
              Text(timeText)
              if let durationMinutes {
                Text("· \(durationMinutes)m")
              }
            }
            .font(.system(size: 10.5, weight: .medium).monospacedDigit())
            .foregroundStyle(.secondary)
          }
        }
        Spacer(minLength: 4)
      }
      .padding(.horizontal, 9)
      .padding(.vertical, 6)
      .frame(width: 220, alignment: .leading)
      .background {
        ZStack {
          Paper()
          tint.opacity(0.12)
        }
      }
      .clipShape(.rect(cornerRadius: DragDropTuning.previewCornerRadius))
      .overlay(
        RoundedRectangle(cornerRadius: DragDropTuning.previewCornerRadius)
          .stroke(tint.opacity(0.4), lineWidth: 0.9)
      )
      .shadow(color: HaruColors.blackOverlay(opacity: 0.16), radius: 8, y: 3)
    }
  }

  // MARK: - Atomic TaskList Move Entry Point

  extension TaskList {
    // Only rendering follows replica cuts. Mutations must consider the stored ancestry,
    // even when an overflow branch appears at the top of the list.
    func displayedParentID(of task: Todo) -> String? {
      plan.projectionRoots?.contains(task.id) == true ? nil : task.parentID
    }

    static var taskDepthHint: String {
      String(localized: "Tasks can be nested up to \(TaskListDropResolver.maximumMoveDepth) levels deep.")
    }

    func canAddSubtask(to parent: UUID, additionalDepth: Int = 0) -> Bool {
      guard let depth = taskChildDepth(parent, lookup: { item($0) }) else { return false }
      return depth + additionalDepth <= TaskListDropResolver.maximumMoveDepth
    }

    var tasksByID: [UUID: Todo] {
      let drag = DragSessionCoordinator.shared
      guard drag.isDragging else { return Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) }) }
      if let cached = drag.taskSnapshot, cached.version == libraryRevision { return cached.rows }
      let rows = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
      drag.taskSnapshot = (libraryRevision, rows)
      return rows
    }
    private var manualOrderField: String {
      group.isEmpty ? (scope == .today ? "rank" : "listRank") : "position"
    }

    /// Atomically moves, reparents, updates section/group metadata, and/or reorders tasks
    /// in one Rust transaction with one undo entry, posting an undoable toast only when
    /// `toastDestination` is provided (for cross-container / off-view moves).
    @discardableResult
    func commitTaskDrop(_ rows: [Todo], spec: TaskMoveSpec, actionLabel: String = "move",
      toastDestination: String? = nil, finish: @escaping (Bool) -> Void = { _ in }) -> Bool {
      commitTaskMove(rows, spec: spec, actionLabel: actionLabel, toastDestination: toastDestination,
        dropCompletion: finish)
    }

    private func previewDrop(_ moving: [Todo], _ spec: TaskMoveSpec) {
      // During native list settlement the table already holds a frozen
      // insertion slot at the exact landing frame; mutating `dropSections`
      // here would trigger a redundant geometry transition mid-settlement.
      guard DragSessionCoordinator.shared.phase != .settling else { return }
      guard layout == .list, spec.orderField != "boardRank", let anchor = spec.anchorID,
        let id = UUID(uuidString: anchor), case .unchanged = spec.parent else { return }
      let ids = Set(moving.map(\.id))
      var groups = sections
      guard let index = groups.firstIndex(where: { $0.rows.contains { $0.id == id } }),
        groups[index].rows.filter({ ids.contains($0.id) }).count == ids.count,
        !groups[index].rows.contains(where: { row in
          row.parentID.flatMap(UUID.init(uuidString:)).map(ids.contains) == true
        }) else { return }
      let section = groups[index]
      var rows = section.rows.filter { !ids.contains($0.id) }
      guard let offset = rows.firstIndex(where: { $0.id == id }) else { return }
      rows.insert(contentsOf: moving, at: offset + (spec.after ? 1 : 0))
      groups[index] = TaskSection(day: section.day, label: section.label, stage: section.stage,
        listID: section.listID, rows: rows, habits: section.habits)
      dropSections = groups
    }

    @discardableResult
    func commitTaskMove(
      _ rawTasks: [Todo],
      spec: TaskMoveSpec,
      actionLabel: String = "move",
      toastDestination: String? = nil, confirmed: Bool = false,
      dropCompletion: ((Bool) -> Void)? = nil
    ) -> Bool {
      guard !hasDrafts else {
        error = "Save your drafts before moving tasks."
        return false
      }
      let normalized = normalizeTaskSelection(rawTasks, all: tasksByID)
      guard !normalized.isEmpty else { return false }
      if !confirmed && spec.stage?.category == "done"
        && confirmCompletion(normalized, resolve: { [weak self] normalized, all in
          var resolved = spec
          resolved.completeAll = all
          self?.commitTaskMove(normalized, spec: resolved, actionLabel: actionLabel,
            toastDestination: toastDestination, confirmed: true, dropCompletion: dropCompletion)
        }) { return false }
      func didMove() {
        lastToggle = nil
        reconcileSelection(visibleIDs: Set(visible.map(\.id)))
        if let toastDestination {
          let receipt = topUndoReceipt
          feedback.post(
            .itemsMoved(
              count: normalized.count,
              singular: "task",
              plural: "tasks",
              destination: toastDestination,
              undo: { [weak self] in
                if let receipt { self?.undo(receipt: receipt) }
              },
              receipt: receipt
            )
          )
        }
      }
      if let dropCompletion {
        return submitDrop(
          action: actionLabel,
          affectedIDs: Set(normalized.map(\.id)),
          preview: { previewDrop(normalized, spec) },
          write: { try TaskAccess.move(normalized, spec: spec) }
        ) { [self] success in
            if dropSections != nil { dropSections = nil }
            if success { didMove() }
            dropCompletion(success)
          }
      }
      do {
        remember(
          try TaskAccess.move(normalized, spec: spec),
          action: actionLabel,
          affectedIDs: Set(normalized.map(\.id))
        )
        error = nil
        reload()
        didMove()
        return true
      } catch {
        self.error = error.localizedDescription
        return false
      }
    }

    /// Builds a `TaskMoveSpec` reflecting the grouping/section properties of `section`,
    /// combined with optional reparenting and anchor-based ordering.
    func makeMoveSpec(
      for tasks: [Todo],
      to section: TaskSection?,
      parentID: String?? = nil,
      anchorID: UUID? = nil,
      after: Bool = false,
      includeOrdering: Bool = false
    ) -> (spec: TaskMoveSpec, toastDestination: String?) {
      var spec = TaskMoveSpec()
      var destinationLabel: String? = nil

      if let section {
        if let stage = section.stage {
          let compatible = tasks.allSatisfy { row in
            (project(row)?.stages ?? Stage.standard).contains(where: { $0.id == stage.id })
          }
          if compatible && tasks.contains(where: { self.stage($0).id != stage.id }) {
            spec.stage = stage
            destinationLabel = stage.name
          }
        } else if let day = section.day {
          if tasks.contains(where: { row in
            guard let planned = row.scheduledStart else { return true }
            return !Calendar.current.isDate(planned, inSameDayAs: day)
          }) {
            spec.schedule = .set(day)
            destinationLabel = day.formatted(date: .abbreviated, time: .omitted)
          }
        } else if let listID = section.listID {
          if tasks.contains(where: { $0.collectionID != listID }) {
            spec.project = .set(listID)
            destinationLabel = catalog.activeGroup(listID)?.name ?? catalog.label(listID)
          }
        } else if let mode = filter.grouping, mode != "None", let label = section.label {
          switch mode {
          case "Priority":
            let level: Int? = ["High": 3, "Medium": 2, "Low": 1][label]
            if tasks.contains(where: { $0.priority != level }) {
              spec.priority = level.map { .set($0) } ?? .clear
              destinationLabel = label
            }
          case "Project":
            if label == "Inbox" {
              if tasks.contains(where: { $0.collectionID != nil }) {
                spec.project = .clear
                destinationLabel = "Inbox"
              }
            } else if let proj = catalog.groups(.project).first(where: { catalog.label($0.id) == label }),
              tasks.contains(where: { $0.collectionID != proj.id })
            {
              spec.project = .set(proj.id)
              destinationLabel = label
            }
          case "Section":
            let targetSection = label == "No section" ? nil : label
            if tasks.contains(where: { ($0.section?.isEmpty == false ? $0.section : nil) != targetSection }) {
              spec.section = targetSection.map { .set($0) } ?? .clear
              destinationLabel = label
            }
          case "Milestone":
            if label == "No milestone" {
              if tasks.contains(where: { $0.milestoneID != nil }) {
                spec.milestone = .clear
                destinationLabel = "No milestone"
              }
            } else if let first = tasks.first,
              let milestone = project(first)?.milestones.first(where: { $0.name == label })
            {
              spec.milestone = .set(milestone.id)
              destinationLabel = label
            }
          default:
            break
          }
        } else if scope == .today, section.label == "Today" {
          let today = Date()
          if tasks.contains(where: { row in
            guard let planned = row.scheduledStart else { return true }
            return !Calendar.current.isDateInToday(planned)
          }) {
            spec.schedule = .set(today)
            destinationLabel = "Today"
          }
        }
      }

      // A flat destination section need not carry a list ID. Resolve the
      // collection only for incoming rows, leaving local sublist reorders alone.
      if let section, section.listID == nil, case .unchanged = spec.project {
        if !group.isEmpty, catalog.activeGroup(group) != nil,
          tasks.contains(where: { !activeListIDs.contains($0.collectionID ?? "") }) {
          spec.project = .set(group)
          destinationLabel = catalog.label(group)
        } else if group.isEmpty, scope == .inbox, tasks.contains(where: { $0.collectionID != nil }) {
          spec.project = .clear
          destinationLabel = Scope.inbox.label
        }
      }

      if let parentOverride = parentID {
        if let pid = parentOverride {
          spec.parent = .set(pid)
        } else {
          spec.parent = .clear
        }
      }

      if includeOrdering && filter.sort == nil {
        let effectiveParent: String? = parentID ?? tasks.first?.parentID
        // Storage resolves unanchored appends against all siblings, even when folded.
        let siblings = anchorID == nil && after ? [] :
          visible.filter { $0.parentID == effectiveParent }.map { $0.id.uuidString }
        spec.orderField = manualOrderField
        spec.anchorID = anchorID?.uuidString
        spec.after = after
        spec.siblingIDs = siblings
      }

      return (spec, destinationLabel)
    }

    /// Moves `tasks` one step up/down or to the top/bottom of their sibling group via atomic `taskMove`.
    @discardableResult
    func moveTasksInSiblings(_ tasks: [Todo], direction: Int, toBoundary: Bool = false) -> Bool {
      guard filter.sort == nil, let lead = tasks.first else { return false }
      let normalized = normalizeTaskSelection(tasks, all: tasksByID)
      guard !normalized.isEmpty else { return false }
      let movingIDs = Set(normalized.map(\.id))
      let siblings = visible.filter { $0.parentID == lead.parentID }
      let remaining = siblings.filter { !movingIDs.contains($0.id) }
      guard !remaining.isEmpty else { return false }

      var spec = TaskMoveSpec()
      spec.orderField = manualOrderField
      spec.siblingIDs = remaining.map { $0.id.uuidString }

      if toBoundary {
        if direction < 0 {
          spec.anchorID = remaining.first?.id.uuidString
          spec.after = false
        } else {
          spec.anchorID = remaining.last?.id.uuidString
          spec.after = true
        }
      } else {
        guard let leadIdx = siblings.firstIndex(where: { $0.id == lead.id }) else { return false }
        if direction < 0 {
          guard leadIdx > 0 else { return false }
          let prev = siblings[leadIdx - 1]
          spec.anchorID = prev.id.uuidString
          spec.after = false
        } else {
          guard let lastMoving = normalized.last,
            let lastIdx = siblings.firstIndex(where: { $0.id == lastMoving.id }),
            lastIdx + 1 < siblings.count
          else { return false }
          let next = siblings[lastIdx + 1]
          spec.anchorID = next.id.uuidString
          spec.after = true
        }
      }

      return commitTaskMove(normalized, spec: spec, actionLabel: "reorder")
    }

    /// Indents `tasks` under the immediately preceding sibling (⌘]).
    @discardableResult
    func indentTasks(_ tasks: [Todo]) -> Bool {
      let normalized = normalizeTaskSelection(tasks, all: tasksByID)
      guard let lead = normalized.first else { return false }
      let movingIDs = Set(normalized.map(\.id))
      let siblings = visible.filter { $0.parentID == lead.parentID }
      guard let leadIdx = siblings.firstIndex(where: { $0.id == lead.id }), leadIdx > 0 else {
        return false
      }
      guard let newParent = siblings[..<leadIdx].last(where: { !movingIDs.contains($0.id) }) else {
        return false
      }
      guard let depth = taskChildDepth(newParent.id, all: tasksByID),
        depth + taskSubtreeDepth(normalized, all: tasksByID) <= TaskListDropResolver.maximumMoveDepth
      else { return false }
      var spec = TaskMoveSpec()
      spec.parent = .set(newParent.id.uuidString)
      if filter.sort == nil {
        spec.orderField = manualOrderField
        spec.after = true
      }
      return commitTaskMove(normalized, spec: spec, actionLabel: "indent")
    }

    /// Outdents `tasks` to their parent's sibling level right after their current parent (⌘[).
    @discardableResult
    func outdentTasks(_ tasks: [Todo]) -> Bool {
      let normalized = normalizeTaskSelection(tasks, all: tasksByID)
      guard let lead = normalized.first,
        let parentIDStr = lead.parentID,
        let parentUUID = UUID(uuidString: parentIDStr),
        let parentRow = tasksByID[parentUUID]
      else { return false }
      var spec = TaskMoveSpec()
      if let grandParent = parentRow.parentID {
        // A corrective outdent can still leave legacy descendants above the limit.
        // Storage validates the final forest, including mixed selections.
        guard UUID(uuidString: grandParent) != nil else { return false }
        spec.parent = .set(grandParent)
      } else {
        spec.parent = .clear
      }
      if filter.sort == nil {
        let targetSiblings = visible.filter { $0.parentID == parentRow.parentID }
        spec.orderField = manualOrderField
        spec.anchorID = parentRow.id.uuidString
        spec.after = true
        spec.siblingIDs = targetSiblings.map { $0.id.uuidString }
      }
      return commitTaskMove(normalized, spec: spec, actionLabel: "outdent")
    }
  }
#endif
