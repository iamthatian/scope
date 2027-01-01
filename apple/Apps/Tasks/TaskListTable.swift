import AppKit
import Combine
import Observation

@MainActor struct TaskTableSurface {
  let w: TaskList
  let sections: [TaskSection]
  let folded: Set<String>
  let foldedTasks: Set<UUID>
  let habitsCollapsed: Bool
  let properties: Set<TaskPropertyKey>
  let compactSubtasks: Bool
  let flatView: Bool
  let inlineSubtaskParentID: UUID?
  let listWidth: CGFloat
  let contentInset: CGFloat
  let selecting: Bool
  let selection: Set<UUID>
  let remainder: [HabitProgress]

  func makeScroll(_ source: Coordinator) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.verticalScrollElasticity = .allowed
    scroll.horizontalScrollElasticity = .none
    let table = TaskTableView()
    table.library = w
    table.dropCoordinator = source
    table.registerForDraggedTypes([.string, .URL, .init("public.plain-text"), .init("public.text")])
    table.headerView = nil
    table.style = .plain
    table.backgroundColor = .clear
    table.intercellSpacing = .zero
    table.rowHeight = 34
    table.usesAutomaticRowHeights = false
    table.selectionHighlightStyle = .none
    let column = NSTableColumn(identifier: .init("tasks"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
    table.autoresizingMask = [.width]
    scroll.documentView = table
    source.table = table
    source.observeDrag()
    table.delegate = source
    table.dataSource = source
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(source, selector: #selector(Coordinator.scrolled),
      name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    NotificationCenter.default.addObserver(source, selector: #selector(Coordinator.liveScroll(_:)),
      name: NSScrollView.willStartLiveScrollNotification, object: scroll)
    NotificationCenter.default.addObserver(source, selector: #selector(Coordinator.liveScroll(_:)),
      name: NSScrollView.didEndLiveScrollNotification, object: scroll)
    return scroll
  }

  // A task can appear in several tag groups. Each occurrence needs its own
  // measurements and position, even when the same host is recycled.
  enum Item: Hashable {
    case header(Int, String)
    case task(Int, UUID)
    case insertionSlot
    case inlineSubtask(Int, UUID, Int)
    case habitsHeader(Int, String)
    case habit(Int, String, String)
    case footer
  }

  @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    weak var table: NSTableView?
    private var parent: TaskTableSurface
    private(set) var items: [Item] = []
    /// A list can be mounted in both split panes. Only the table under the
    /// pointer may present the destination gap or commit the frozen proposal.
    private var dragScope: DropPresentationID? {
      guard let table, let window = table.window else { return nil }
      return DropPresentationID(windowID: window.windowNumber,
        paneID: ObjectIdentifier(parent.w), surface: "list")
    }

    private func scopedProposal() -> DropProposal {
      guard let scope = dragScope else { return .none }
      return DragSessionCoordinator.shared.proposal(for: scope)
    }
    private let cellArtwork = AppKitTaskCell.Artwork()
    private var cellStyle: TaskCellStyle?
    private var dragSubscription: AnyCancellable?

    func observeDrag() {
      dragSubscription = DragSessionCoordinator.shared.$stateRevision.sink { [weak self] _ in
        guard let self else { return }
        let drag = DragSessionCoordinator.shared
        // While native settlement is animating into the frozen slot, keep the
        // table geometry frozen until `concludeDragOperation` / `endDrag`.
        if drag.phase == .settling, self.frozenSlot != nil {
          return
        }
        let hadSlot = self.activeSlot != nil
        let wasSettling = self.frozenSlot != nil
        if drag.phase == .idle {
          self.frozenDestination = nil
          self.frozenSlot = nil
          self.frozenScreenRect = nil
        }
        // Only skip row animation on a committed in-slot handoff (where the
        // real cell replaces `.insertionSlot` 1:1). Cancelled drags—especially
        // after leaving the list—animate smoothly back into place.
        let isCommittedInSlotHandoff = drag.phase == .idle
          && drag.lastDragCommitted && (hadSlot || wasSettling)
        self.syncDragPresentation(animated: !isCommittedInSlotHandoff)
      }
    }

    struct DragSlotSpec: Equatable {
      let sectionIndex: Int
      let targetTaskID: UUID
      let before: Bool
      let indent: Int
      let nested: Bool
      let height: CGFloat
      let destination: TaskDropDestination
    }

    private(set) var activeSlot: DragSlotSpec?

    private func resolvedSlot() -> DragSlotSpec? {
      if let frozenSlot { return frozenSlot }
      let drag = DragSessionCoordinator.shared
      guard case .taskDestination(let destination) = scopedProposal(),
        let sectionIndex = parent.sections.firstIndex(where: { $0.id == destination.containerID }),
        let anchorID = destination.beforeID ?? destination.afterID else { return nil }
      let section = parent.sections[sectionIndex]
      let suppressed = drag.suppressedSourceTaskIDs(in: dragScope)
      guard let local = section.rows.firstIndex(where: { $0.id == anchorID }),
        !suppressed.contains(anchorID) else { return nil }
      let before = destination.beforeID != nil
      var targetTaskID = anchorID
      if !before, !parent.flatView {
        let anchorDepth = parent.w.plan.depth[anchorID.uuidString] ?? 0
        var next = local + 1
        while next < section.rows.count {
          let candidate = section.rows[next]
          let depth = parent.w.plan.depth[candidate.id.uuidString] ?? 0
          if depth <= anchorDepth { break }
          if !suppressed.contains(candidate.id) {
            targetTaskID = candidate.id
          }
          next += 1
        }
      }
      let height = drag.dragSourceKind == .listRow
        ? (drag.draggedItemHeight ?? TaskRowMetrics.rowHeight) : TaskRowMetrics.rowHeight
      let nested = destination.parentID != nil && destination.parentID == destination.afterID?.uuidString
      return DragSlotSpec(
        sectionIndex: sectionIndex,
        targetTaskID: targetTaskID,
        before: before,
        indent: destination.depth,
        nested: nested,
        height: max(24, height),
        destination: destination
      )
    }

    private func syncDragPresentation(animated: Bool) {
      guard let table else { return }
      let oldItems = items
      let oldSlot = activeSlot
      let changed = rebuildIndex(parent)
      if changed {
        if !applyIncrementalDiff(from: oldItems, in: table, animated: animated) {
          table.reloadData()
        }
      }
      if let slot = activeSlot, let slotRow = items.firstIndex(of: .insertionSlot) {
        if let cell = table.view(atColumn: 0, row: slotRow, makeIfNecessary: false) as? DragInsertionSlotCell {
          cell.configure(
            indent: slot.indent,
            nested: slot.nested,
            showsPriority: parent.properties.contains(.priority),
            width: parent.listWidth
          )
        }
        if !changed, let oldSlot, abs(oldSlot.height - slot.height) > 0.01 {
          layoutVersion += 1
          NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integer: slotRow))
          }
        }
      }
    }

    private var offsets: [Int] = []
    /// Measured base height of each non-slot row (e.g. search excerpts, headers).
    /// Drag presentation never mutates a task row's base height.
    private var baseHeights: [Item: CGFloat] = [:]
    private var pendingHeightItems: Set<Item> = []
    private var layoutVersion = 0
    private var cachedProjectedVersion = -1
    private var cachedProjectedSlotHeight: CGFloat?
    private var cachedProjectedStarts: [CGFloat] = []
    private var cachedProjectedHeights: [CGFloat] = []
    private var frozenDestination: TaskDropDestination?
    private var frozenSlot: DragSlotSpec?
    private var frozenScreenRect: NSRect?
    private var settledResult: Bool?
    private var scheduled = false
    private var visit: Int?
    private var revision: Int?
    private var selected: UUID?
    private var highlighted: UUID?
    private var editing: UUID?
    var active = true
    private var scrolling = false
    @objc func liveScroll(_ note: Notification) {
      scrolling = note.name == NSScrollView.willStartLiveScrollNotification
    }

    private enum RevealMode {
      case visible
      case center
    }
    private var restore: CGFloat?
    private var reveal: UUID?
    private var revealMode: RevealMode = .center
    init(_ parent: TaskTableSurface) { self.parent = parent }

    func update(_ value: TaskTableSurface, style: BoardStyle) {
      guard let table else { return }
      let w = value.w
      let oldStyle = cellStyle
      cellStyle = TaskCellStyle(style)
      let resetSizes = parent.properties != value.properties || parent.listWidth != value.listWidth
        || parent.contentInset != value.contentInset
      // Shared state can change without changing the row snapshot. Check
      // the mounted cells below without rebuilding the table index.
      let sameSnapshot = !items.isEmpty
        && parent.sections.count == value.sections.count
        && zip(parent.sections, value.sections).allSatisfy { $0.sharesTaskSnapshot(with: $1) }
      let sameRows = sameSnapshot && parent.folded == value.folded
        && parent.habitsCollapsed == value.habitsCollapsed
        && parent.remainder.map(\.id) == value.remainder.map(\.id)
        && parent.flatView == value.flatView
        && parent.inlineSubtaskParentID == value.inlineSubtaskParentID
      let sameContext = oldStyle == cellStyle && !resetSizes && parent.w === w
      let reuseTasks = sameSnapshot && sameContext && parent.compactSubtasks == value.compactSubtasks
        && parent.foldedTasks == value.foldedTasks && parent.flatView == value.flatView
      let previous = parent
      let sameVisit = visit == w.visitNumber && revision == w.viewportRevision
      let preserve = w.dropSections == nil && !sameRows && sameVisit && !scrolling && active
        && parent.w === w && parent.folded == value.folded && parent.foldedTasks == value.foldedTasks
        && parent.habitsCollapsed == value.habitsCollapsed
      let anchors = preserve ? viewportAnchors(table) : []
      parent = value
      if visit != w.visitNumber || revision != w.viewportRevision {
        restore = w.restoredOffset
        reveal = nil
      } else if editing != w.editingRowID, let target = w.editingRowID {
        reveal = target
        revealMode = .visible
      } else if highlighted != w.highlighted, w.editingRowID == nil, let target = w.highlighted {
        reveal = target
        revealMode = .center
      } else if selected != w.selected && w.restoredOffset == nil {
        reveal = w.selected
        revealMode = .center
      }
      visit = w.visitNumber
      revision = w.viewportRevision
      selected = w.selected
      highlighted = w.highlighted
      editing = w.editingRowID

      let oldItems = items
      if (!sameRows || hasDragPresentation) && rebuildIndex(value) {
        defer {
          if restore == nil, reveal == nil, !anchors.isEmpty {
            restoreViewport(anchors, table: table)
          }
        }
        let foldChanged = previous.folded != value.folded
          || previous.foldedTasks != value.foldedTasks
          || previous.habitsCollapsed != value.habitsCollapsed
        if sameContext, sameVisit, foldChanged, w.dropSections == nil, !hasDragPresentation,
          applyFoldDelta(from: oldItems, in: table) {
          refreshVisibleRows(reuseTasks: false)
          if restore != nil || reveal != nil { scheduleLayout() }
          return
        }
        if sameContext, sameVisit, previous.folded == value.folded,
          previous.habitsCollapsed == value.habitsCollapsed, w.dropSections == nil,
          !hasDragPresentation, insertTasks(from: oldItems, in: table) {
          refreshVisibleRows(reuseTasks: false)
          if restore != nil || reveal != nil { scheduleLayout() }
          return
        }
        if sameContext, previous.folded == value.folded,
          previous.habitsCollapsed == value.habitsCollapsed, moveSingleRow(from: oldItems, in: table) {
          if w.dropSections == nil { refreshVisibleRows(reuseTasks: false) }
          if restore != nil || reveal != nil { scheduleLayout() }
          return
        }
        if sameContext, applyIncrementalDiff(from: oldItems, in: table, animated: false) {
          refreshVisibleRows(reuseTasks: false)
          if restore != nil || reveal != nil { scheduleLayout() }
          return
        }
        pendingHeightItems.removeAll(keepingCapacity: true)
        table.reloadData()
      } else {
        if resetSizes { invalidateSizes() }
        refreshVisibleRows(reuseTasks: reuseTasks)
      }
      if restore != nil || reveal != nil { scheduleLayout() }
    }

    private var hasDragPresentation: Bool {
      let drag = DragSessionCoordinator.shared
      return drag.isDragging || drag.proposal != .none || drag.phase == .settling
    }

    private struct Anchor {
      let group: String
      let id: UUID
      let offset: CGFloat
    }

    // Keep the edited or targeted occurrence stationary. Otherwise use the
    // first visible task and two neighbours in case sync deletes it.
    private func viewportAnchors(_ table: NSTableView) -> [Anchor] {
      let visible = table.visibleRect
      guard visible.minY > 0, !items.isEmpty else { return [] }
      let range = table.rows(in: visible)
      guard range.length > 0 else { return [] }
      let target: UUID?
      if case .taskDestination(let destination) = scopedProposal(),
        parent.sections.contains(where: { $0.id == destination.containerID }) {
        target = destination.anchorID
      } else {
        target = editing
      }
      var result: [Anchor] = []
      for index in range.location..<min(NSMaxRange(range), items.count) {
        guard case .task(let group, let id) = items[index] else { continue }
        if result.count >= 3 && target == nil { break }
        guard result.count < 3 || id == target else { continue }
        let anchor = Anchor(group: parent.sections[group].id, id: id,
          offset: table.rect(ofRow: index).minY - visible.minY)
        if id == target {
          result.insert(anchor, at: 0)
          break
        }
        result.append(anchor)
      }
      return result
    }

    private func restoreViewport(_ anchors: [Anchor], table: NSTableView) {
      for anchor in anchors {
        guard let group = parent.sections.firstIndex(where: { $0.id == anchor.group }),
          let row = items.firstIndex(of: .task(group, anchor.id)) else { continue }
        let y = table.rect(ofRow: row).minY - anchor.offset
        let offset = max(0, min(y, table.bounds.height - table.visibleRect.height))
        if abs(offset - table.visibleRect.minY) > 0.5 {
          table.scroll(NSPoint(x: 0, y: offset))
        }
        return
      }
    }

    // Preserve live hosting graphs and measured heights when a sync batch
    // adds tasks without moving or deleting any existing occurrence.
    private func insertTasks(from old: [Item], in table: NSTableView) -> Bool {
      guard !old.isEmpty, table.numberOfRows == old.count,
        (1...64).contains(items.count - old.count) else { return false }
      var inserted = IndexSet()
      var next = 0
      for row in items.indices {
        if next < old.count && items[row] == old[next] {
          next += 1
        } else {
          guard case .task = items[row], inserted.count < items.count - old.count else { return false }
          inserted.insert(row)
        }
      }
      guard next == old.count else { return false }
      if let first = inserted.first, first >= NSMaxRange(table.rows(in: table.visibleRect)),
        items[first...].dropLast().allSatisfy({ if case .task = $0 { return true }; return false }) {
        var mounted = false
        table.enumerateAvailableRowViews { _, row in if row >= first { mounted = true } }
        if !mounted {
          layoutVersion += 1
          table.noteNumberOfRowsChanged()
          table.noteHeightOfRows(withIndexesChanged: IndexSet([old.count - 1, items.count - 1]))
          return true
        }
      }
      layoutVersion += 1
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        table.insertRows(at: inserted, withAnimation: [])
      }
      return true
    }

    private func moveSingleRow(from old: [Item], in table: NSTableView) -> Bool {
      guard old.count == items.count, table.numberOfRows == items.count,
        let lo = items.indices.first(where: { old[$0] != items[$0] }),
        let hi = items.indices.last(where: { old[$0] != items[$0] }), lo < hi
      else { return false }
      let from: Int, to: Int
      if old[hi] == items[lo], old[lo..<hi].elementsEqual(items[(lo + 1)...hi]) {
        from = hi
        to = lo
      } else if old[lo] == items[hi], old[(lo + 1)...hi].elementsEqual(items[lo..<hi]) {
        from = lo
        to = hi
      } else { return false }
      layoutVersion += 1
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        table.moveRow(at: from, to: to)
      }
      return true
    }

    // Incrementally insert, remove or move presentation items (such as the
    // independent drag insertion slot or suppressed source rows) without
    // resizing or reloading unrelated task cells.
    private func applyIncrementalDiff(from old: [Item], in table: NSTableView, animated: Bool) -> Bool {
      guard table.numberOfRows == old.count else { return false }
      let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      let duration: TimeInterval = animated && !reduceMotion ? DragDropTuning.displacementSpringResponse : 0

      // Fast path: single item moved (e.g. insertion slot moving across rows).
      if old.count == items.count,
        let lo = items.indices.first(where: { old[$0] != items[$0] }),
        let hi = items.indices.last(where: { old[$0] != items[$0] }), lo < hi {
        let from: Int?
        let to: Int?
        if old[hi] == items[lo], old[lo..<hi].elementsEqual(items[(lo + 1)...hi]) {
          from = hi; to = lo
        } else if old[lo] == items[hi], old[(lo + 1)...hi].elementsEqual(items[lo..<hi]) {
          from = lo; to = hi
        } else {
          from = nil; to = nil
        }
        if let from, let to {
          NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            table.beginUpdates()
            table.moveRow(at: from, to: to)
            table.endUpdates()
          }
          return true
        }
      }

      let oldSet = Set(old)
      let newSet = Set(items)
      let remainingOld = old.filter { newSet.contains($0) }
      let remainingNew = items.filter { oldSet.contains($0) }
      guard remainingOld == remainingNew else { return false }

      var removed = IndexSet()
      for i in old.indices where !newSet.contains(old[i]) { removed.insert(i) }
      var inserted = IndexSet()
      for i in items.indices where !oldSet.contains(items[i]) { inserted.insert(i) }
      guard !removed.isEmpty || !inserted.isEmpty else { return true }

      NSAnimationContext.runAnimationGroup { context in
        context.duration = duration
        context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        table.beginUpdates()
        if !removed.isEmpty {
          table.removeRows(at: removed, withAnimation: duration > 0 ? [.slideUp, .effectFade] : [])
        }
        if !inserted.isEmpty {
          table.insertRows(at: inserted, withAnimation: duration > 0 ? [.slideDown, .effectFade] : [])
        }
        table.endUpdates()
      }
      return true
    }

    // Incrementally insert or remove rows on section, subtask, or habits
    // expand/collapse so folding animates smoothly without reloading the table.
    private func applyFoldDelta(from old: [Item], in table: NSTableView) -> Bool {
      guard !old.isEmpty, !items.isEmpty, table.numberOfRows == old.count, old.count != items.count else {
        return false
      }
      let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
      if items.count > old.count {
        var inserted = IndexSet()
        var oldIdx = 0
        for nextIdx in items.indices {
          if oldIdx < old.count && items[nextIdx] == old[oldIdx] {
            oldIdx += 1
          } else {
            inserted.insert(nextIdx)
          }
        }
        guard oldIdx == old.count, !inserted.isEmpty else { return false }
        layoutVersion += 1
        NSAnimationContext.runAnimationGroup { context in
          context.duration = reduceMotion ? 0 : 0.18
          context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
          table.beginUpdates()
          table.insertRows(at: inserted, withAnimation: reduceMotion ? [] : [.slideDown, .effectFade])
          table.endUpdates()
        }
        return true
      } else {
        var removed = IndexSet()
        var nextIdx = 0
        for oldIdx in old.indices {
          if nextIdx < items.count && old[oldIdx] == items[nextIdx] {
            nextIdx += 1
          } else {
            removed.insert(oldIdx)
          }
        }
        guard nextIdx == items.count, !removed.isEmpty else { return false }
        layoutVersion += 1
        NSAnimationContext.runAnimationGroup { context in
          context.duration = reduceMotion ? 0 : 0.18
          context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
          table.beginUpdates()
          table.removeRows(at: removed, withAnimation: reduceMotion ? [] : [.slideUp, .effectFade])
          table.endUpdates()
        }
        return true
      }
    }

    private func rebuildIndex(_ value: TaskTableSurface) -> Bool {
      let suppressed = DragSessionCoordinator.shared.suppressedSourceTaskIDs(in: dragScope)
      let slot = resolvedSlot()
      activeSlot = slot
      var next: [Item] = []
      var nextOffsets: [Int] = []
      let depthMap = value.w.plan.depth
      let inlineParent = value.inlineSubtaskParentID
      for (index, section) in value.sections.enumerated() {
        let group = section.id
        if section.label != nil || section.day != nil {
          next.append(.header(index, group))
          nextOffsets.append(0)
          if value.folded.contains(section.id) { continue }
        }
        let rows = section.rows
        var inlineInsertAfter: Int?
        var inlineDepth = 1
        if let inlineParent, let parentIdx = rows.firstIndex(where: { $0.id == inlineParent }) {
          let parentDepth = value.flatView ? 0 : TaskRowMetrics.clampedDepth(depthMap[inlineParent.uuidString] ?? 0)
          inlineDepth = value.flatView ? 0 : TaskRowMetrics.clampedDepth(parentDepth + 1)
          var last = parentIdx
          if !value.flatView {
            while last + 1 < rows.count {
              let nextDepth = TaskRowMetrics.clampedDepth(depthMap[rows[last + 1].id.uuidString] ?? 0)
              if nextDepth > parentDepth { last += 1 } else { break }
            }
          }
          inlineInsertAfter = last
        }
        if value.sections.count == 1 {
          let extra = (inlineInsertAfter == nil ? 1 : 2) + (slot == nil ? 0 : 1)
          next.reserveCapacity(next.count + rows.count + extra)
          nextOffsets.reserveCapacity(nextOffsets.count + rows.count + extra)
        }
        for offset in rows.indices {
          let rowID = rows[offset].id
          if suppressed.contains(rowID) { continue }
          if let slot, slot.sectionIndex == index, slot.targetTaskID == rowID, slot.before {
            next.append(.insertionSlot)
            nextOffsets.append(0)
          }
          next.append(.task(index, rowID))
          nextOffsets.append(offset)
          if let slot, slot.sectionIndex == index, slot.targetTaskID == rowID, !slot.before {
            next.append(.insertionSlot)
            nextOffsets.append(0)
          }
          if inlineInsertAfter == offset, let inlineParent {
            next.append(.inlineSubtask(index, inlineParent, inlineDepth))
            nextOffsets.append(offset)
          }
        }
        if !section.habits.isEmpty {
          next.append(.habitsHeader(index, section.id))
          nextOffsets.append(0)
          if !value.habitsCollapsed {
            for (habitOffset, habit) in section.habits.enumerated() {
              next.append(.habit(index, section.id, habit.id))
              nextOffsets.append(habitOffset)
            }
          }
        }
      }
      if !value.remainder.isEmpty {
        next.append(.habitsHeader(-1, "remainder"))
        nextOffsets.append(0)
        if !value.habitsCollapsed {
          for (habitOffset, habit) in value.remainder.enumerated() {
            next.append(.habit(-1, "remainder", habit.id))
            nextOffsets.append(habitOffset)
          }
        }
      }
      next.append(.footer)
      nextOffsets.append(0)

      offsets = nextOffsets
      guard items != next else { return false }
      items = next
      layoutVersion += 1
      return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ table: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ table: NSTableView, heightOfRow row: Int) -> CGFloat {
      guard items.indices.contains(row) else { return TaskRowMetrics.rowHeight }
      return rowHeight(for: items[row])
    }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      if case .insertionSlot = items[row] {
        let key = NSUserInterfaceItemIdentifier("drag-insertion-slot")
        let view = table.makeView(withIdentifier: key, owner: self) as? DragInsertionSlotCell ?? DragInsertionSlotCell()
        view.identifier = key
        let slot = activeSlot
        view.configure(
          indent: slot?.indent ?? 0,
          nested: slot?.nested ?? false,
          showsPriority: parent.properties.contains(.priority),
          width: parent.listWidth
        )
        return view
      }
      if case .inlineSubtask(_, let parentID, let depth) = items[row] {
        guard let style = cellStyle else { preconditionFailure("Inline subtask requested before table configuration") }
        let key = NSUserInterfaceItemIdentifier("inline-subtask")
        let view = table.makeView(withIdentifier: key, owner: self) as? InlineSubtaskRow ?? InlineSubtaskRow()
        view.identifier = key
        view.configure(w: parent.w, parentID: parentID, depth: depth,
          showsPriority: parent.properties.contains(.priority), width: parent.listWidth, style: style)
        return view
      }
      if case .habit(let sectionIndex, _, _) = items[row] {
        let key = NSUserInterfaceItemIdentifier("habit-row")
        let view = table.makeView(withIdentifier: key, owner: self) as? HabitTableCell ?? HabitTableCell()
        view.identifier = key
        configureHabit(view, sectionIndex: sectionIndex, row: row)
        return view
      }
      if case .task = items[row] {
        guard let style = cellStyle else { preconditionFailure("Task requested before table configuration") }
        let key = NSUserInterfaceItemIdentifier("appkit-task")
        let cell = table.makeView(withIdentifier: key, owner: self) as? AppKitTaskCell ?? AppKitTaskCell()
        cell.identifier = key
        cell.renameStarted = { [weak self] id in
          guard let self else { return }
          self.editing = id
          self.highlighted = id
        }
        cell.subtreeDragProvider = { [weak self] sourceCell, roots in
          self?.makeSubtreeDragBundle(from: sourceCell, roots: roots)
        }
        configure(cell, row: row, style: style)
        return cell
      }
      let view = ListAccessory()
      accessory(view, row)
      return view
    }

    private func configure(_ cell: AppKitTaskCell, row: Int, style: TaskCellStyle) {
      guard case .task(let index, _) = items[row] else { return }
      let section = parent.sections[index]
      let destination = TaskSection(day: section.day, label: section.label,
        stage: section.stage, listID: section.listID, milestoneID: section.milestoneID, rows: [])
      cell.configure(parent.w, row: section.rows[offsets[row]], section: destination,
        properties: parent.properties, compactSubtasks: parent.compactSubtasks,
        flatView: parent.flatView,
        width: parent.listWidth, artwork: cellArtwork, style: style)
      let neighbors = selectionNeighbors(row)
      cell.updateSelection(parent.selecting, parent.selection.contains(section.rows[offsets[row]].id),
        above: neighbors.above, below: neighbors.below)
      measure(row, baseHeight: cell.baseHeight)
    }

    private func selectedTask(at row: Int) -> Bool {
      guard items.indices.contains(row), case .task(_, let id) = items[row] else { return false }
      return parent.selection.contains(id)
    }

    private func selectionNeighbors(_ row: Int) -> (above: Bool, below: Bool) {
      guard parent.selecting, selectedTask(at: row) else { return (false, false) }
      return (selectedTask(at: row - 1), selectedTask(at: row + 1))
    }

    private func measure(_ row: Int, baseHeight: CGFloat) {
      guard items.indices.contains(row) else { return }
      let item = items[row]
      if case .insertionSlot = item { return }
      let size = ceil(baseHeight * 2) / 2
      if baseHeights[item] == size { return }
      baseHeights[item] = size
      layoutVersion += 1
      pendingHeightItems.insert(item)
      scheduleLayout()
    }

    private func configureHabit(_ cell: HabitTableCell, sectionIndex: Int, row: Int) {
      let rows = sectionIndex >= 0 ? parent.sections[sectionIndex].habits : parent.remainder
      guard offsets.indices.contains(row), rows.indices.contains(offsets[row]) else { return }
      cell.configure(parent.w, progress: rows[offsets[row]], width: parent.listWidth)
    }

    private func accessory(_ view: ListAccessory, _ row: Int) {
      view.prepare(parent.w, width: parent.listWidth)
      switch items[row] {
      case .header(let i, _): view.header(parent.sections[i], first: i == 0)
      case .habitsHeader(let i, let key):
        let rows = i >= 0 ? parent.sections[i].habits : parent.remainder
        view.habitsHeader(rows, key: "habits:\(key)")
      case .footer: view.footer()
      case .task, .insertionSlot, .inlineSubtask, .habit: return
      }
      measure(row, baseHeight: view.height)
    }

    private func refreshVisibleRows(reuseTasks: Bool) {
      guard let table else { return }
      table.enumerateAvailableRowViews { rowView, row in
        guard self.items.indices.contains(row), let view = rowView.view(atColumn: 0) as? NSView else { return }
        if let slotCell = view as? DragInsertionSlotCell, case .insertionSlot = self.items[row],
          let slot = self.activeSlot {
          slotCell.configure(indent: slot.indent, nested: slot.nested,
            showsPriority: self.parent.properties.contains(.priority), width: self.parent.listWidth)
          return
        }
        if let cell = view as? AppKitTaskCell, let style = self.cellStyle {
          if reuseTasks, case .task(let section, let id) = self.items[row], cell.task == id,
            cell.state == TaskCellState(self.parent.w, self.parent.sections[section].rows[self.offsets[row]]) {
            let neighbors = self.selectionNeighbors(row)
            cell.updateSelection(self.parent.selecting, self.parent.selection.contains(id),
              above: neighbors.above, below: neighbors.below)
          } else {
            self.configure(cell, row: row, style: style)
          }
          return
        }
        if let habitCell = view as? HabitTableCell,
          case .habit(let sectionIndex, _, _) = self.items[row] {
          self.configureHabit(habitCell, sectionIndex: sectionIndex, row: row)
          return
        }
        if let inline = view as? InlineSubtaskRow,
          case .inlineSubtask(_, let parentID, let depth) = self.items[row],
          let style = self.cellStyle {
          inline.configure(w: self.parent.w, parentID: parentID, depth: depth,
            showsPriority: self.parent.properties.contains(.priority),
            width: self.parent.listWidth, style: style)
          return
        }
        if let accessory = view as? ListAccessory { self.accessory(accessory, row) }
      }
    }

    @objc func scrolled() {
      guard let table else { return }
      guard active, !table.isHiddenOrHasHiddenAncestor else { return }
      parent.w.lastListScroll = .now
      parent.w.listOffset = table.visibleRect.minY
    }

    private func invalidateSizes() {
      // Unmeasured rows still use the same fixed fallback after a resize.
      // Preserve pending reports across consecutive resizes in one run loop.
      pendingHeightItems.formUnion(baseHeights.keys)
      baseHeights.removeAll(keepingCapacity: true)
      layoutVersion += 1
      scheduleLayout()
    }

    // Geometry callbacks can run inside AppKit layout. Batch the changed rows
    // on the next main-loop turn and keep the top visible row anchored.
    private func scheduleLayout() {
      guard !scheduled else { return }
      scheduled = true
      DispatchQueue.main.async { [weak self] in self?.layoutRows() }
    }

    private func layoutRows() {
      scheduled = false
      guard let table, !items.isEmpty else { return }
      let visible = table.visibleRect
      let anchor = table.rows(in: visible).location
      var y: CGFloat?
      if !pendingHeightItems.isEmpty {
        let top = items.indices.contains(anchor) ? table.rect(ofRow: anchor).minY : nil
        var changed = IndexSet()
        for (row, item) in items.enumerated() where pendingHeightItems.contains(item) {
          changed.insert(row)
        }
        pendingHeightItems.removeAll(keepingCapacity: true)
        if !changed.isEmpty {
          NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: changed)
          }
        }
        if let top, !hasDragPresentation { y = visible.minY + table.rect(ofRow: anchor).minY - top }
      }
      if let restore {
        y = restore
      } else if let reveal, let row = items.firstIndex(where: {
        if case .task(_, reveal) = $0 { return true }
        return false
      }) {
        let rowRect = table.rect(ofRow: row)
        switch revealMode {
        case .center:
          y = rowRect.midY - visible.height / 2
        case .visible:
          let minY = y ?? visible.minY
          let maxY = minY + visible.height
          if rowRect.minY < minY {
            y = rowRect.minY
          } else if rowRect.maxY > maxY {
            y = rowRect.maxY - visible.height
          }
        }
      }
      restore = nil
      reveal = nil
      if let y {
        let target = max(0, min(y, table.bounds.height - visible.height))
        if abs(target - table.visibleRect.minY) > 0.5 { table.scroll(NSPoint(x: 0, y: target)) }
      }
    }

    /// Computes the maximum relative depth below `roots` across all descendants
    /// (including collapsed ones), with cycle protection.
    func maxSubtreeRelativeDepth(for roots: [Todo]) -> Int {
      guard !roots.isEmpty else { return 0 }
      let all = parent.w.tasksByID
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
        guard visited.insert(id).inserted, relDepth < 64 else { continue }
        if relDepth > deepest { deepest = relDepth }
        if let kids = childrenByParent[id.uuidString] {
          for kid in kids { stack.append((kid, relDepth + 1)) }
        }
      }
      return deepest
    }

    /// Builds a unified subtree drag preview and collects contiguous visible
    /// descendants in the same section so dragging an expanded parent carries
    /// its children cleanly without stranding them or crossing section boundaries.
    func makeSubtreeDragBundle(from cell: AppKitTaskCell, roots: [Todo]) -> SubtreeDragBundle? {
      guard let style = cellStyle, let primaryID = cell.task else { return nil }
      let maxRelDepth = maxSubtreeRelativeDepth(for: roots)
      let leading = TaskLeadingLayout(showsPriority: parent.properties.contains(.priority))
      let primaryDepth = parent.flatView
        ? 0 : TaskRowMetrics.clampedDepth(parent.w.plan.depth[primaryID.uuidString] ?? 0)
      let visualStartX = leading.visualStartX(depth: primaryDepth)
      let visualWidth = max(1, parent.listWidth - visualStartX - TaskRowMetrics.rowHighlightInset)

      // In flat views, children do not sit contiguously under their parent, so
      // carry only the grabbed row visually while still reporting subtree depth.
      guard !parent.flatView else {
        let rect = CGRect(x: visualStartX, y: 0, width: visualWidth, height: cell.baseHeight)
        guard let image = NativeDragPreview.snapshot(
          of: cell, rect: rect, padding: 10, cornerRadius: 7,
          surface: boardColor(HaruColors.surfaceBase),
          outline: NSColor.labelColor.withAlphaComponent(0.08), shadow: true
        ) else { return nil }
        return SubtreeDragBundle(
          preview: image,
          contentRect: rect,
          carriedDescendantIDs: [],
          maxRelativeDepth: maxRelDepth
        )
      }

      var carriedIDs = Set<UUID>()
      var primaryChildren: [(sectionIndex: Int, offset: Int, todo: Todo)] = []
      let rootIDs = Set(roots.map(\.id))

      for root in roots {
        let rootDepth = TaskRowMetrics.clampedDepth(parent.w.plan.depth[root.id.uuidString] ?? 0)
        for (sectionIndex, section) in parent.sections.enumerated() {
          guard let local = section.rows.firstIndex(where: { $0.id == root.id }) else { continue }
          var next = local + 1
          while next < section.rows.count {
            let candidate = section.rows[next]
            let depth = TaskRowMetrics.clampedDepth(parent.w.plan.depth[candidate.id.uuidString] ?? 0)
            if depth <= rootDepth { break }
            if !rootIDs.contains(candidate.id) {
              carriedIDs.insert(candidate.id)
              if root.id == primaryID {
                primaryChildren.append((sectionIndex, next, candidate))
              }
            }
            next += 1
          }
          break
        }
      }

      // Single-row visual preview (no expanded visible children under grabbed cell).
      guard !primaryChildren.isEmpty else {
        let rect = CGRect(x: visualStartX, y: 0, width: visualWidth, height: cell.baseHeight)
        guard let image = NativeDragPreview.snapshot(
          of: cell, rect: rect, padding: 10, cornerRadius: 7,
          surface: boardColor(HaruColors.surfaceBase),
          outline: NSColor.labelColor.withAlphaComponent(0.08), shadow: true
        ) else { return nil }
        return SubtreeDragBundle(
          preview: image,
          contentRect: rect,
          carriedDescendantIDs: carriedIDs,
          maxRelativeDepth: maxRelDepth
        )
      }

      // Cap the stacked visual preview so massive subtrees stay readable and
      // never exceed reasonable drag-image or insertion-slot bounds.
      let maxPreviewChildren = 4
      let shownChildren = primaryChildren.count > maxPreviewChildren
        ? Array(primaryChildren.prefix(3)) : primaryChildren
      let overflowCount = primaryChildren.count - shownChildren.count
      let appearance = cell.effectiveAppearance

      var capturedRows: [(cgImage: CGImage, size: CGSize)] = []
      let parentRect = CGRect(x: visualStartX, y: 0, width: visualWidth, height: cell.baseHeight)
      guard let parentCG = NativeDragPreview.captureCGImage(
        of: cell, rect: parentRect, appearance: appearance
      ) else { return nil }
      capturedRows.append((parentCG, parentRect.size))

      for child in shownChildren {
        let childCell: AppKitTaskCell
        if let table,
          let rowIdx = items.firstIndex(of: .task(child.sectionIndex, child.todo.id)),
          let mounted = table.view(atColumn: 0, row: rowIdx, makeIfNecessary: false) as? AppKitTaskCell {
          childCell = mounted
        } else {
          // Child is scrolled offscreen: render via a temporary offscreen cell.
          let offscreen = AppKitTaskCell(
            frame: CGRect(x: 0, y: 0, width: parent.listWidth, height: TaskRowMetrics.rowHeight)
          )
          let section = parent.sections[child.sectionIndex]
          let destination = TaskSection(day: section.day, label: section.label,
            stage: section.stage, listID: section.listID, milestoneID: section.milestoneID, rows: [])
          offscreen.configure(parent.w, row: child.todo, section: destination,
            properties: parent.properties, compactSubtasks: parent.compactSubtasks,
            flatView: false, width: parent.listWidth, artwork: cellArtwork, style: style)
          offscreen.frame = CGRect(x: 0, y: 0, width: parent.listWidth, height: offscreen.baseHeight)
          offscreen.layoutSubtreeIfNeeded()
          childCell = offscreen
        }
        let childRect = CGRect(x: visualStartX, y: 0, width: visualWidth, height: childCell.baseHeight)
        if let childCG = NativeDragPreview.captureCGImage(
          of: childCell, rect: childRect, appearance: appearance
        ) {
          capturedRows.append((childCG, childRect.size))
        }
      }

      let overflowHeight: CGFloat = 26
      let overflowText: String? = overflowCount > 0
        ? "+\(overflowCount) more \(overflowCount == 1 ? "subtask" : "subtasks")" : nil
      let contentHeight = capturedRows.reduce(CGFloat(0)) { $0 + $1.size.height }
        + (overflowText != nil ? overflowHeight : 0)
      let scale = table?.window?.backingScaleFactor ?? style.scale
      guard let stackedImage = NativeDragPreview.composeStack(
        rows: capturedRows,
        overflowText: overflowText,
        overflowHeight: overflowHeight,
        overflowLeadingInset: max(20, leading.contentX(depth: primaryDepth + 1) - visualStartX),
        width: visualWidth,
        padding: 10,
        cornerRadius: 7,
        surface: boardColor(HaruColors.surfaceBase),
        outline: NSColor.labelColor.withAlphaComponent(0.08),
        shadow: true,
        scale: scale,
        appearance: appearance
      ) else { return nil }

      return SubtreeDragBundle(
        preview: stackedImage,
        contentRect: CGRect(x: visualStartX, y: 0, width: visualWidth, height: contentHeight),
        carriedDescendantIDs: carriedIDs,
        maxRelativeDepth: maxRelDepth
      )
    }

    // MARK: - Unified projected geometry for hit testing and settlement

    private func fallbackHeight(for item: Item) -> CGFloat {
      switch item {
      case .header(let section, _): return section == 0 ? 34 : 48
      case .habitsHeader: return 32
      case .habit: return 34
      case .footer: return 96
      case .task, .inlineSubtask, .insertionSlot: return TaskRowMetrics.rowHeight
      }
    }

    private func rowHeight(for item: Item) -> CGFloat {
      if case .insertionSlot = item {
        return activeSlot?.height ?? TaskRowMetrics.rowHeight
      }
      if let base = baseHeights[item] { return base }
      return fallbackHeight(for: item)
    }

    /// Single authoritative row geometry shared by `tableView(_:heightOfRow:)`,
    /// pointer hit testing (`draggingUpdated`), and settlement targeting.
    func projectedLayout() -> (starts: [CGFloat], heights: [CGFloat]) {
      let slotHeight = activeSlot?.height
      if cachedProjectedVersion == layoutVersion, cachedProjectedSlotHeight == slotHeight,
        cachedProjectedStarts.count == items.count {
        return (cachedProjectedStarts, cachedProjectedHeights)
      }
      var starts = [CGFloat]()
      var heights = [CGFloat]()
      starts.reserveCapacity(items.count)
      heights.reserveCapacity(items.count)
      var y: CGFloat = 0
      for item in items {
        starts.append(y)
        let h = rowHeight(for: item)
        heights.append(h)
        y += h
      }
      cachedProjectedVersion = layoutVersion
      cachedProjectedSlotHeight = slotHeight
      cachedProjectedStarts = starts
      cachedProjectedHeights = heights
      return (starts, heights)
    }

    private func rowIndex(atDocumentY y: CGFloat, starts: [CGFloat], heights: [CGFloat]) -> Int? {
      guard !starts.isEmpty else { return nil }
      var lo = 0, hi = starts.count - 1, index = 0
      while lo <= hi {
        let mid = (lo + hi) / 2
        if starts[mid] <= y {
          index = mid
          lo = mid + 1
        } else {
          hi = mid - 1
        }
      }
      if starts[index] <= y, y < starts[index] + heights[index] { return index }
      return nil
    }

    private func destination(in proposal: DropProposal) -> TaskDropDestination? {
      guard case .taskDestination(let destination) = proposal,
        parent.sections.contains(where: { $0.id == destination.containerID }) else { return nil }
      return destination
    }

    private func clearTableProposal() {
      guard let scope = dragScope else { return }
      DragSessionCoordinator.shared.clearProposalIfMatching(from: scope) { proposal in
        switch proposal {
        case .taskDestination(let destination):
          return parent.sections.contains { $0.id == destination.containerID }
        case .invalid:
          return true
        default:
          return false
        }
      }
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      draggingUpdated(sender)
    }

    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard let table else { return [] }
      let drag = DragSessionCoordinator.shared
      drag.updatePointer(windowX: sender.draggingLocation.x)
      let values = taskDropValues(sender)
      guard !values.isEmpty else {
        clearTableProposal()
        return []
      }
      let layout = projectedLayout()
      let point = table.convert(sender.draggingLocation, from: nil)
      guard let row = rowIndex(atDocumentY: point.y, starts: layout.starts, heights: layout.heights),
        items.indices.contains(row) else {
        clearTableProposal()
        return []
      }
      // Pointer is hovering directly inside the open insertion slot: hold the
      // active destination steady so the slot never oscillates under the cursor.
      if case .insertionSlot = items[row], destination(in: scopedProposal()) != nil {
        return .move
      }
      guard case .task(let groupIndex, _) = items[row], offsets.indices.contains(row) else {
        clearTableProposal()
        return []
      }
      let section = parent.sections[groupIndex]
      let offset = offsets[row]
      guard section.rows.indices.contains(offset) else { return [] }
      let target = section.rows[offset]
      let targetID = target.id.uuidString
      let previousIndent = drag.lastIndentTargetID == targetID ? drag.lastResolvedIndent : nil
      let depth = parent.flatView
        ? 0 : TaskRowMetrics.clampedDepth(parent.w.plan.depth[targetID] ?? 0)
      let rowHeight = layout.heights[row]
      let localY = point.y - layout.starts[row]
      let isGrouped = section.stage != nil || section.day != nil
        || (parent.w.filter.grouping != nil && parent.w.filter.grouping != "None")
      let delta = cellStyle?.rtl == true ? -drag.dragHorizontalDelta : drag.dragHorizontalDelta
      let decision = TaskListDropResolver.resolve(
        draggedIDs: drag.activeTaskIDSet,
        targetRow: target,
        targetDepth: depth,
        rowHeight: rowHeight,
        location: CGPoint(x: 0, y: localY),
        allByID: parent.w.tasksByID,
        isManuallySorted: parent.w.filter.sort == nil,
        isGrouped: isGrouped,
        sectionID: section.id,
        previousIndent: previousIndent,
        previousProposal: scopedProposal(),
        horizontalDelta: delta,
        draggedSubtreeDepth: drag.draggedSubtreeDepth
      )
      if drag.lastIndentTargetID != targetID {
        if let previous = drag.lastIndentTargetID { drag.springLoader.cancelHover(for: previous) }
      }
      drag.lastIndentTargetID = targetID
      drag.lastResolvedIndent = decision.resolvedIndentLevel
      if let scope = dragScope {
        drag.updateProposal(decision.proposal, from: scope)
      } else {
        drag.updateProposal(decision.proposal)
      }
      if decision.isValid, parent.w.hasChildren(target.id), parent.w.folded.contains(target.id) {
        let model = parent.w
        let id = target.id
        drag.springLoader.hover(
          id: targetID,
          delay: DragDropTuning.collapsedParentExpandDelay,
          expand: {
            guard model.folded.contains(id) else { return false }
            model.setFold(id, collapsed: false)
            return true
          },
          revert: {
            model.setFold(id, collapsed: true)
          }
        )
      } else {
        drag.springLoader.cancelHover(for: targetID)
      }
      return decision.isValid ? .move : []
    }

    func draggingExited() {
      let drag = DragSessionCoordinator.shared
      drag.springLoader.cancelHover()
      drag.lastIndentTargetID = nil
      drag.lastResolvedIndent = nil
      frozenDestination = nil
      frozenSlot = nil
      frozenScreenRect = nil
      clearTableProposal()
    }

    /// Computes the screen-space landing rect from the unified projected
    /// layout (never from an animating `table.rect(ofRow:)`).
    private func placeholderScreenRect(for slot: DragSlotSpec) -> NSRect? {
      guard let table, let window = table.window,
        let slotRow = items.firstIndex(of: .insertionSlot) else { return nil }
      let layout = projectedLayout()
      guard layout.starts.indices.contains(slotRow) else { return nil }
      let rect = TaskLeadingLayout(showsPriority: parent.properties.contains(.priority))
        .visualRect(depth: slot.indent, width: parent.listWidth, y: layout.starts[slotRow], height: layout.heights[slotRow])
      return window.convertToScreen(table.convert(rect, to: nil))
    }

    func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
      let drag = DragSessionCoordinator.shared
      guard let destination = destination(in: scopedProposal()),
        let slot = resolvedSlot() else {
        frozenDestination = nil
        frozenSlot = nil
        frozenScreenRect = nil
        return false
      }
      // Ensure the insertion slot is materialized in `items` before freezing.
      if items.firstIndex(of: .insertionSlot) == nil {
        syncDragPresentation(animated: false)
      }
      frozenDestination = destination
      frozenSlot = slot
      frozenScreenRect = placeholderScreenRect(for: slot)
      if drag.localPayload != nil, frozenScreenRect != nil {
        sender.animatesToDestination = true
        drag.beginSettlement()
      }
      return true
    }

    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      let drag = DragSessionCoordinator.shared
      let values = taskDropValues(sender)
      guard !values.isEmpty, let destination = frozenDestination ?? destination(in: scopedProposal()),
        let sectionIndex = parent.sections.firstIndex(where: { $0.id == destination.containerID })
      else {
        frozenDestination = nil
        frozenSlot = nil
        frozenScreenRect = nil
        return false
      }
      let section = parent.sections[sectionIndex]
      let local = drag.localPayload != nil
      if local, sender.animatesToDestination, let rect = frozenScreenRect {
        settleDraggingItems(sender, toScreen: rect)
      }
      frozenDestination = nil
      frozenScreenRect = nil
      if !local { frozenSlot = nil }

      let events = parent.w.droppedCalendarEvents(from: values)
      if !events.isEmpty {
        let ok = parent.w.createTasks(from: events, in: section)
        settledResult = local ? ok : nil
        if !local { drag.endDrag(committed: ok) }
        return ok
      }
      let dragged = parent.w.droppedTasks(from: values)
      if !dragged.isEmpty {
        let parentChanged = dragged.contains { $0.parentID != destination.parentID }
        let (spec, toastDestination) = parent.w.makeMoveSpec(
          for: dragged,
          to: section,
          parentID: parentChanged ? .some(destination.parentID) : nil,
          anchorID: destination.anchorID,
          after: destination.insertAfter,
          includeOrdering: parent.w.filter.sort == nil
        )
        let isNesting = destination.parentID != nil
          && destination.parentID == destination.afterID?.uuidString
        let ok = parent.w.commitTaskDrop(
          dragged,
          spec: spec,
          actionLabel: isNesting ? "nest" : "move",
          toastDestination: toastDestination
        )
        settledResult = local ? ok : nil
        if !local { drag.endDrag(committed: ok) }
        return ok
      }
      let anchor = destination.anchorID.flatMap { parent.w.item($0) }
      let linked = anchor.map { parent.w.linkDropped(values, to: $0) } ?? false
      settledResult = local ? linked : nil
      if !local { drag.endDrag(committed: linked) }
      return linked
    }

    func concludeDragOperation(_ sender: NSDraggingInfo?) {
      guard let result = settledResult else { return }
      settledResult = nil
      frozenSlot = nil
      let drag = DragSessionCoordinator.shared
      if drag.localPayload != nil {
        drag.endDrag(committed: result)
      }
    }
  }
}

/// Independent presentation-only row for list drag-and-drop insertion slots.
/// Keeping the slot separate from `AppKitTaskCell` ensures task cells never
/// resize or repaint gaps during a drag.
@MainActor private final class DragInsertionSlotCell: NSTableCellView {
  override var isFlipped: Bool { true }
  private var indent: Int = 0
  private var nested: Bool = false
  private var showsPriority: Bool = true
  private var listWidth: CGFloat = 0

  func configure(indent: Int, nested: Bool, showsPriority: Bool, width: CGFloat) {
    let changed = self.indent != indent || self.nested != nested
      || self.showsPriority != showsPriority || abs(self.listWidth - width) > 0.5
    self.indent = indent
    self.nested = nested
    self.showsPriority = showsPriority
    self.listWidth = width
    if changed { needsDisplay = true }
  }

  override func draw(_ dirtyRect: NSRect) {
    let inset: CGFloat = 2
    let width = listWidth > 0 ? listWidth : bounds.width
    let height = max(0, bounds.height - inset * 2)
    guard height > 1, width > 1 else { return }
    let rect = TaskLeadingLayout(showsPriority: showsPriority)
      .visualRect(depth: indent, width: width, y: inset, height: height)
    let radius = DragDropTuning.previewCornerRadius
    let shape = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
    let tint = boardColor(Kind.tasks.tint)
    tint.withAlphaComponent(nested ? 0.11 : 0.075).setFill()
    shape.fill()
    if nested {
      tint.withAlphaComponent(0.35).setStroke()
      shape.setLineDash([3, 2], count: 2, phase: 0)
      shape.stroke()
    }
  }
}

struct TaskCellStyle: Equatable {
  let scale: CGFloat
  let scheme: Bool
  let locale: Locale
  let rtl, bold, contrast, interactive: Bool

  @MainActor init(_ style: BoardStyle) {
    scale = style.displayScale
    scheme = style.dark
    locale = .current
    rtl = style.rtl
    bold = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    contrast = bold
    interactive = true
  }
}

// Model inputs read by a mounted task cell and its inline properties, apart
// from the row itself. The catalog covers project, label and workflow changes.
struct TaskCellState: Equatable {
  let catalog: UUID
  let group: String
  let history, editing, highlighted, folded, flatView: Bool
  let depth: Int
  let children: [Int]?
  let blocked: Bool
  let stage, parent: String?
  let statusLabelMode: TaskStatusLabelMode
  let query: String
  let titleOnly: Bool
  let excerpt: String?

  @MainActor init(_ w: TaskList, _ row: Todo) {
    let key = row.id.uuidString
    catalog = w.catalogRevision
    group = w.group
    history = w.isHistory
    editing = w.editingRowID == row.id
    highlighted = w.highlighted == row.id
    folded = w.folded.contains(row.id)
    flatView = w.isFlatSubtaskView
    depth = w.plan.depth[key] ?? 0
    children = w.plan.children?[key]
    blocked = w.plan.blocked.contains(row.id)
    stage = w.plan.stages?[key]
    parent = row.parentID.flatMap { w.item(UUID(uuidString: $0))?.name }
    statusLabelMode = w.statusLabelMode
    query = w.query
    titleOnly = w.filter.titleOnly
    excerpt = w.searchPassage(row.id)?.0
  }
}

private final class TaskTableView: NSTableView, HoverTarget {
  override func viewWillMove(toWindow next: NSWindow?) {
    if let window, window !== next {
      WindowPointerRouter.detach(self, from: window)
    }
    super.viewWillMove(toWindow: next)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window {
      WindowPointerRouter.attach(self, to: window)
    }
  }

  private weak var hoveredCell: AppKitTaskCell?

  func movePointer(to point: CGPoint) {
    let index = row(at: convert(point, from: nil))
    let cell = index < 0 ? nil : view(atColumn: 0, row: index, makeIfNecessary: false) as? AppKitTaskCell
    if hoveredCell !== cell {
      hoveredCell?.clearHover()
      hoveredCell = cell
    }
    cell?.movePointer(to: point)
  }

  func clearHover() {
    hoveredCell?.clearHover()
    hoveredCell = nil
  }

  weak var library: TaskList?
  weak var dropCoordinator: TaskTableSurface.Coordinator?

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    dropCoordinator?.draggingEntered(sender) ?? []
  }

  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    dropCoordinator?.draggingUpdated(sender) ?? []
  }

  override func draggingExited(_ sender: NSDraggingInfo?) {
    dropCoordinator?.draggingExited()
  }

  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    dropCoordinator?.prepareForDragOperation(sender) ?? false
  }

  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    dropCoordinator?.performDragOperation(sender) ?? false
  }

  override func concludeDragOperation(_ sender: NSDraggingInfo?) {
    dropCoordinator?.concludeDragOperation(sender)
  }

  // Keep precise trackpad deltas, including momentum, between row boundaries.
  override class var isCompatibleWithResponsiveScrolling: Bool { true }
  override func adjustScroll(_ newVisible: NSRect) -> NSRect { newVisible }

  // NSTableView's modal tracking loop consumes the mouse-up and drag events
  // that the hosted gestures need. Only handle uncovered background here.
  override func mouseDown(with event: NSEvent) {
    guard row(at: convert(event.locationInWindow, from: nil)) < 0, let library else { return }
    if library.selecting { library.endSelection() }
    library.highlighted = nil
  }

  override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }
  override var acceptsFirstResponder: Bool { false }
}

final class TaskListTable: NSView, NSTextFieldDelegate {
  override var isFlipped: Bool { true }
  private let w: TaskList
  private var source: TaskTableSurface.Coordinator?
  private var scroll: NSScrollView?
  var tableViewForTesting: NSTableView? { scroll?.documentView as? NSTableView }
  var coordinatorForTesting: TaskTableSurface.Coordinator? { source }
  private let add = BoardFlipped()
  private let field = NSTextField()
  private let empty = ListAccessory()
  private let completion = TaskCompletionController()
  private var pendingContext = TaskCreationContext()
  private var hasPendingContext = false

  init(w: TaskList) {
    self.w = w
    super.init(frame: .zero)
    wantsLayer = true
    addSubview(add)
    add.wantsLayer = true
    add.layer?.cornerRadius = 9
    let plus = BoardButton("", symbol: "plus") { [weak self] in self?.field.becomeFirstResponder() }
    plus.frame = CGRect(x: 6, y: 4, width: 26, height: 30)
    plus.contentTintColor = .secondaryLabelColor
    plus.setAccessibilityLabel("Add task")
    plus.haruTip = HaruTooltipContent(title: "Add task")
    add.addSubview(plus)
    field.isBordered = false
    field.drawsBackground = false
    // The containing add row draws the focus treatment while the text field
    // remains the first responder. Avoid AppKit's separate editor ring.
    field.focusRingType = .none
    field.font = .systemFont(ofSize: 14)
    field.placeholderString = "Add task"
    field.delegate = self
    add.addSubview(field)
    addSubview(empty)
    completion.configure(library: w, excludingTaskID: nil, enableDuplicates: false) { [weak self] action in
      guard let self else { return nil }
      return TaskCompletionController.prepareAction(
        action, from: self.pendingContext,
        apply: { [weak self] context in
          guard let self else { return }
          self.pendingContext = context
          self.hasPendingContext = context != TaskCreationContext()
        }, in: self.w)
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  func controlTextDidChange(_ note: Notification) {
    guard let sender = note.object as? NSTextField, sender === field else { return }
    completion.handleTextFieldChange(field)
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
    if completion.handleTextFieldCommand(command, textView: textView) { return true }
    if command == #selector(cancelOperation(_:)) {
      completion.dismiss()
      field.stringValue = ""
      pendingContext = TaskCreationContext()
      hasPendingContext = false
      window?.makeFirstResponder(nil)
    } else if command == #selector(insertNewline(_:)) {
      let ctx: TaskCreationContext? = hasPendingContext ? pendingContext : nil
      if w.createInlineTask(field.stringValue, context: ctx) {
        completion.dismiss()
        field.stringValue = ""
        pendingContext = TaskCreationContext()
        hasPendingContext = false
      }
    } else { return false }
    return true
  }
  func controlTextDidBeginEditing(_ note: Notification) { focus(true) }
  func controlTextDidEndEditing(_ note: Notification) {
    completion.titleFieldDidEndEditing()
    focus(false)
  }
  private func focus(_ value: Bool) {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      add.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(value ? 0.015 : 0.04).cgColor
      add.layer?.borderColor = boardColor(Kind.tasks.tint).cgColor
    }
    add.layer?.borderWidth = value ? 1 : 0
  }
  func deactivate() {
    source?.active = false
    (source?.table as? TaskTableView)?.clearHover()
    if field.currentEditor() != nil { window?.makeFirstResponder(nil) }
  }
  func update(_ style: BoardStyle, sections: [TaskSection]? = nil) {
    let width = max(1, bounds.width - style.inspectorInset)
    let top: CGFloat = w.canCapture ? 54 : 0
    add.isHidden = !w.canCapture
    add.frame = CGRect(x: 20, y: 8, width: max(1, width - 40), height: 38)
    field.frame = CGRect(x: 32, y: 10, width: max(1, width - 84), height: 20)
    focus(field.currentEditor() != nil)
    let area = CGRect(x: 0, y: top, width: bounds.width, height: max(1, bounds.height - top))
    let habits = w.listHabitRows
    let grouped = w.listSections(with: habits)
    var rows = sections ?? grouped.sections
    if let preview = w.dropSections {
      rows = rows.map { original in
        guard var next = preview.first(where: { $0.id == original.id }) else { return original }
        next.habits = original.habits
        return next
      }
    }
    empty.isHidden = !habits.isEmpty || rows.contains { !$0.rows.isEmpty } || w.hasMoreSearch || w.searchLoading
    scroll?.isHidden = !empty.isHidden
    if !empty.isHidden {
      empty.frame = area
      empty.reset(w, width: width)
      empty.showEmpty()
      return
    }
    let snapshot = TaskTableSurface(w: w, sections: rows,
      folded: w.query.isEmpty ? w.foldedSections : [],
      foldedTasks: w.query.isEmpty ? w.folded : [],
      habitsCollapsed: w.habitsCollapsed,
      properties: w.listProperties,
      compactSubtasks: w.usesDefaultListProperties,
      flatView: w.isFlatSubtaskView,
      inlineSubtaskParentID: w.inlineSubtaskParentID,
      listWidth: width, contentInset: style.inspectorInset,
      selecting: w.selecting, selection: w.selection, remainder: grouped.remainder)
    if source == nil {
      let coordinator = TaskTableSurface.Coordinator(snapshot)
      source = coordinator
      let view = snapshot.makeScroll(coordinator)
      scroll = view
      addSubview(view)
    }
    if scroll?.frame != area { scroll?.frame = area }
    source?.active = true
    source?.update(snapshot, style: style)
  }
}

private final class HabitTableCell: NSView {
  override var isFlipped: Bool { true }
  private let line = HabitLine(frame: .zero)

  override init(frame: NSRect) {
    super.init(frame: frame)
    addSubview(line)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(_ w: TaskList, progress: HabitProgress, width: CGFloat) {
    line.frame = CGRect(x: 14, y: 0, width: max(0, width - 28), height: 34)
    line.update(w, progress.record, .agenda(progress))
  }
}

private final class DisclosureHeaderView: NSView {
  override var isFlipped: Bool { true }
  private let arrowLayer = CALayer()
  private let iconView = NSImageView()
  private let titleField = NSTextField(labelWithString: "")
  private var onToggle: () -> Void = {}
  private var currentKey: String?
  private var currentExpanded = true
  private var hasIcon = false
  private var mouseDownInside = false
  private var tracking: NSTrackingArea?
  private var inside = false
  private let tipID = UUID()

  var haruTip: HaruTooltipContent? {
    didSet {
      if inside {
        if let haruTip { _ = haruRequestTooltip(id: tipID, content: haruTip, in: bounds) }
        else { haruExitTooltip(id: tipID) }
      }
    }
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    arrowLayer.bounds = CGRect(x: 0, y: 0, width: 14, height: 14)
    arrowLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
    arrowLayer.contentsGravity = .center
    layer?.addSublayer(arrowLayer)

    iconView.imageScaling = .scaleNone
    iconView.isHidden = true
    addSubview(iconView)

    titleField.isEditable = false
    titleField.isSelectable = false
    titleField.isBordered = false
    titleField.drawsBackground = false
    titleField.lineBreakMode = .byTruncatingTail
    titleField.maximumNumberOfLines = 1
    addSubview(titleField)

    setAccessibilityRole(.button)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(
    key: String,
    expanded: Bool,
    icon: (symbol: String, tint: NSColor)?,
    title: NSAttributedString,
    tooltip: String?,
    accessibilityLabel: String,
    accessibilityHelp: String,
    onToggle: @escaping () -> Void
  ) {
    let animateArrow = currentKey == key && currentExpanded != expanded
    let previousExpanded = currentExpanded
    currentKey = key
    currentExpanded = expanded
    self.onToggle = onToggle
    haruTip = tooltip.map { HaruTooltipContent(title: $0) }

    if let icon {
      hasIcon = true
      iconView.isHidden = false
      iconView.image = NSImage(systemSymbolName: icon.symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
          .applying(.init(paletteColors: [icon.tint])))
    } else {
      hasIcon = false
      iconView.isHidden = true
      iconView.image = nil
    }

    titleField.attributedStringValue = title
    setAccessibilityLabel(accessibilityLabel)
    setAccessibilityValue(expanded ? "Expanded" : "Collapsed")
    setAccessibilityHelp(accessibilityHelp)

    refreshArrowImage()
    let targetAngle: CGFloat = expanded ? .pi / 2 : 0
    let targetTransform = CATransform3DMakeRotation(targetAngle, 0, 0, 1)

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    arrowLayer.transform = targetTransform
    CATransaction.commit()

    if animateArrow && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      let anim = CABasicAnimation(keyPath: "transform.rotation.z")
      anim.fromValue = previousExpanded ? CGFloat.pi / 2 : CGFloat(0)
      anim.toValue = targetAngle
      anim.duration = 0.16
      anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      arrowLayer.add(anim, forKey: "disclosure-rotation")
    } else {
      arrowLayer.removeAnimation(forKey: "disclosure-rotation")
    }

    layoutSublayersAndSubviews()
  }

  private func refreshArrowImage() {
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    arrowLayer.contentsScale = scale
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let config = NSImage.SymbolConfiguration(pointSize: 8, weight: .regular)
        .applying(.init(paletteColors: [NSColor(HaruColors.decorativeControl)]))
      let image = NSImage(systemSymbolName: "arrowtriangle.right.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(config)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      arrowLayer.contents = image
      CATransaction.commit()
    }
  }

  private func layoutSublayersAndSubviews() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    arrowLayer.bounds = CGRect(x: 0, y: 0, width: 14, height: 14)
    arrowLayer.position = CGPoint(x: 7, y: bounds.height / 2)
    CATransaction.commit()

    if hasIcon {
      iconView.frame = CGRect(x: 18, y: floor((bounds.height - 16) / 2), width: 16, height: 16)
    }
    let textX: CGFloat = hasIcon ? 39 : 19
    let textHeight: CGFloat = 18
    titleField.frame = CGRect(
      x: textX,
      y: floor((bounds.height - textHeight) / 2),
      width: max(0, bounds.width - textX),
      height: textHeight
    )
  }

  override func layout() {
    super.layout()
    layoutSublayersAndSubviews()
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshArrowImage()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    refreshArrowImage()
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil { refreshArrowImage() }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let region = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    tracking = region
    addTrackingArea(region)
  }

  override func mouseEntered(with event: NSEvent) {
    inside = true
    if let haruTip { _ = haruRequestTooltip(id: tipID, content: haruTip, in: bounds) }
  }

  override func mouseExited(with event: NSEvent) {
    inside = false
    haruExitTooltip(id: tipID)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if window != nil, newWindow == nil {
      inside = false
      haruInvalidateTooltip(id: tipID)
    }
    super.viewWillMove(toWindow: newWindow)
  }

  override func mouseDown(with event: NSEvent) {
    mouseDownInside = true
  }

  override func mouseUp(with event: NSEvent) {
    guard mouseDownInside else { return }
    mouseDownInside = false
    let pt = convert(event.locationInWindow, from: nil)
    if bounds.contains(pt) {
      onToggle()
    }
  }

  override func accessibilityPerformPress() -> Bool {
    onToggle()
    return true
  }
}

private final class ListAccessory: NSView {
  override var isFlipped: Bool { true }
  private weak var model: TaskList?
  private var section: TaskSection?
  private var width: CGFloat = 0
  private(set) var height: CGFloat = 0
  private var disclosureHeader: DisclosureHeaderView?
  private var extraSubviews: [NSView] = []

  func reset(_ w: TaskList, width: CGFloat) {
    prepare(w, width: width)
    clearExtras()
    disclosureHeader?.removeFromSuperview()
    disclosureHeader = nil
    addTask?.removeFromSuperview()
    addTask = nil
  }

  func prepare(_ w: TaskList, width: CGFloat) {
    if model == nil { registerForDraggedTypes([.string, .URL, .init("public.plain-text"), .init("public.text")]) }
    model = w
    self.width = width
    height = 0
  }

  private func clearExtras() {
    for view in extraSubviews { view.removeFromSuperview() }
    extraSubviews.removeAll(keepingCapacity: true)
  }

  private func ensureDisclosureHeader(frame: CGRect) -> DisclosureHeaderView {
    let header: DisclosureHeaderView
    if let existing = disclosureHeader {
      header = existing
    } else {
      header = DisclosureHeaderView(frame: frame)
      disclosureHeader = header
      addSubview(header)
    }
    header.frame = frame
    header.isHidden = false
    return header
  }

  @discardableResult private func button(_ title: String, _ symbol: String?, _ frame: CGRect,
    _ action: @escaping () -> Void) -> BoardButton {
    let control = BoardButton(title, symbol: symbol, click: action)
    control.frame = frame
    addSubview(control)
    extraSubviews.append(control)
    return control
  }
  func showEmpty() {
    guard let w = model else { return }
    section = nil
    let icon = NSImageView(image: NSImage(systemSymbolName: w.query.isEmpty ? w.scope.icon : "magnifyingglass",
      accessibilityDescription: nil) ?? NSImage())
    icon.symbolConfiguration = .init(pointSize: 34, weight: .light)
    icon.contentTintColor = .secondaryLabelColor
    icon.frame = CGRect(x: 0, y: bounds.midY - 40, width: width, height: 40)
    addSubview(icon)
    extraSubviews.append(icon)
    let label = NSTextField(labelWithString: w.hasActiveFilter ? "No matching tasks" : w.emptyTitle)
    label.frame = CGRect(x: 0, y: bounds.midY + 12, width: width, height: 22)
    label.alignment = .center
    label.font = .systemFont(ofSize: 15, weight: .medium)
    label.textColor = .secondaryLabelColor
    addSubview(label)
    extraSubviews.append(label)
    if w.hasActiveFilter {
      button("Clear filters", nil, CGRect(x: width/2 - 45, y: bounds.midY + 38, width: 90, height: 28)) {
        w.clearFilterCriteria()
      }.alignment = .center
    }
  }
  func header(_ group: TaskSection, first: Bool) {
    guard let w = model else { return }
    clearExtras()
    section = group
    height = first ? 34 : 48
    let name = group.label ?? group.day?.formatted(.dateTime.weekday(.wide).month().day()) ?? ""
    let isTodayCompleted = w.scope == .today && w.group.isEmpty && group.label == "Completed"
    let folded = isTodayCompleted ? false : w.isSectionFolded(group)
    let y = height - 30
    let list = group.listID.flatMap { w.catalog.activeGroup($0) }
    let icon: (String, NSColor)? = if let stage = group.stage {
      (stage.symbol, boardColor(stage.tint))
    } else if let list {
      (list.listIconName, boardColor(list.listTintColor))
    } else {
      nil
    }
    let text = NSMutableAttributedString()
    text.append(NSAttributedString(string: name, attributes: [
      .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
      .foregroundColor: NSColor.labelColor.withAlphaComponent(0.86),
    ]))
    text.append(NSAttributedString(string: "  \(group.rows.count)", attributes: [
      .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
      .foregroundColor: NSColor.tertiaryLabelColor,
    ]))

    if let day = group.day, w.scope == .upcoming {
      let work = TaskWorkload(group.rows, day: day)
      var parts = [String]()
      if work.estimated > 0 { parts.append(formatTaskDuration(work.estimated)) }
      if work.ongoing > 0 { parts.append(formatTaskDuration(work.ongoing) + " ongoing") }
      if !parts.isEmpty {
        text.append(NSAttributedString(string: " · " + parts.joined(separator: " · "), attributes: [
          .font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: NSColor.secondaryLabelColor]))
      }
    }
    let toggle = ensureDisclosureHeader(frame: CGRect(x: 22, y: y, width: max(1, width - 74), height: 26))
    toggle.configure(
      key: "section:\(group.id)",
      expanded: !folded,
      icon: icon,
      title: text,
      tooltip: name,
      accessibilityLabel: name,
      accessibilityHelp: folded ? "Double-click to expand group" : "Double-click to collapse group"
    ) {
      if isTodayCompleted { w.showCompletedInList = false }
      else { w.toggleSectionFold(group) }
    }

    if w.canCapture && !isTodayCompleted {
      let plus: BoardButton
      if let existing = addTask {
        plus = existing
      } else {
        plus = BoardButton("", symbol: "plus", click: {})
        addTask = plus
        addSubview(plus)
      }
      plus.isHidden = false
      plus.frame = CGRect(x: width - 46, y: y + 2, width: 22, height: 22)
      plus.click = { w.openComposer(w.creationContext(for: group)) }
      plus.alphaValue = sectionHovered || targeted ? 1 : 0.45
      plus.contentTintColor = .secondaryLabelColor
      plus.setAccessibilityLabel("Add task to " + name)
      plus.haruTip = HaruTooltipContent(title: "Add task")
    } else {
      addTask?.isHidden = true
    }
    needsDisplay = true
  }
  func habitsHeader(_ rows: [HabitProgress], key: String) {
    guard let w = model, !rows.isEmpty else { return }
    clearExtras()
    section = nil
    addTask?.isHidden = true
    height = 32
    let text = NSMutableAttributedString(string: String(localized: "Habits"), attributes: [
      .font: NSFont.systemFont(ofSize: 12, weight: .medium),
      .foregroundColor: NSColor.secondaryLabelColor,
    ])
    if w.showCompletedInList {
      text.append(NSAttributedString(string: "  \(rows.filter(\.complete).count)/\(rows.count)", attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular),
        .foregroundColor: NSColor.tertiaryLabelColor,
      ]))
    }
    let toggle = ensureDisclosureHeader(frame: CGRect(x: 22, y: 0, width: max(1, width - 44), height: 32))
    toggle.configure(
      key: key,
      expanded: !w.habitsCollapsed,
      icon: nil,
      title: text,
      tooltip: nil,
      accessibilityLabel: String(localized: "Habits"),
      accessibilityHelp: w.habitsCollapsed ? "Double-click to expand habits" : "Double-click to collapse habits"
    ) {
      w.habitsCollapsed.toggle()
    }
    needsDisplay = true
  }
  func footer() {
    guard let w = model else { return }
    clearExtras()
    section = nil
    addTask?.isHidden = true
    var showedCompleted = false
    if !w.group.isEmpty && !w.isHistory && w.scope != .trash && w.filter.grouping == nil {
      let n = w.listSummary(for: w.group, includeDescendants: w.currentListHasChildren && w.includeSublists).completedCount
      if n > 0 {
        showedCompleted = true
        let title = NSAttributedString(string: "Completed · \(n)", attributes: [
          .font: NSFont.systemFont(ofSize: 12, weight: .medium),
          .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let toggle = ensureDisclosureHeader(frame: CGRect(x: 22, y: 10, width: max(1, width - 44), height: 32))
        toggle.configure(
          key: "footer:completed",
          expanded: w.showCompletedInList,
          icon: nil,
          title: title,
          tooltip: nil,
          accessibilityLabel: "Completed · \(n)",
          accessibilityHelp: w.showCompletedInList ? "Double-click to hide completed tasks" : "Double-click to show completed tasks"
        ) {
          w.showCompletedInList.toggle()
        }
        height += 42
      }
    } else if w.scope == .today && w.group.isEmpty && !w.isHistory && w.filter.grouping == nil && !w.showCompletedInList {
      let n = w.todayCompletedTasks.count
      if n > 0 {
        showedCompleted = true
        let title = NSAttributedString(string: "Completed · \(n)", attributes: [
          .font: NSFont.systemFont(ofSize: 12, weight: .medium),
          .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let toggle = ensureDisclosureHeader(frame: CGRect(x: 22, y: 10, width: max(1, width - 44), height: 32))
        toggle.configure(
          key: "footer:today-completed",
          expanded: false,
          icon: nil,
          title: title,
          tooltip: nil,
          accessibilityLabel: "Completed · \(n)",
          accessibilityHelp: "Double-click to show completed tasks"
        ) {
          w.showCompletedInList = true
        }
        height += 42
      }
    }
    if !showedCompleted {
      disclosureHeader?.isHidden = true
    }
    if w.searchLoading {
      let spinner = NSProgressIndicator(frame: CGRect(x: width/2 - 8, y: height, width: 16, height: 16))
      spinner.style = .spinning
      spinner.controlSize = .small
      addSubview(spinner)
      extraSubviews.append(spinner)
      spinner.startAnimation(nil)
      height += 16
    } else if w.hasMoreSearch {
      button("Show more results", nil,
        CGRect(x: 0, y: height, width: width, height: 32)) { if !w.searchLoading { w.loadMoreSearch() } }.alignment = .center
      height += 32
    }
    height += w.selecting && !w.selection.isEmpty ? 144 : 96
    needsDisplay = true
  }
  override func mouseDown(with event: NSEvent) {
    if model?.selecting == true { model?.endSelection() }
    model?.highlighted = nil
  }
  private weak var addTask: BoardButton?
  private var sectionHovered = false { didSet { refreshHeader() } }
  private var targeted = false { didSet { refreshHeader() } }
  private func refreshHeader() {
    addTask?.alphaValue = sectionHovered || targeted ? 1 : 0.45
    needsDisplay = true
  }
  private var tracking: NSTrackingArea?
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking); self.tracking = nil }
    guard section != nil else { return }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    tracking = area
    addTrackingArea(area)
  }
  override func mouseEntered(with event: NSEvent) { sectionHovered = true }
  override func mouseExited(with event: NSEvent) { sectionHovered = false }
  override func draw(_ dirtyRect: NSRect) {
    let tint = boardColor(Kind.tasks.tint)
    if section != nil {
      if targeted {
        tint.withAlphaComponent(0.10).setFill()
        let rect = CGRect(x: 14, y: height - 30, width: max(0, width - 28), height: 26)
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
      }
      (targeted ? tint.withAlphaComponent(0.4) : NSColor.labelColor.withAlphaComponent(0.065)).setFill()
      CGRect(x: 24, y: height - 4.5, width: width - 48, height: targeted ? 1.5 : 0.5).fill()
    } else if targeted {
      tint.withAlphaComponent(0.04).setFill()
      bounds.fill()
    }
  }
  private func canAccept(_ sender: NSDraggingInfo) -> Bool {
    guard let w = model, !w.isHistory, w.scope != .trash else { return false }
    if !DragSessionCoordinator.shared.activeTaskIDs.isEmpty { return true }
    let values = taskDropValues(sender)
    return !w.droppedTasks(from: values).isEmpty || !w.droppedCalendarEvents(from: values).isEmpty
  }

  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    draggingUpdated(sender)
  }
  override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
    guard canAccept(sender) else {
      targeted = false
      return []
    }
    targeted = true
    if let section, let w = model, w.isSectionFolded(section) {
      let id = section.id
      DragSessionCoordinator.shared.springLoader.hover(
        id: "section:\(id)",
        delay: DragDropTuning.sidebarSpringLoadDelay,
        expand: { [weak w] in
          guard let w, w.foldedSections.contains(id) else { return false }
          w.foldedSections.remove(id)
          return true
        },
        revert: { [weak w] in
          w?.foldedSections.insert(id)
        }
      )
    }
    return sender.draggingSourceOperationMask.contains(.move) ? .move : .copy
  }
  override func draggingExited(_ sender: NSDraggingInfo?) {
    targeted = false
    if let section {
      DragSessionCoordinator.shared.springLoader.cancelHover(for: "section:\(section.id)")
    }
  }
  override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    guard canAccept(sender) else {
      targeted = false
      return false
    }
    if DragSessionCoordinator.shared.localPayload != nil, let window {
      let targetRect = window.convertToScreen(convert(bounds, to: nil))
      settleDraggingItems(sender, toScreen: targetRect)
      DragSessionCoordinator.shared.beginSettlement()
    }
    return true
  }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    targeted = false
    if let section {
      DragSessionCoordinator.shared.springLoader.cancelHover(for: "section:\(section.id)")
    }
    guard let w = model else { return false }
    let values = taskDropValues(sender)
    let events = w.droppedCalendarEvents(from: values)
    let ok: Bool
    if let section {
      ok = events.isEmpty ? w.moveTasks(w.droppedTasks(from: values), to: section) : w.createTasks(from: events, in: section)
      if ok { w.foldedSections.remove(section.id) }
    } else if !events.isEmpty {
      ok = w.createTasks(from: events, in: w.sections.last)
    } else {
      let tasks = w.droppedTasks(from: values)
      if tasks.isEmpty {
        ok = false
      } else if let lastSection = w.sections.last, w.moveTasks(tasks, to: lastSection) {
        ok = true
      } else if !w.group.isEmpty {
        ok = w.changeFromDrop(tasks, "project", .project(w.group))
      } else if w.scope == .inbox {
        ok = w.changeFromDrop(tasks, "project")
      } else if w.scope == .today {
        ok = w.changeFromDrop(tasks, "schedule", .date(Date()))
      } else {
        ok = false
      }
    }
    if DragSessionCoordinator.shared.localPayload == nil {
      DragSessionCoordinator.shared.endDrag(committed: ok)
    }
    return ok
  }
}

@MainActor private final class InlineSubtaskRow: NSTableCellView, NSTextFieldDelegate {
  override var isFlipped: Bool { true }
  private weak var model: TaskList?
  private var parentID: UUID?
  private var depth: Int = 1
  private var showsPriority = false
  private var width: CGFloat = 0
  private var style: TaskCellStyle?
  private let field = NSTextField()
  private let hint = NSTextField(labelWithString: "↵")
  private var focused = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
    field.isBordered = false
    field.drawsBackground = false
    field.backgroundColor = .clear
    field.font = .systemFont(ofSize: 13.5)
    field.placeholderString = String(localized: "New subtask…")
    field.focusRingType = .none
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.delegate = self
    addSubview(field)
    hint.font = .systemFont(ofSize: 11, weight: .medium)
    hint.textColor = .tertiaryLabelColor
    hint.alignment = .right
    addSubview(hint)
  }
  required init?(coder: NSCoder) { fatalError() }

  func configure(w: TaskList, parentID: UUID, depth: Int, showsPriority: Bool,
    width: CGFloat, style: TaskCellStyle) {
    let targetChanged = self.parentID != parentID || self.model !== w
    self.model = w
    self.parentID = parentID
    self.depth = depth
    self.showsPriority = showsPriority
    self.width = width
    self.style = style
    if targetChanged {
      field.stringValue = ""
      focused = false
    }
    needsLayout = true
    needsDisplay = true
    if !focused {
      focused = true
      DispatchQueue.main.async { [weak self] in
        guard let self, self.model?.inlineSubtaskParentID == self.parentID else { return }
        self.window?.makeFirstResponder(self.field)
        self.field.currentEditor()?.drawsBackground = false
      }
    }
  }

  override func layout() {
    super.layout()
    let titleX = TaskLeadingLayout(showsPriority: showsPriority).contentX(depth: depth)
    let trailing: CGFloat = 46
    let fieldWidth = max(40, width - titleX - trailing)
    if style?.rtl == true {
      field.frame = CGRect(x: trailing, y: 8, width: fieldWidth, height: 18)
      hint.frame = CGRect(x: 22, y: 9, width: 18, height: 16)
    } else {
      field.frame = CGRect(x: titleX, y: 8, width: fieldWidth, height: 18)
      hint.frame = CGRect(x: max(titleX + 10, width - 42), y: 9, width: 18, height: 16)
    }
  }

  override func draw(_ dirtyRect: NSRect) {
    guard let style else { return }
    let bg = CGRect(x: TaskRowMetrics.rowHighlightInset, y: 1,
      width: max(0, width - TaskRowMetrics.rowHighlightInset * 2), height: TaskRowMetrics.rowHeight - 2)
    NSColor.labelColor.withAlphaComponent(0.025).setFill()
    NSBezierPath(roundedRect: bg, xRadius: 7, yRadius: 7).fill()

    let layout = TaskLeadingLayout(showsPriority: showsPriority)
    if showsPriority {
      let rawPriorityX = layout.priorityCenterX(depth: depth)
      let priorityX = style.rtl ? width - rawPriorityX : rawPriorityX
      let glyph = TaskGlyphImages.priority(.none, size: 12)
      glyph.draw(in: CGRect(x: priorityX - 7, y: TaskRowMetrics.rowHeight / 2 - 7, width: 14, height: 14),
        from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    // Subtle completion circle placeholder aligned with sibling completion lane.
    let rawCenterX = layout.completionCenterX(depth: depth)
    let centerX = style.rtl ? width - rawCenterX : rawCenterX
    if let circle = NSImage(systemSymbolName: "circle", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: TaskRowMetrics.completionGlyph, weight: .regular)
        .applying(.init(paletteColors: [NSColor.tertiaryLabelColor]))) {
      let box = CGRect(x: centerX - circle.size.width / 2, y: TaskRowMetrics.rowHeight / 2 - circle.size.height / 2,
        width: circle.size.width, height: circle.size.height)
      circle.draw(in: box, from: .zero, operation: .sourceOver, fraction: 0.7, respectFlipped: true, hints: nil)
    }
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
    if command == #selector(NSResponder.cancelOperation(_:)) {
      model?.inlineSubtaskParentID = nil
      return true
    }
    if command == #selector(NSResponder.insertNewline(_:)) {
      let value = (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
      if value.isEmpty {
        model?.inlineSubtaskParentID = nil
      } else if let model, let parentID, let parent = model.item(parentID) {
        if model.commitInlineSubtask(value, under: parent) {
          field.stringValue = ""
        }
      }
      return true
    }
    return false
  }
}
