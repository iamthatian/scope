import AppKit
import Combine
import Observation

@MainActor private struct TaskTableSurface {
  let w: TaskList
  let sections: [TaskSection]
  let folded: Set<String>
  let foldedTasks: Set<UUID>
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
    case inlineSubtask(Int, UUID, Int)
    case habits(Int, String)
    case footer
  }

  @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    weak var table: NSTableView?
    private var parent: TaskTableSurface
    private var items: [Item] = []
    private var proposalSubscription: AnyCancellable?
    private let cellArtwork = AppKitTaskCell.Artwork()
    private var cellStyle: TaskCellStyle?
    private var dragSubscription: AnyCancellable?
    private var projected = [TaskHoverPresentation]()

    func observeDrag() {
      dragSubscription = DragSessionCoordinator.shared.$activeTaskIDs.sink { [weak self] ids in
        self?.table?.enumerateAvailableRowViews { view, _ in
          (view.view(atColumn: 0) as? AppKitTaskCell)?.setDragged(ids)
        }
      }
      proposalSubscription = DragSessionCoordinator.shared.$proposal.sink { [weak self] proposal in
        guard let self else { return }
        self.preview(proposal)
        self.table?.enumerateAvailableRowViews { view, _ in
          (view.view(atColumn: 0) as? AppKitTaskCell)?.showProposal(proposal)
        }
      }
    }

    // Keep AppKit's hit rectangles and the source view fixed while dragging.
    // Only rotate the contents of equal-height visible sibling rows. Other
    // moves still use the insertion gap, including nested and multi-row drops.
    private func preview(_ proposal: DropProposal) {
      for view in projected { view.preview = nil }
      projected.removeAll(keepingCapacity: true)
      let drag = DragSessionCoordinator.shared
      guard let table, !table.isHiddenOrHasHiddenAncestor, active,
        drag.localPayload != nil, drag.activeTaskIDs.count == 1, let id = drag.activeTaskIDs.first,
        case .insertionGap(let target, let edge, _, let parentID) = proposal,
        let anchor = UUID(uuidString: target), parent.w.editingRowID == nil,
        let from = items.firstIndex(where: {
          guard case .task(_, let key) = $0 else { return false }
          return key == id
        }),
        case .task(let group, _) = items[from], let hit = items.firstIndex(of: .task(group, anchor)),
        from != hit else { return }
      let to = hit + (edge == .after ? 1 : 0) - (from < hit ? 1 : 0)
      let range = min(from, hit)...max(from, hit)
      let section = parent.sections[group]
      var views = [TaskHoverPresentation]()
      var rows = [Todo]()
      for i in range {
        guard case .task(group, let key) = items[i],
          parent.w.plan.children?[key.uuidString] == nil,
          abs((gapBase[items[i]] ?? table.rect(ofRow: i).height) - 34) < 0.5,
          let cell = table.view(atColumn: 0, row: i, makeIfNecessary: false),
          let view = (cell as? AppKitTaskCell)?.presentation
        else { return }
        let task = section.rows[offsets[i]]
        guard task.parentID == parentID else { return }
        views.append(view)
        rows.append(task)
      }
      rows.insert(rows.remove(at: from - range.lowerBound), at: to - range.lowerBound)
      projected = views
      for (view, row) in zip(views, rows) { view.preview = row }
    }

    private var offsets: [Int] = []
    private var guides: [OutlineGuide] = []
    private var heights: [Int: CGFloat] = [:]
    private var pending: [Int: CGFloat] = [:]
    // Measured height before the insertion space opened, including excerpts.
    private var gapBase: [Item: CGFloat] = [:]
    private var scheduled = false
    private var resetHeights = false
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

    private var restore: CGFloat?
    private var reveal: UUID?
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
        && parent.flatView == value.flatView
        && parent.inlineSubtaskParentID == value.inlineSubtaskParentID
      let sameContext = oldStyle == cellStyle && !resetSizes && parent.w === w
      let reuseTasks = sameSnapshot && sameContext && parent.compactSubtasks == value.compactSubtasks
        && parent.foldedTasks == value.foldedTasks && parent.flatView == value.flatView
      let previous = parent
      let sameVisit = visit == w.visitNumber && revision == w.viewportRevision
      let preserve = w.dropSections == nil && !sameRows && sameVisit && !scrolling && active
        && parent.w === w && parent.folded == value.folded
      let anchors = preserve ? viewportAnchors(table) : []
      parent = value
      if visit != w.visitNumber || revision != w.viewportRevision {
        restore = w.restoredOffset
        reveal = nil
      } else if editing != w.editingRowID, let target = w.editingRowID {
        reveal = target
      } else if highlighted != w.highlighted, w.editingRowID == nil, let target = w.highlighted {
        reveal = target
      } else if selected != w.selected && w.restoredOffset == nil {
        reveal = w.selected
      }
      visit = w.visitNumber
      revision = w.viewportRevision
      selected = w.selected
      highlighted = w.highlighted
      editing = w.editingRowID

      let oldItems = items
      let oldGuides = guides
      if !sameRows && rebuildIndex(value) {
        defer {
          if restore == nil, reveal == nil, !anchors.isEmpty {
            restoreViewport(anchors, table: table)
          }
        }
        if sameContext, sameVisit, previous.folded == value.folded,
          previous.foldedTasks != value.foldedTasks, w.dropSections == nil, gapBase.isEmpty,
          applyFoldDelta(from: oldItems, oldGuides: oldGuides, in: table) {
          refreshVisibleRows(reuseTasks: false)
          if restore != nil || reveal != nil { scheduleLayout() }
          return
        }
        if sameContext, sameVisit, previous.folded == value.folded, w.dropSections == nil,
          gapBase.isEmpty, insertTasks(from: oldItems, in: table) {
          refreshVisibleRows(reuseTasks: false)
          if restore != nil || reveal != nil { scheduleLayout() }
          return
        }
        if sameContext, previous.folded == value.folded, moveSingleRow(from: oldItems, in: table) {
          // The temporary reorder changes only positions. Keep its existing
          // hosting graphs alive until authoritative row values arrive.
          if w.dropSections == nil { refreshVisibleRows(reuseTasks: false) }
          if restore != nil || reveal != nil { scheduleLayout() }
          return
        }
        gapBase.removeAll(keepingCapacity: true)
        heights.removeAll(keepingCapacity: true)
        pending.removeAll(keepingCapacity: true)
        table.reloadData()
      } else {
        if resetSizes { invalidateSizes() }
        refreshVisibleRows(reuseTasks: reuseTasks)
      }
      if restore != nil || reveal != nil { scheduleLayout() }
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
      if case .insertionGap(let key, _, _, _) = DragSessionCoordinator.shared.proposal {
        target = UUID(uuidString: key)
      } else { target = editing }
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
      var sizes = [Int: CGFloat](), measurements = [Int: CGFloat]()
      for row in items.indices {
        if next < old.count && items[row] == old[next] {
          if let height = heights[next] { sizes[row] = height }
          if let height = pending[next] { measurements[row] = height }
          next += 1
        } else {
          guard case .task = items[row], inserted.count < items.count - old.count else { return false }
          inserted.insert(row)
        }
      }
      guard next == old.count else { return false }
      // When the changed suffix consists entirely of unmeasured tasks
      // below the mounted rows, only the document length and footer move.
      if let first = inserted.first, first >= NSMaxRange(table.rows(in: table.visibleRect)),
        heights.keys.allSatisfy({ $0 < first }), pending.keys.allSatisfy({ $0 < first }),
        items[first...].dropLast().allSatisfy({ if case .task = $0 { return true }; return false }) {
        var mounted = false
        table.enumerateAvailableRowViews { _, row in if row >= first { mounted = true } }
        if !mounted {
          table.noteNumberOfRowsChanged()
          table.noteHeightOfRows(withIndexesChanged: IndexSet([old.count - 1, items.count - 1]))
          return true
        }
      }
      heights = sizes
      pending = measurements
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        table.insertRows(at: inserted, withAnimation: [])
      }
      return true
    }

    private func moveSingleRow(from old: [Item], in table: NSTableView) -> Bool {
      guard old.count == items.count, table.numberOfRows == items.count,
        let lo = items.indices.first(where: { old[$0] != items[$0] }),
        let hi = items.indices.last(where: { old[$0] != items[$0] }), lo < hi,
        case .task(let group, _) = items[lo],
        items[lo...hi].allSatisfy({ if case .task(group, _) = $0 { return true }; return false })
      else { return false }
      let from: Int, to: Int
      if old[hi] == items[lo], old[lo..<hi].elementsEqual(items[(lo + 1)...hi]) {
        from = hi
        to = lo
      } else if old[lo] == items[hi], old[(lo + 1)...hi].elementsEqual(items[lo..<hi]) {
        from = lo
        to = hi
      } else { return false }

      func remap(_ cache: [Int: CGFloat]) -> [Int: CGFloat] {
        Dictionary(uniqueKeysWithValues: cache.map { row, value in
          let shifted = row == from ? to : row + (from < to ? -1 : 1)
          return ((lo...hi).contains(row) ? shifted : row, value)
        })
      }
      heights = remap(heights)
      pending = remap(pending)
      // Close the old gap in the same AppKit transaction as the move. A
      // geometry callback would otherwise leave it visible for another frame.
      var collapsed = IndexSet()
      if parent.w.dropSections != nil {
        for (item, height) in gapBase {
          guard let index = items.firstIndex(of: item) else { continue }
          heights[index] = height
          pending[index] = nil
          collapsed.insert(index)
        }
        gapBase.removeAll(keepingCapacity: true)
      }
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0
        table.moveRow(at: from, to: to)
        if !collapsed.isEmpty { table.noteHeightOfRows(withIndexesChanged: collapsed) }
      }
      return true
    }

    // Incrementally insert or remove a single contiguous descendant range on
    // task expand/collapse so folding never reloads a large virtualized table.
    private func applyFoldDelta(from old: [Item], oldGuides: [OutlineGuide], in table: NSTableView) -> Bool {
      guard !old.isEmpty, !items.isEmpty, table.numberOfRows == old.count, old.count != items.count else {
        return false
      }
      if items.count > old.count {
        let delta = items.count - old.count
        var prefix = 0
        while prefix < old.count && old[prefix] == items[prefix] { prefix += 1 }
        guard prefix + delta <= items.count,
          old[prefix...].elementsEqual(items[(prefix + delta)...])
        else { return false }
        let range = prefix..<(prefix + delta)
        guard items[range].allSatisfy({ if case .task = $0 { return true }; return false }) else { return false }
        heights = Dictionary(uniqueKeysWithValues: heights.map { ($0.key >= prefix ? $0.key + delta : $0.key, $0.value) })
        pending = Dictionary(uniqueKeysWithValues: pending.map { ($0.key >= prefix ? $0.key + delta : $0.key, $0.value) })
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0
          table.insertRows(at: IndexSet(integersIn: range), withAnimation: [])
        }
        return true
      } else {
        let delta = old.count - items.count
        var prefix = 0
        while prefix < items.count && old[prefix] == items[prefix] { prefix += 1 }
        guard prefix + delta <= old.count,
          items[prefix...].elementsEqual(old[(prefix + delta)...])
        else { return false }
        let range = prefix..<(prefix + delta)
        guard old[range].allSatisfy({ if case .task = $0 { return true }; return false }) else { return false }
        var nextHeights = [Int: CGFloat](), nextPending = [Int: CGFloat]()
        for (row, value) in heights {
          if row < prefix { nextHeights[row] = value }
          else if row >= prefix + delta { nextHeights[row - delta] = value }
        }
        for (row, value) in pending {
          if row < prefix { nextPending[row] = value }
          else if row >= prefix + delta { nextPending[row - delta] = value }
        }
        heights = nextHeights
        pending = nextPending
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0
          table.removeRows(at: IndexSet(integersIn: range), withAnimation: [])
        }
        return true
      }
    }

    private func rebuildIndex(_ value: TaskTableSurface) -> Bool {
      var next: [Item] = []
      var nextGuides: [OutlineGuide] = []
      offsets.removeAll(keepingCapacity: true)
      let depthMap = value.w.plan.depth
      let computeDepths = !value.flatView && (!depthMap.isEmpty || value.inlineSubtaskParentID != nil)
      let inlineParent = value.inlineSubtaskParentID
      for (index, section) in value.sections.enumerated() {
        let group = section.id
        if section.label != nil || section.day != nil {
          next.append(.header(index, group))
          nextGuides.append(.root)
          offsets.append(0)
          if value.folded.contains(section.id) { continue }
        }
        let rows = section.rows
        // Locate where the temporary inline subtask row belongs (after parent's last visible descendant).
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
        // Allow geometric growth for many small grouped sections.
        if value.sections.count == 1 {
          let extra = inlineInsertAfter == nil ? 1 : 2
          next.reserveCapacity(next.count + rows.count + extra)
          nextGuides.reserveCapacity(nextGuides.count + rows.count + extra)
        }
        var sectionDepths: [Int]?
        if computeDepths {
          var depths = [Int]()
          depths.reserveCapacity(rows.count + (inlineInsertAfter == nil ? 0 : 1))
          var hasNested = false
          for offset in rows.indices {
            let d = TaskRowMetrics.clampedDepth(depthMap[rows[offset].id.uuidString] ?? 0)
            if d > 0 { hasNested = true }
            depths.append(d)
            if inlineInsertAfter == offset {
              if inlineDepth > 0 { hasNested = true }
              depths.append(inlineDepth)
            }
          }
          if hasNested { sectionDepths = depths }
        }
        let sectionGuides = sectionDepths.map(OutlineGuide.compute(depths:))
        var guideCursor = 0
        for offset in rows.indices {
          let id = rows[offset].id
          next.append(.task(index, id))
          nextGuides.append(sectionGuides?[guideCursor] ?? .root)
          offsets.append(offset)
          guideCursor += 1
          if inlineInsertAfter == offset, let inlineParent {
            next.append(.inlineSubtask(index, inlineParent, inlineDepth))
            nextGuides.append(sectionGuides?[guideCursor] ?? .root)
            offsets.append(offset)
            guideCursor += 1
          }
        }
        if !section.habits.isEmpty {
          next.append(.habits(index, section.id))
          nextGuides.append(.root)
          offsets.append(0)
        }
      }
      next.append(.footer)
      nextGuides.append(.root)
      offsets.append(0)

      guard items != next || guides != nextGuides else { return false }
      items = next
      guides = nextGuides
      return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ table: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ table: NSTableView, heightOfRow row: Int) -> CGFloat {
      if let height = heights[row] { return height }
      switch items[row] {
      case .header(let section, _): return section == 0 ? 34 : 48
      case .footer: return 96
      case .habits(let section, _): return CGFloat(parent.sections[section].habits.count) * 34
      case .task, .inlineSubtask: return 34
      }
    }

    func tableView(_ table: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
      if case .inlineSubtask(_, let parentID, let depth) = items[row] {
        guard let style = cellStyle else { preconditionFailure("Inline subtask requested before table configuration") }
        let key = NSUserInterfaceItemIdentifier("inline-subtask")
        let view = table.makeView(withIdentifier: key, owner: self) as? InlineSubtaskRow ?? InlineSubtaskRow()
        view.identifier = key
        let guide = guides.indices.contains(row) ? guides[row] : .root
        view.configure(w: parent.w, parentID: parentID, depth: depth, guide: guide, width: parent.listWidth, style: style)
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
          self.reveal = id
          self.scheduleLayout()
        }
        cell.heightChanged = { [weak self, weak table] cell, height in
          guard let self, let table else { return }
          let index = table.row(for: cell)
          guard self.items.indices.contains(index), case .task(_, let id) = self.items[index],
            id == cell.task else { return }
          self.measure(index, height: height)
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
        stage: section.stage, listID: section.listID, rows: [])
      let guide = guides.indices.contains(row) ? guides[row] : .root
      cell.configure(parent.w, row: section.rows[offsets[row]], section: destination,
        properties: parent.properties, compactSubtasks: parent.compactSubtasks,
        flatView: parent.flatView, guide: guide,
        width: parent.listWidth, artwork: cellArtwork, style: style)
      let neighbors = selectionNeighbors(row)
      cell.updateSelection(parent.selecting, parent.selection.contains(section.rows[offsets[row]].id),
        above: neighbors.above, below: neighbors.below)
      measure(row, height: cell.measuredHeight)
    }

    private func selectedTask(at row: Int) -> Bool {
      guard items.indices.contains(row), case .task(_, let id) = items[row] else { return false }
      return parent.selection.contains(id)
    }

    private func selectionNeighbors(_ row: Int) -> (above: Bool, below: Bool) {
      guard parent.selecting, selectedTask(at: row) else { return (false, false) }
      return (selectedTask(at: row - 1), selectedTask(at: row + 1))
    }

    private func measure(_ row: Int, height: CGFloat) {
      let size = ceil(height * 2) / 2
      guard let table, size != (pending[row] ?? tableView(table, heightOfRow: row)) else { return }
      let item = items[row]
      if case .task(_, let id) = item,
        case .insertionGap(let target, _, _, _) = DragSessionCoordinator.shared.proposal,
        target == id.uuidString, gapBase[item] == nil {
        gapBase[item] = pending[row] ?? tableView(table, heightOfRow: row)
      } else if size == gapBase[item] {
        gapBase[item] = nil
      }
      pending[row] = size
      scheduleLayout()
    }

    private func accessory(_ view: ListAccessory, _ row: Int) {
      view.reset(parent.w, width: parent.listWidth)
      switch items[row] {
      case .header(let i, _): view.header(parent.sections[i], first: i == 0)
      case .habits(let i, _): view.habits(parent.sections[i].habits)
      case .footer: view.footer(parent.remainder)
      case .task, .inlineSubtask: return
      }
      measure(row, height: view.height)
    }

    private func refreshVisibleRows(reuseTasks: Bool) {
      guard let table else { return }
      table.enumerateAvailableRowViews { rowView, row in
        guard self.items.indices.contains(row), let view = rowView.view(atColumn: 0) as? NSView else { return }
        if let cell = view as? AppKitTaskCell, let style = self.cellStyle {
          if reuseTasks, case .task(let section, let id) = self.items[row], cell.task == id,
            cell.guide == (self.guides.indices.contains(row) ? self.guides[row] : .root),
            cell.state == TaskCellState(self.parent.w, self.parent.sections[section].rows[self.offsets[row]]) {
            let neighbors = self.selectionNeighbors(row)
            cell.updateSelection(self.parent.selecting, self.parent.selection.contains(id),
              above: neighbors.above, below: neighbors.below)
          } else {
            self.configure(cell, row: row, style: style)
          }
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
      guard let table else { return }
      let visible = table.rows(in: table.visibleRect)
      heights = heights.filter { NSLocationInRange($0.key, visible) }
      pending = pending.filter { NSLocationInRange($0.key, visible) }
      resetHeights = true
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
      if resetHeights || !pending.isEmpty {
        let top = items.indices.contains(anchor) ? table.rect(ofRow: anchor).minY : nil
        let changed = resetHeights ? IndexSet(integersIn: items.indices) : IndexSet(pending.keys)
        resetHeights = false
        heights.merge(pending) { _, new in new }
        pending.removeAll(keepingCapacity: true)
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0
          table.noteHeightOfRows(withIndexesChanged: changed)
        }
        if let top { y = visible.minY + table.rect(ofRow: anchor).minY - top }
      }
      if let restore {
        y = restore
      } else if let reveal, let row = items.firstIndex(where: {
        if case .task(_, reveal) = $0 { return true }
        return false
      }) {
        y = table.rect(ofRow: row).midY - visible.height / 2
      }
      restore = nil
      reveal = nil
      if let y {
        let target = max(0, min(y, table.bounds.height - visible.height))
        if abs(target - table.visibleRect.minY) > 0.5 { table.scroll(NSPoint(x: 0, y: target)) }
      }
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

@MainActor @Observable final class TaskHoverPresentation {
  var hovered = false
  @ObservationIgnored weak var nativeCell: AppKitTaskCell?
  var preview: Todo? {
    didSet { nativeCell?.previewChanged() }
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
  private let add = BoardFlipped()
  private let field = NSTextField()
  private let empty = ListAccessory()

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
    field.font = .systemFont(ofSize: 14)
    field.placeholderString = "Add task"
    field.delegate = self
    add.addSubview(field)
    addSubview(empty)
  }
  required init?(coder: NSCoder) { fatalError() }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
    if command == #selector(cancelOperation(_:)) {
      field.stringValue = ""
      window?.makeFirstResponder(nil)
    } else if command == #selector(insertNewline(_:)) {
      if w.createInlineTask(field.stringValue, context: nil) { field.stringValue = "" }
    } else { return false }
    return true
  }
  func controlTextDidBeginEditing(_ note: Notification) { focus(true) }
  func controlTextDidEndEditing(_ note: Notification) { focus(false) }
  private func focus(_ value: Bool) {
    add.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(value ? 0.015 : 0.04).cgColor
    add.layer?.borderWidth = value ? 1 : 0
    add.layer?.borderColor = boardColor(Kind.tasks.tint).cgColor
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

private final class ListAccessory: NSView {
  override var isFlipped: Bool { true }
  private weak var model: TaskList?
  private var section: TaskSection?
  private var width: CGFloat = 0
  private(set) var height: CGFloat = 0
  func reset(_ w: TaskList, width: CGFloat) {
    if model == nil { registerForDraggedTypes([.string, .URL, .init("public.plain-text"), .init("public.text")]) }
    model = w
    section = nil
    addTask = nil
    sectionHovered = false
    targeted = false
    subviews = []
    self.width = width
    height = 0
  }
  @discardableResult private func button(_ title: String, _ symbol: String?, _ frame: CGRect,
    _ action: @escaping () -> Void) -> BoardButton {
    let control = BoardButton(title, symbol: symbol, click: action)
    control.frame = frame
    addSubview(control)
    return control
  }
  func showEmpty() {
    guard let w = model else { return }
    let icon = NSImageView(image: NSImage(systemSymbolName: w.query.isEmpty ? w.scope.icon : "magnifyingglass",
      accessibilityDescription: nil) ?? NSImage())
    icon.symbolConfiguration = .init(pointSize: 34, weight: .light)
    icon.contentTintColor = .secondaryLabelColor
    icon.frame = CGRect(x: 0, y: bounds.midY - 40, width: width, height: 40)
    addSubview(icon)
    let label = NSTextField(labelWithString: w.hasActiveFilter ? "No matching tasks" : w.emptyTitle)
    label.frame = CGRect(x: 0, y: bounds.midY + 12, width: width, height: 22)
    label.alignment = .center
    label.font = .systemFont(ofSize: 15, weight: .medium)
    label.textColor = .secondaryLabelColor
    addSubview(label)
    if w.hasActiveFilter {
      button("Clear filters", nil, CGRect(x: width/2 - 45, y: bounds.midY + 38, width: 90, height: 28)) {
        w.clearFilterCriteria()
      }.alignment = .center
    }
  }
  func header(_ group: TaskSection, first: Bool) {
    guard let w = model else { return }
    section = group
    height = first ? 34 : 48
    let name = group.label ?? group.day?.formatted(.dateTime.weekday(.wide).month().day()) ?? ""
    let isTodayCompleted = w.scope == .today && w.group.isEmpty && group.label == "Completed"
    let folded = isTodayCompleted ? false : w.isSectionFolded(group)
    let y = height - 30
    let toggle = button("", nil, CGRect(x: 24, y: y, width: max(1, width - 76), height: 26)) {
      if isTodayCompleted { w.showCompletedInList = false }
      else { w.toggleSectionFold(group) }
    }
    toggle.setAccessibilityLabel(name)
    toggle.setAccessibilityValue(folded ? "Collapsed" : "Expanded")
    toggle.setAccessibilityHelp(folded ? "Double-click to expand group" : "Double-click to collapse group")
    toggle.haruTip = HaruTooltipContent(title: name)
    let list = group.listID.flatMap { w.catalog.activeGroup($0) }
    let text = NSMutableAttributedString()
    func append(_ symbol: String, _ size: CGFloat, _ tint: NSColor) {
      if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
          .applying(.init(paletteColors: [tint]))) {
        let attachment = NSTextAttachment()
        attachment.image = image
        text.append(NSAttributedString(attachment: attachment))
        text.append(NSAttributedString(string: "  "))
      }
    }
    append(folded ? "chevron.right" : "chevron.down", 9, .tertiaryLabelColor)
    if let stage = group.stage { append(stage.symbol, 12, boardColor(stage.tint)) }
    else if let list { append(list.listIconName, 12, boardColor(list.listTintColor)) }
    text.append(NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
      .foregroundColor: NSColor.labelColor.withAlphaComponent(0.86)]))
    text.append(NSAttributedString(string: "  \(group.rows.count)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular), .foregroundColor: NSColor.tertiaryLabelColor]))
    toggle.attributedTitle = text
    if w.canCapture && !isTodayCompleted {
      let plus = button("", "plus", CGRect(x: width - 46, y: y + 2, width: 22, height: 22)) {
        w.openComposer(w.creationContext(for: group))
      }
      addTask = plus
      plus.alphaValue = sectionHovered ? 1 : 0.45
      plus.contentTintColor = .secondaryLabelColor
      plus.setAccessibilityLabel("Add task to " + name)
      plus.haruTip = HaruTooltipContent(title: "Add task")
    }
  }
  func habits(_ rows: [HabitProgress]) {
    guard let w = model, !rows.isEmpty else { return }
    let count = w.showCompletedInList ? "  \(rows.filter(\.complete).count)/\(rows.count)" : ""
    button("Habits" + count, w.habitsCollapsed ? "chevron.right" : "chevron.down",
      CGRect(x: 24, y: height, width: width - 48, height: 32)) { w.habitsCollapsed.toggle() }
    height += 32
    guard !w.habitsCollapsed else { return }
    for row in rows {
      let line = HabitLine(frame: CGRect(x: 14, y: height, width: max(0, width - 28), height: 34))
      line.update(w, row.record, .agenda(row))
      addSubview(line)
      height += 34
    }
  }
  func footer(_ rows: [HabitProgress]) {
    guard let w = model else { return }
    if !w.group.isEmpty && !w.isHistory && w.scope != .trash && w.filter.grouping == nil {
      let n = w.listSummary(for: w.group, includeDescendants: w.currentListHasChildren && w.includeSublists).completedCount
      if n > 0 {
        button("Completed · \(n)", w.showCompletedInList ? "chevron.down" : "chevron.right",
          CGRect(x: 24, y: 10, width: width - 48, height: 32)) { w.showCompletedInList.toggle() }
          .contentTintColor = .secondaryLabelColor
        height += 42
      }
    } else if w.scope == .today && w.group.isEmpty && !w.isHistory && w.filter.grouping == nil && !w.showCompletedInList {
      let n = w.todayCompletedTasks.count
      if n > 0 {
        button("Completed · \(n)", "chevron.right",
          CGRect(x: 24, y: 10, width: width - 48, height: 32)) { w.showCompletedInList = true }
          .contentTintColor = .secondaryLabelColor
        height += 42
      }
    }
    habits(rows)
    if w.searchLoading {
      let spinner = NSProgressIndicator(frame: CGRect(x: width/2 - 8, y: height, width: 16, height: 16))
      spinner.style = .spinning
      spinner.controlSize = .small
      addSubview(spinner)
      spinner.startAnimation(nil)
      height += 16
    } else if w.hasMoreSearch {
      button("Show more results", nil,
        CGRect(x: 0, y: height, width: width, height: 32)) { if !w.searchLoading { w.loadMoreSearch() } }.alignment = .center
      height += 32
    }
    height += w.selecting && !w.selection.isEmpty ? 144 : 96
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
      if targeted || sectionHovered {
        (targeted ? tint.withAlphaComponent(0.10) : NSColor.labelColor.withAlphaComponent(0.028)).setFill()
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
  override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { targeted = true; return .move }
  override func draggingExited(_ sender: NSDraggingInfo?) { targeted = false }
  override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    targeted = false
    guard let w = model else { return false }
    let values = taskDropValues(sender)
    let events = w.droppedCalendarEvents(from: values)
    if let section {
      let ok = events.isEmpty ? w.moveTasks(w.droppedTasks(from: values), to: section) : w.createTasks(from: events, in: section)
      if ok { w.foldedSections.remove(section.id) }
      return ok
    }
    if !events.isEmpty {
      return w.createTasks(from: events, in: w.sections.last)
    }
    let tasks = w.droppedTasks(from: values)
    guard !tasks.isEmpty else { return false }
    if let lastSection = w.sections.last, w.moveTasks(tasks, to: lastSection) {
      return true
    }
    if !w.group.isEmpty {
      return w.changeFromDrop(tasks, "project", .project(w.group))
    }
    if w.scope == .inbox {
      return w.changeFromDrop(tasks, "project")
    }
    if w.scope == .today {
      return w.changeFromDrop(tasks, "schedule", .date(Date()))
    }
    return false
  }
}

@MainActor private final class InlineSubtaskRow: NSTableCellView, NSTextFieldDelegate {
  override var isFlipped: Bool { true }
  private weak var model: TaskList?
  private var parentID: UUID?
  private var depth: Int = 1
  private var guide = OutlineGuide.root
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

  func configure(w: TaskList, parentID: UUID, depth: Int, guide: OutlineGuide, width: CGFloat, style: TaskCellStyle) {
    let targetChanged = self.parentID != parentID || self.model !== w
    self.model = w
    self.parentID = parentID
    self.depth = depth
    self.guide = guide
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
    let titleX = TaskRowMetrics.titleX(depth: depth)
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
    guard let style, let context = NSGraphicsContext.current?.cgContext else { return }
    let bg = CGRect(x: TaskRowMetrics.rowHighlightInset, y: 1,
      width: max(0, width - TaskRowMetrics.rowHighlightInset * 2), height: TaskRowMetrics.rowHeight - 2)
    NSColor.labelColor.withAlphaComponent(0.025).setFill()
    NSBezierPath(roundedRect: bg, xRadius: 7, yRadius: 7).fill()

    // Draw matching ancestor hierarchy guides.
    let clamped = TaskRowMetrics.clampedDepth(guide.depth)
    if clamped > 0 && guide.visibleMask != 0 {
      let pixel = 1 / style.scale
      NSColor.labelColor.withAlphaComponent(style.scheme ? 0.14 : 0.13).setFill()
      for level in 0..<clamped {
        let bit = UInt64(1) << level
        guard (guide.visibleMask & bit) != 0 else { continue }
        let continues = (guide.continuationMask & bit) != 0
        let rawX = style.rtl ? width - TaskRowMetrics.guideX(level: level) : TaskRowMetrics.guideX(level: level)
        let x = (rawX * style.scale).rounded(.down) / style.scale
        let endY: CGFloat = continues ? bounds.height : (TaskRowMetrics.rowHeight - 6)
        context.fill(CGRect(x: x, y: 0, width: pixel, height: max(0, endY)))
      }
    }

    // Subtle completion circle placeholder aligned with sibling completion lane.
    let rawCenterX = TaskRowMetrics.completionCenterX(depth: depth)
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
