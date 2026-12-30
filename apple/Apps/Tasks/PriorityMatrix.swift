import AppKit
import Combine

/// Keep only the controls intersecting the viewport. Measured heights survive
/// scrolling, while unvisited rows contribute an estimate to the scroll range.
final class PriorityMatrix: NSScrollView, DragPresentationSurface {
  private let w: TaskList
  private let open: (Todo) -> Void
  private let document = BoardFlipped()
  private var quadrants = [Quadrant]()
  private var revision: UInt64?
  private var catalog: UUID?
  private var style: BoardStyle?
  private var size = CGSize.zero
  private var panel: BoardPanel?
  private var pendingMatrix: (target: Int, ids: [UUID])? {
    didSet {
      let changed = Set([oldValue?.target, pendingMatrix?.target].compactMap { $0 })
      if !changed.isEmpty || pendingMatrix == nil {
        reconcileQuadrants(animate: false)
      }
    }
  }
  private var hover: Int? {
    didSet {
      guard oldValue != hover else { return }
      // Incrementally reconcile all affected quadrants and animate displacement
      // and container geometry together in a single layout pass.
      reconcileQuadrants(animate: true)
    }
  }
  private var drag: DragSessionCoordinator { .shared }
  private var dragScope: DropPresentationID? {
    guard let window else { return nil }
    return DropPresentationID(windowID: window.windowNumber,
      paneID: ObjectIdentifier(w), surface: "matrix")
  }
  private var reduceMotion: Bool {
    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
  }
  var dragPresentationID: DropPresentationID? { dragScope }

  func resolveDestination(at point: CGPoint) -> TaskDropDestination? {
    for group in quadrants where group.frame.contains(point) {
      return TaskDropDestination(
        containerID: "matrix-\(group.index)",
        parentID: nil,
        beforeID: nil,
        afterID: nil,
        depth: 0
      )
    }
    return nil
  }

  func presentDestination(_ destination: TaskDropDestination?) {
    guard let destination,
      destination.containerID.hasPrefix("matrix-"),
      let index = Int(destination.containerID.dropFirst("matrix-".count)),
      quadrants.indices.contains(index)
    else {
      hover = nil
      return
    }
    hover = index
  }

  func destinationScreenRect(for destination: TaskDropDestination) -> CGRect? {
    guard destination.containerID.hasPrefix("matrix-"),
      let index = Int(destination.containerID.dropFirst("matrix-".count)),
      quadrants.indices.contains(index)
    else { return nil }
    return quadrants[index].placeholderScreenRect()
  }

  func completeSettlement(committed: Bool) {
    hover = nil
    if !committed { pendingMatrix = nil }
    reconcileQuadrants(animate: !committed)
  }
  private let headings = ["Do first", "Schedule", "Delegate", "Reconsider"]
  private let rules = ["Important · Due today or earlier", "Important · Later or undated",
    "Lower priority · Due today or earlier", "Lower priority · Later or undated"]
  private let compactRules = ["Important · Due", "Important · Later", "Low priority · Due", "Low priority · Later"]
  private let colors = [boardColor(HaruColors.priorityHigh), boardColor(HaruColors.priorityLow),
    boardColor(HaruColors.priorityMedium), boardColor(HaruColors.statusNeutral)]
  private var columns = 2
  private var compact = false
  private var busy = false
  private var dragSubscription: AnyCancellable?
  private var pad: CGFloat { compact ? 10 : 14 }

  init(w: TaskList, open: @escaping (Todo) -> Void) {
    self.w = w
    self.open = open
    super.init(frame: .zero)
    wantsLayer = true
    drawsBackground = false
    hasVerticalScroller = true
    autohidesScrollers = true
    documentView = document
    for index in headings.indices {
      let group = Quadrant()
      group.index = index
      group.owner = self
      document.addSubview(group)
      quadrants.append(group)
    }
    contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(PriorityMatrix.tileRows as (PriorityMatrix) -> () -> Void),
      name: NSView.boundsDidChangeNotification, object: contentView)
    dragSubscription = DragSessionCoordinator.shared.$stateRevision.sink { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshDragVisibility() }
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  private var projectedTarget: Int? { pendingMatrix?.target ?? hover }
  private var lastSuppressedIDs: Set<UUID> = []

  /// Keeps the native drag source view mounted at alpha 0 while closing its
  /// vacated layout space smoothly so surrounding rows spring upward.
  private func refreshDragVisibility() {
    let suppressed = drag.suppressedSourceTaskIDs(in: dragScope)
    guard suppressed != lastSuppressedIDs else { return }
    lastSuppressedIDs = suppressed
    reconcileQuadrants(animate: true)
  }

  /// Predicts the final sorted insertion slot inside an automatically ordered
  /// destination quadrant so the placeholder matches the post-commit position.
  private func predictedInsertionIndex(for movingIDs: [UUID], into targetTasks: [Todo]) -> Int {
    guard let firstID = movingIDs.first else { return targetTasks.count }
    let visibleOrder = Dictionary(uniqueKeysWithValues: w.visible.enumerated().map { ($1.id, $0) })
    if let firstRank = visibleOrder[firstID],
      let idx = targetTasks.firstIndex(where: { (visibleOrder[$0.id] ?? Int.max) > firstRank }) {
      return idx
    }
    return targetTasks.count
  }

  /// Reconciles all four quadrants by stable task identity without tearing down
  /// headers, subviews, or measured row heights. Source space closes smoothly
  /// during drag while the destination opens a dedicated `BoardGap` placeholder
  /// at the predicted final position.
  private func reconcileQuadrants(animate: Bool) {
    guard style != nil, bounds.width > 0 else { return }
    let base = w.matrixRows()
    let rows = pendingMatrix.map { projected(base, target: $0.target, ids: $0.ids, committed: true) } ?? base
    let suppressed = pendingMatrix == nil ? drag.suppressedSourceTaskIDs(in: dragScope) : []
    let activeIDs = pendingMatrix == nil ? drag.activeTaskIDs : []
    let activeHover = pendingMatrix == nil ? hover : nil
    let estimate: CGFloat = compact ? 44 : 75

    for (i, group) in quadrants.enumerated() {
      let oldMountedByID = group.mountedByID
      let rawTasks = rows.indices.contains(i) ? rows[i] : []
      // Exclude suppressed source tasks from the laid-out list so the source
      // quadrant smoothly closes the vacated space, while keeping their mounted
      // views alive at alpha 0 so AppKit's native drag session stays intact.
      let nextTasks = suppressed.isEmpty
        ? rawTasks
        : rawTasks.filter { !suppressed.contains($0.id) }
      let insertionIndex: Int?
      if activeHover == i, !activeIDs.isEmpty {
        insertionIndex = predictedInsertionIndex(for: activeIDs, into: nextTasks)
      } else {
        insertionIndex = nil
      }

      group.tasks = nextTasks
      group.insertionIndex = insertionIndex
      let slotCount = nextTasks.count + (insertionIndex == nil ? 0 : 1)
      let placeholderHeight = (drag.draggedItemHeight ?? (compact ? 36 : 52)) + 8
      group.heights = RowHeights(slotCount, estimate: estimate)
      var nextMountedByID = [UUID: NSView]()
      var keptIDs = Set<UUID>()
      for (taskIndex, task) in nextTasks.enumerated() {
        let slot = insertionIndex.map { taskIndex >= $0 ? taskIndex + 1 : taskIndex } ?? taskIndex
        if let view = oldMountedByID[task.id] {
          nextMountedByID[task.id] = view
          keptIDs.insert(task.id)
          group.heights.measure(slot, view.frame.height + 8)
        } else if let cached = group.heightCache[task.id] {
          group.heights.measure(slot, cached)
        }
      }
      if let insertionIndex {
        group.heights.measure(insertionIndex, placeholderHeight)
      }

      // Preserve suppressed source views hidden off-layout; remove unmounted rows.
      var nextSuppressed = [UUID: NSView]()
      for (id, view) in oldMountedByID where !keptIDs.contains(id) {
        if suppressed.contains(id) {
          view.alphaValue = 0
          nextSuppressed[id] = view
        } else {
          view.removeFromSuperview()
        }
      }
      for (id, view) in group.suppressedViews {
        if let reused = nextMountedByID[id] {
          if reused !== view { view.removeFromSuperview() }
        } else if nextTasks.contains(where: { $0.id == id }) {
          view.alphaValue = 1
          nextMountedByID[id] = view
          keptIDs.insert(id)
        } else if suppressed.contains(id) {
          view.alphaValue = 0
          nextSuppressed[id] = view
        } else {
          view.removeFromSuperview()
        }
      }
      group.mountedByID = nextMountedByID
      group.suppressedViews = nextSuppressed
      group.countField?.stringValue = (nextTasks.count + (insertionIndex == nil ? 0 : activeIDs.count)).formatted()
      group.countField?.sizeToFit()
      group.emptyField?.isHidden = !nextTasks.isEmpty || insertionIndex != nil
      group.needsDisplay = true
    }
    tileRows(animate: animate)
  }

  func update(_ next: BoardStyle) {
    let geometryChanged = style != next || size != bounds.size || catalog != w.catalogRevision
    guard revision != w.rowsRevision || geometryChanged else { return }
    let firstLoad = style == nil
    revision = w.rowsRevision
    catalog = w.catalogRevision
    style = next
    size = bounds.size
    if firstLoad || geometryChanged {
      reload()
    } else {
      // Incremental reconciliation preserves mounted views and height cache
      // when rows update after drop persistence completes.
      reconcileQuadrants(animate: false)
    }
  }

  private func reload(changed: Set<Int>? = nil) {
    guard let style, bounds.width > 0 else { return }
    let width = bounds.width - style.inspectorInset
    columns = width < 310 ? 1 : 2
    compact = columns == 2 && width < 520
    let base = w.matrixRows()
    let rows = pendingMatrix.map { projected(base, target: $0.target, ids: $0.ids, committed: true) } ?? base
    let suppressed = pendingMatrix == nil ? drag.suppressedSourceTaskIDs(in: dragScope) : []
    let activeIDs = pendingMatrix == nil ? drag.activeTaskIDs : []
    let activeHover = pendingMatrix == nil ? hover : nil
    let cellWidth = max(1, (width - 4 - 8 * CGFloat(columns - 1)) / CGFloat(columns))
    for (i, group) in quadrants.enumerated() {
      if let changed, !changed.contains(i) { continue }
      group.subviews = []
      group.mountedByID.removeAll()
      group.mountedTasks.removeAll()
      group.suppressedViews.removeAll()
      group.heightCache.removeAll()
      group.placeholder = nil
      let rawTasks = rows.indices.contains(i) ? rows[i] : []
      group.tasks = suppressed.isEmpty ? rawTasks : rawTasks.filter { !suppressed.contains($0.id) }
      group.insertionIndex = (activeHover == i && !activeIDs.isEmpty)
        ? predictedInsertionIndex(for: activeIDs, into: group.tasks) : nil
      let slotCount = group.tasks.count + (group.insertionIndex == nil ? 0 : 1)
      group.heights = RowHeights(slotCount, estimate: compact ? 44 : 75)
      group.frame.size.width = cellWidth
      group.needsDisplay = true
      let tint = colors[i]
      var x = pad
      if !compact {
        let dot = NSView(frame: CGRect(x: x, y: pad + (w.canCapture ? 11.5 : 3), width: 9, height: 9))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 4.5
        dot.layer?.backgroundColor = tint.cgColor
        group.addSubview(dot)
        x += 17
      }
      let middle = pad + (w.canCapture ? 16 : 8)
      let title = NSTextField(labelWithString: headings[i])
      title.font = .boldSystemFont(ofSize: compact ? 11 : 13)
      title.textColor = compact ? tint : .labelColor
      title.sizeToFit()
      title.frame.origin = CGPoint(x: x - 2, y: middle - title.frame.height/2)
      group.addSubview(title)
      let count = NSTextField(labelWithString: group.tasks.count.formatted())
      count.textColor = .secondaryLabelColor
      count.sizeToFit()
      count.frame.origin = CGPoint(x: title.frame.maxX + 4, y: middle - count.frame.height/2)
      group.addSubview(count)
      group.countField = count
      if w.canCapture {
        let create = BoardButton("", symbol: "plus") { [weak w] in
          guard let w else { return }
          w.openComposer(TaskCreationContext(origin: .listGroup, projectId: w.group.isEmpty ? nil : w.group,
            priority: i < 2 ? 2 : 1))
          if i.isMultiple(of: 2) { w.composer.setDeadline(.now) }
        }
        create.frame = CGRect(x: cellWidth - pad - 32, y: pad, width: 32, height: 32)
        create.haruTip = HaruTooltipContent(title: "Add to " + headings[i])
        create.setAccessibilityLabel("Add to " + headings[i])
        group.addSubview(create)
      }
      let rule = NSTextField(wrappingLabelWithString: compact ? compactRules[i] : rules[i])
      rule.textColor = boardColor(HaruColors.secondaryTone(opacity: 1))
      rule.font = .systemFont(ofSize: 10)
      let available = max(1, cellWidth - 2 * pad)
      let height = ceil((rule.stringValue as NSString).boundingRect(with: CGSize(width: available, height: 100),
        options: .usesLineFragmentOrigin, attributes: [.font: rule.font!]).height)
      rule.frame = CGRect(x: pad - 2, y: pad + (w.canCapture ? 40 : 24), width: available + 4, height: height + 1)
      group.addSubview(rule)
      group.start = rule.frame.maxY + 8
      let empty = NSTextField(labelWithString: "No tasks")
      empty.textColor = .secondaryLabelColor
      empty.frame = CGRect(x: pad - 2, y: group.start + 14, width: available, height: 20)
      empty.isHidden = !group.tasks.isEmpty
      group.addSubview(empty)
      group.emptyField = empty
    }
    tileRows(animate: false)
  }

  @objc private func tileRows() {
    tileRows(animate: false)
  }

  private func tileRows(animate: Bool) {
    guard !busy, style != nil else { return }
    busy = true
    defer { busy = false }
    let visible = contentView.bounds.insetBy(dx: 0, dy: -32)
    let shouldAnimate = animate && !reduceMotion
    let placeholderHeight = max(compact ? 26 : 40, drag.draggedItemHeight ?? (compact ? 36 : 52))
    var y: CGFloat = 2
    var bottom = y
    var targetQuadrantFrames = [CGRect](repeating: .zero, count: quadrants.count)

    // Single pass: mount visible rows & placeholder, compute all 4 target
    // quadrant frames first, then animate container geometry together so upper
    // quadrant expansion pushes lower quadrants cleanly in unison.
    for (index, group) in quadrants.enumerated() {
      let width = group.frame.width
      let insertion = group.insertionIndex
      let slotCount = group.tasks.count + (insertion == nil ? 0 : 1)
      let origin = y + group.start
      let (first, offset) = group.heights.locate(visible.minY - origin)
      var cursor = origin + offset
      var end = first
      let inset: CGFloat = 6
      var keepIDs = Set<UUID>()
      var sawPlaceholder = false
      while cursor < visible.maxY && end < slotCount {
        if let insertion, end == insertion {
          sawPlaceholder = true
          let marker = group.placeholder ?? {
            let gap = BoardGap()
            gap.cornerRadius = DragDropTuning.previewCornerRadius
            gap.wantsLayer = true
            gap.alphaValue = 0
            group.addSubview(gap)
            group.placeholder = gap
            return gap
          }()
          let frame = CGRect(
            x: pad - inset,
            y: cursor - y,
            width: max(1, width - pad * 2 + inset * 2),
            height: placeholderHeight
          )
          if shouldAnimate && !marker.frame.isEmpty {
            marker.moveWithSpring(to: frame, reduceMotion: false)
          } else {
            marker.frame = frame
          }
          marker.needsDisplay = true
          marker.animateDragAppearance(reduceMotion: reduceMotion)
          let stride = placeholderHeight + 8
          group.heights.measure(end, stride)
          cursor += stride
          end += 1
          continue
        }
        let taskIndex = insertion.map { end > $0 ? end - 1 : end } ?? end
        let task = group.tasks[taskIndex]
        keepIDs.insert(task.id)
        let existingView = group.mountedByID[task.id]
        let isFresh = existingView == nil
        let view: NSView
        if let existingView, group.mountedTasks[task.id] == task {
          view = existingView
        } else {
          let rebuilt = makeRow(task, index, width: width - pad * 2 + inset * 2, inset: inset)
          if let existingView {
            rebuilt.frame.origin = existingView.frame.origin
            existingView.removeFromSuperview()
          }
          group.addSubview(rebuilt)
          group.mountedByID[task.id] = rebuilt
          group.mountedTasks[task.id] = task
          view = rebuilt
        }
        if view.superview == nil {
          group.addSubview(view)
          group.mountedByID[task.id] = view
          group.mountedTasks[task.id] = task
        }
        view.alphaValue = 1
        let targetFrame = CGRect(
          x: pad - inset,
          y: cursor - y,
          width: view.frame.width,
          height: view.frame.height
        )
        if shouldAnimate && !isFresh {
          view.moveWithSpring(to: targetFrame, reduceMotion: false)
        } else {
          view.frame = targetFrame
        }
        let stride = view.frame.height + 8
        group.heightCache[task.id] = stride
        group.heights.measure(end, stride)
        cursor += stride
        end += 1
      }
      if !sawPlaceholder, let marker = group.placeholder {
        marker.removeFromSuperview()
        group.placeholder = nil
      }
      for (id, view) in group.mountedByID where !keepIDs.contains(id) {
        view.removeFromSuperview()
        group.mountedByID[id] = nil
        group.mountedTasks[id] = nil
      }
      let total = group.heights.total
      let height = max(compact ? 130 : 156, group.start + (slotCount == 0 ? 44 : total - 8) + pad)
      let column = index % columns
      let x = style?.rtl == true ? columns - 1 - column : column
      targetQuadrantFrames[index] = CGRect(x: 2 + CGFloat(x) * (width + 8), y: y, width: width, height: height)
      bottom = max(bottom, targetQuadrantFrames[index].maxY)
      if column == columns - 1 { y = bottom + 12 }
    }

    for (index, group) in quadrants.enumerated() {
      let frame = targetQuadrantFrames[index]
      if shouldAnimate && !group.frame.isEmpty {
        group.moveWithSpring(to: frame, reduceMotion: false)
      } else {
        group.frame = frame
      }
    }
    let nextDocSize = CGSize(width: contentSize.width, height: max(bottom + 2, contentSize.height))
    if document.frame.size != nextDocSize {
      let savedOrigin = contentView.bounds.origin
      document.frame.size = nextDocSize
      let maxScrollY = max(0, nextDocSize.height - contentView.bounds.height)
      let clampedY = min(savedOrigin.y, maxScrollY)
      if abs(contentView.bounds.origin.y - clampedY) > 0.5 {
        contentView.scroll(to: NSPoint(x: savedOrigin.x, y: clampedY))
        reflectScrolledClipView(contentView)
      }
    }
  }

  private func makeRow(_ task: Todo, _ index: Int, width: CGFloat, inset: CGFloat) -> NSView {
    let row = MatrixRow()
    let x: CGFloat = inset + (compact ? 23 : 26)
    let label = MatrixLabel()
    label.action = { [weak self] in self?.open(task) }
    label.menuAction = { [weak self, weak label] in
      guard let self, let label else { return }
      self.showMenu(task, index, label)
    }
    label.wantsLayer = true
    label.layerContentsRedrawPolicy = .onSetNeedsDisplay
    label.setAccessibilityElement(true)
    label.setAccessibilityRole(.button)
    label.setAccessibilityLabel(task.name)
    let lineWidth = max(1, width - x - inset - (compact ? 0 : 36))
    var height: CGFloat = 0
    func line(_ value: String, _ size: CGFloat, _ tint: NSColor) {
      if value.isEmpty { return }
      let text = NSAttributedString(string: value, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: tint])
      if height > 0 { height += 4 }
      let h = ceil(text.boundingRect(with: CGSize(width: lineWidth, height: .greatestFiniteMagnitude),
        options: .usesLineFragmentOrigin).height)
      label.lines.append((text, CGRect(x: 0, y: height, width: lineWidth, height: h)))
      height += h
    }
    let titleSize: CGFloat = compact ? 11 : 13
    line(task.name, titleSize, .labelColor)
    if !compact {
      let dates = TaskDates(row: task, scope: w.scope)
      line(dates.summary, 12, dates.overdue ? boardColor(HaruColors.statusOverdue) : .secondaryLabelColor)
    }
    if let id = task.collectionID, w.group != id { line(w.catalog.label(id), 10, .secondaryLabelColor) }
    let top: CGFloat = compact ? 6 : 8
    let bottom: CGFloat = compact ? 6 : 8
    let titleFont = NSFont.systemFont(ofSize: titleSize)
    let firstLineHeight = ceil(titleFont.ascender - titleFont.descender)
    let firstLineMidY = top + firstLineHeight / 2 + 1
    label.frame = CGRect(x: x, y: top, width: lineWidth, height: height)
    row.frame.size = CGSize(width: width, height: max(compact ? 26 : 40, top + height + bottom))
    row.addSubview(label)
    let statePresentation = w.statePresentation(for: task)
    let toggle = BoardButton("", symbol: statePresentation.symbol) {}
    toggle.click = { [weak self, weak w, weak toggle] in
      guard let w else { return }
      switch statePresentation.interaction {
      case .toggleCompletion:
        w.toggle(task)
      case .selectWorkflowStatus:
        guard let self, let toggle else { return }
        self.panel?.close()
        let next = BoardCommands(w: w, row: task).editor(.status)
        self.panel = next
        next.closed = { [weak self, weak next] in
          if self?.panel === next { self?.panel = nil }
        }
        next.show(from: toggle, rect: toggle.bounds)
      }
    }
    toggle.image = toggle.image?.withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
    toggle.contentTintColor = statePresentation.tint == .secondary
      ? boardColor(HaruColors.secondaryTone(opacity: 0.65))
      : boardColor(statePresentation.tint)
    toggle.frame = CGRect(x: inset - 2, y: round(firstLineMidY - 11), width: 22, height: 22)
    toggle.setAccessibilityLabel(statePresentation.accessibilityLabel)
    toggle.haruTip = HaruTooltipContent(title: statePresentation.tooltip)
    row.addSubview(toggle)
    row.taskTitle = task.name
    row.label = label
    row.toggle = toggle
    if !compact {
      let menu = BoardButton("", symbol: "ellipsis", click: label.menuAction)
      menu.frame = CGRect(x: width - inset - 28, y: round(firstLineMidY - 14), width: 28, height: 28)
      menu.setAccessibilityLabel("Move or edit " + task.name)
      row.addSubview(menu)
      row.actionButton = menu
    }
    label.dragHost = row
    label.dragEntry = .init(view: label, direct: true, isEnabled: { true },
      payload: { [weak self] in self?.dragRows(task).map(\.referenceText).joined(separator: "\n") ?? "" },
      // The preview is the real matrix row (completion control, title, date
      // and project lines), not a generic title pill. `sourceView` keeps the
      // pointer anchored to the same point of the row even though the label
      // is the hit-test anchor.
      nativePreview: { [weak row] in
        guard let row,
          let image = NativeDragPreview.snapshot(of: row, padding: 10, cornerRadius: 7,
            surface: boardColor(HaruColors.surfaceSidebar),
            outline: NSColor.labelColor.withAlphaComponent(0.08),
            shadow: true, scale: row.window?.backingScaleFactor,
            appearance: row.effectiveAppearance)
        else { return boardPreview(task) }
        return image
      },
      sourceView: { [weak row] in row },
      onBegin: { [weak self, weak row] in
        guard let self else { return }
        let rows = self.dragRows(task)
        self.drag.beginTaskDrag(ids: rows.map(\.id),
          itemHeight: row?.bounds.height, itemWidth: row?.bounds.width,
          sourceKind: .other, sourceScope: self.dragScope)
      }, onEnd: { [weak self] ok in
        self?.hover = nil
        DragSessionCoordinator.shared.endDrag(committed: ok)
      })
    return row
  }

  private func showMenu(_ task: Todo, _ index: Int, _ label: NSView) {
    panel?.close()
    let moves = headings.indices.filter { $0 != index }.map { i in
      BoardAction(headings[i]) { [weak self] in self?.move([task], to: i) }
    }
    panel = BoardPanel(actions: [
      BoardAction(task.pinned ? "Unpin" : "Pin") { [weak w] in w?.togglePinned([task]) },
      BoardAction("Due today") { [weak w] in w?.change([task], "deadline", .date(.now)) },
      BoardAction("Clear deadline") { [weak w] in w?.change([task], "deadline") },
      BoardAction("Move to", children: moves)
    ], width: 230)
    panel?.show(from: label, rect: label.bounds)
  }
  /// Matches the Rust matrix transaction (`crates/haru-storage/src/transaction.rs`):
  /// crossing the vertical axis updates `date`, crossing the horizontal axis
  /// updates `priority` and clears `pinned` when moving to lower priority.
  private func projected(_ base: [[Todo]], target: Int, ids: [UUID], committed: Bool) -> [[Todo]] {
    var rows = base
    guard rows.indices.contains(target) else { return rows }
    let moving = Set(ids)
    var additions = [UUID: Todo]()
    for source in rows.indices where source != target {
      for var row in rows[source] where moving.contains(row.id) {
        if source % 2 != target % 2 {
          row.date = target.isMultiple(of: 2) ? .now : nil
        }
        if (source < 2) != (target < 2) {
          row.priority = target < 2 ? 2 : 1
          if target >= 2 { row.pinned = false }
        }
        additions[row.id] = row
      }
      if committed { rows[source].removeAll { moving.contains($0.id) } }
    }
    let orderedAdditions = ids.compactMap { additions[$0] }
    let insertAt = predictedInsertionIndex(for: ids, into: rows[target])
    rows[target].insert(contentsOf: orderedAdditions, at: min(insertAt, rows[target].count))
    return rows
  }
  private func dragRows(_ task: Todo) -> [Todo] {
    guard w.selecting, w.selection.contains(task.id) else { return [task] }
    return normalizeTaskSelection(w.visible.filter { w.selection.contains($0.id) }, all: w.tasksByID)
  }
  /// Destination eligibility: every dragged task must currently live in a
  /// different visible quadrant. A multiselection is accepted or rejected as
  /// a unit; incompatible members are never silently filtered out.
  func canMove(_ ids: [UUID], to i: Int) -> Bool {
    guard !ids.isEmpty, headings.indices.contains(i), w.plan.matrix.indices.contains(i) else {
      return false
    }
    let visible = Set(w.visible.map(\.id))
    var eligible = Set<UUID>()
    for (index, bucket) in w.plan.matrix.enumerated() where index != i {
      for id in bucket where visible.contains(id) { eligible.insert(id) }
    }
    return ids.allSatisfy { eligible.contains($0) }
  }

  @discardableResult
  func move(_ tasks: [Todo], to i: Int) -> Bool {
    guard headings.indices.contains(i), w.plan.matrix.indices.contains(i) else { return false }
    let moving = tasks
    guard canMove(moving.map(\.id), to: i),
      let end = Calendar.current.dateInterval(of: .day, for: .now)?.end
    else { return false }
    var spec = TaskMoveSpec()
    spec.matrix = .init(quadrant: i, dayEnd: end)
    guard w.commitTaskDrop(moving, spec: spec, toastDestination: headings[i],
      finish: { [weak self] _ in self?.pendingMatrix = nil }) else { return false }
    pendingMatrix = (i, moving.map(\.id))
    return true
  }

  private final class MatrixRow: NSView, HoverTarget {
    override var isFlipped: Bool { true }
    private var hovered = false
    private let tipID = UUID()
    var taskTitle = ""
    weak var label: MatrixLabel?
    weak var toggle: BoardButton?
    weak var actionButton: BoardButton?

    override func viewWillMove(toWindow next: NSWindow?) {
      if let window, window !== next {
        WindowPointerRouter.detach(self, from: window)
        haruInvalidateTooltip(id: tipID)
      }
      super.viewWillMove(toWindow: next)
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let window {
        wantsLayer = true
        WindowPointerRouter.attach(self, to: window)
      }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsDisplay = true
    }

    func movePointer(to point: CGPoint) {
      if !hovered {
        hovered = true
        needsDisplay = true
      }
      let local = convert(point, from: nil)
      var rect = CGRect.zero
      var title = ""
      if let toggle, toggle.frame.contains(local) {
        rect = toggle.frame
        title = "Complete " + taskTitle
      } else if let actionButton, actionButton.frame.contains(local) {
        rect = actionButton.frame
        title = "Move or edit " + taskTitle
      } else if let label, label.frame.contains(local) {
        rect = label.frame
        title = taskTitle
      }
      guard !title.isEmpty else {
        haruExitTooltip(id: tipID)
        return
      }
      _ = haruRequestTooltip(id: tipID, content: HaruTooltipContent(title: title), in: rect)
    }

    func clearHover() {
      haruExitTooltip(id: tipID)
      guard hovered else { return }
      hovered = false
      needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
      layer?.cornerRadius = 7
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = hovered
          ? NSColor.labelColor.withAlphaComponent(0.045).cgColor
          : NSColor.clear.cgColor
      }
    }
  }

  private final class MatrixLabel: NSView {
    override var isFlipped: Bool { true }
    var lines = [(NSAttributedString, CGRect)]()
    var dragEntry: MacDragController.Entry?
    weak var dragHost: NSView?
    override func viewWillMove(toWindow next: NSWindow?) {
      if window != nil && window !== next {
        MacDragController.shared.unregister(for: self)
        if let dragHost { MacDragController.shared.unregister(for: dragHost) }
      }
      super.viewWillMove(toWindow: next)
    }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if window != nil, let dragEntry {
        MacDragController.shared.register(dragEntry, for: self)
        // The row is the real presentation and pickup geometry. Registering
        // the same entry keeps drags starting from any row surface.
        if let dragHost { MacDragController.shared.register(dragEntry, for: dragHost) }
      }
    }
    var action: () -> Void = {}
    var menuAction: () -> Void = {}
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override func keyDown(with event: NSEvent) {
      if event.keyCode == 36 || event.keyCode == 49 { action() }
      else { super.keyDown(with: event) }
    }
    private var pressed = false
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateTaskBacking { draw(bounds) } }
    override func draw(_ dirtyRect: NSRect) {
      for (text, area) in lines { text.draw(with: area, options: .usesLineFragmentOrigin) }
    }
    override func accessibilityPerformPress() -> Bool { action(); return true }
    override func accessibilityPerformShowMenu() -> Bool { menuAction(); return true }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseDragged(with event: NSEvent) { pressed = false }
    override func mouseUp(with event: NSEvent) {
      if pressed && bounds.contains(convert(event.locationInWindow, from: nil)) { action() }
      pressed = false
    }
    override func rightMouseDown(with event: NSEvent) { menuAction() }
  }

  // Prefix sums of deviations from the estimate. Scroll thumb jumps and
  // height corrections both take logarithmic time regardless of past visits.
  private struct RowHeights {
    let estimate: CGFloat
    private var changes: [CGFloat]
    private var measured: [Int: CGFloat] = [:]
    private(set) var total: CGFloat
    init(_ count: Int, estimate: CGFloat) {
      self.estimate = estimate
      changes = Array(repeating: 0, count: count + 1)
      total = CGFloat(count) * estimate
    }
    mutating func measure(_ row: Int, _ height: CGFloat) {
      let delta = height - (measured[row] ?? estimate)
      guard delta != 0 else { return }
      measured[row] = height
      total += delta
      var i = row + 1
      while i < changes.count {
        changes[i] += delta
        i += i & -i
      }
    }
    func locate(_ y: CGFloat) -> (Int, CGFloat) {
      guard y > 0 else { return (0, 0) }
      var bit = 1 << (Int.bitWidth - 1 - changes.count.leadingZeroBitCount)
      var row = 0
      var offset: CGFloat = 0
      while bit > 0 {
        let next = row + bit
        if next < changes.count {
          let bottom = offset + CGFloat(bit) * estimate + changes[next]
          if bottom <= y { row = next; offset = bottom }
        }
        bit >>= 1
      }
      return (row, offset)
    }
  }

  private final class Quadrant: NSView {
    override var isFlipped: Bool { true }
    weak var owner: PriorityMatrix?
    var index = 0
    var start: CGFloat = 0
    var tasks = [Todo]()
    var insertionIndex: Int?
    var heights = RowHeights(0, estimate: 0)
    var mountedByID = [UUID: NSView]()
    var mountedTasks = [UUID: Todo]()
    var suppressedViews = [UUID: NSView]()
    var heightCache = [UUID: CGFloat]()
    weak var placeholder: BoardGap?
    weak var countField: NSTextField?
    weak var emptyField: NSTextField?
    private var frozenScreenRect: NSRect?
    private var settledResult: Bool?
    override init(frame: CGRect) {
      super.init(frame: frame)
      wantsLayer = true
      registerForDraggedTypes([.string, .URL, .init("public.plain-text"), .init("public.text")])
    }
    required init?(coder: NSCoder) { fatalError() }
    // A quadrant can span hundreds of thousands of points. A filled
    // layer carries only geometry, never a document-sized bitmap.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
      let active = owner?.hover == index && owner?.drag.activeTaskIDs.isEmpty == true
      layer?.cornerRadius = 12
      layer?.backgroundColor = boardColor(HaruColors.surfaceSidebar).cgColor
      layer?.borderColor = (active ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.07)).cgColor
      layer?.borderWidth = active ? 2 : 0.75
    }
    private var target: DropProposal { .containerHighlight(targetID: "matrix-\(index)") }

    private func clearTarget() {
      guard let owner else { return }
      if let scope = owner.dragScope {
        owner.drag.clearProposalIfMatching(from: scope) { $0 == self.target }
      }
      if owner.hover == index { owner.hover = nil }
    }

    /// Validate before highlighting. A forbidden quadrant must never read as
    /// an accepted destination while the pointer is over it.
    private func draggedIDs(_ sender: NSDraggingInfo) -> [UUID] {
      guard let owner else { return [] }
      if owner.drag.isDragging && !owner.drag.activeTaskIDs.isEmpty {
        return owner.drag.activeTaskIDs
      }
      return owner.w.droppedTasks(from: taskDropValues(sender)).map(\.id)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard let owner, let scope = owner.dragScope else {
        clearTarget()
        return []
      }
      owner.dragAutoscroll(for: sender.draggingLocation)
      guard owner.canMove(draggedIDs(sender), to: index) else {
        clearTarget()
        return []
      }
      owner.drag.updateProposal(target, from: scope)
      owner.hover = index
      return .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
      frozenScreenRect = nil
      clearTarget()
    }

    func placeholderScreenRect() -> NSRect? {
      guard let window, let owner else { return nil }
      if let placeholder, placeholder.superview === self, !placeholder.frame.isEmpty {
        return window.convertToScreen(convert(placeholder.frame, to: nil))
      }
      let inset: CGFloat = 6
      let width = max(1, bounds.width - owner.pad * 2 + inset * 2)
      let height = owner.drag.draggedItemHeight ?? (owner.compact ? 36 : 52)
      let y = start + max(0, heights.total - height)
      let fallback = CGRect(x: owner.pad - inset, y: y, width: width, height: height)
      return window.convertToScreen(convert(fallback, to: nil))
    }

    private func destinationScreenRect(for ids: [UUID]) -> NSRect? {
      if let rect = placeholderScreenRect() { return rect }
      guard let window, let firstID = ids.first, let view = mountedByID[firstID] else { return nil }
      return window.convertToScreen(convert(view.frame, to: nil))
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard let owner else { return false }
      let ids = draggedIDs(sender)
      guard owner.canMove(ids, to: index) else {
        frozenScreenRect = nil
        clearTarget()
        return false
      }
      if owner.hover != index { owner.hover = index }
      frozenScreenRect = destinationScreenRect(for: ids)
      let local = owner.drag.localPayload != nil
      if local, frozenScreenRect != nil {
        sender.animatesToDestination = true
        owner.drag.beginSettlement()
      }
      return true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard let owner else { return false }
      let values = taskDropValues(sender)
      guard !values.isEmpty else {
        frozenScreenRect = nil
        clearTarget()
        return false
      }
      let local = owner.drag.localPayload != nil
      if local, sender.animatesToDestination, let rect = frozenScreenRect {
        settleDraggingItems(sender, toScreen: rect)
      }
      frozenScreenRect = nil
      let result = owner.move(owner.w.droppedTasks(from: values), to: index)
      if owner.hover == index { owner.hover = nil }
      settledResult = local ? result : nil
      if !local {
        owner.drag.endDrag(committed: result)
      }
      return result
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
      guard let result = settledResult, let owner else { return }
      settledResult = nil
      if owner.drag.localPayload != nil {
        owner.drag.endDrag(committed: result)
      }
    }
  }
}
