import AppKit
import Combine

/// Keep only the controls intersecting the viewport. Measured heights survive
/// scrolling, while unvisited rows contribute an estimate to the scroll range.
final class PriorityMatrix: NSScrollView {
  private let w: TaskList
  private let open: (Todo) -> Void
  private let document = BoardFlipped()
  private var quadrants = [Quadrant]()
  private var revision: UInt64?
  private var catalog: UUID?
  private var style: BoardStyle?
  private var size = CGSize.zero
  private var panel: BoardPanel?
  private var pendingMatrix: (target: Int, ids: [UUID])? { didSet { reload() } }
  private var hover: Int? {
    didSet {
      guard oldValue != hover else { return }
      // Update only the affected quadrants incrementally without discarding
      // mounted views or resetting measured heights during routine dragging.
      updateProjection(changed: Set([oldValue, hover].compactMap { $0 }))
    }
  }
  private var drag: DragSessionCoordinator { .shared }
  private var dragScope: DropPresentationID? {
    guard let window else { return nil }
    return DropPresentationID(windowID: window.windowNumber,
      paneID: ObjectIdentifier(w), surface: "matrix")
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
    NotificationCenter.default.addObserver(self, selector: #selector(tileRows),
      name: NSView.boundsDidChangeNotification, object: contentView)
    dragSubscription = DragSessionCoordinator.shared.$stateRevision.sink { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshDragVisibility() }
    }
  }
  required init?(coder: NSCoder) { fatalError() }

  private var projectedTarget: Int? { pendingMatrix?.target ?? hover }

  /// The native drag source stays mounted for the whole session. Source rows
  /// are hidden rather than removed, so the destination projection is the only
  /// visible copy and surrounding rows never reflow under the pointer.
  private func refreshDragVisibility() {
    let suppressed = drag.suppressedSourceTaskIDs(in: dragScope)
    let target = projectedTarget
    for group in quadrants {
      for (row, view) in group.mounted {
        guard group.tasks.indices.contains(row) else {
          if view.alphaValue != 1 { view.alphaValue = 1 }
          continue
        }
        let hide = !suppressed.isEmpty && group.index != target && suppressed.contains(group.tasks[row].id)
        let alpha: CGFloat = hide ? 0 : 1
        if view.alphaValue != alpha { view.alphaValue = alpha }
      }
    }
  }

  /// Incrementally updates `tasks`, count badge, empty placeholder and mounted
  /// row indices for `changed` quadrants during dragging without destroying
  /// quadrant subviews or discarding measured row heights.
  private func updateProjection(changed: Set<Int>) {
    guard style != nil, bounds.width > 0 else { return }
    let base = w.matrixRows()
    var rows = pendingMatrix.map { projected(base, target: $0.target, ids: $0.ids, committed: true) } ?? base
    if let hover, pendingMatrix == nil {
      rows[hover] = projected(base, target: hover, ids: drag.activeTaskIDs, committed: false)[hover]
    }
    let estimate: CGFloat = compact ? 44 : 75
    for i in changed where quadrants.indices.contains(i) {
      let group = quadrants[i]
      let oldTasks = group.tasks
      let oldMounted = group.mounted
      var mountedByID = [UUID: NSView]()
      var heightByID = [UUID: CGFloat]()
      for (rowIndex, task) in oldTasks.enumerated() {
        if let view = oldMounted[rowIndex] {
          mountedByID[task.id] = view
          heightByID[task.id] = view.frame.height + 8
        }
      }
      let nextTasks = rows.indices.contains(i) ? rows[i] : []
      group.tasks = nextTasks
      group.heights = RowHeights(nextTasks.count, estimate: estimate)
      var nextMounted = [Int: NSView]()
      var keptIDs = Set<UUID>()
      for (rowIndex, task) in nextTasks.enumerated() {
        if let view = mountedByID[task.id] {
          nextMounted[rowIndex] = view
          keptIDs.insert(task.id)
          if let h = heightByID[task.id] {
            group.heights.measure(rowIndex, h)
          }
        }
      }
      for (id, view) in mountedByID where !keptIDs.contains(id) {
        view.removeFromSuperview()
      }
      group.mounted = nextMounted
      group.countField?.stringValue = nextTasks.count.formatted()
      group.countField?.sizeToFit()
      group.emptyField?.isHidden = !nextTasks.isEmpty
      group.needsDisplay = true
    }
    tileRows()
  }

  func update(_ next: BoardStyle) {
    guard revision != w.rowsRevision || catalog != w.catalogRevision || style != next || size != bounds.size else { return }
    revision = w.rowsRevision
    catalog = w.catalogRevision
    style = next
    size = bounds.size
    reload()
  }

  private func reload(changed: Set<Int>? = nil) {
    guard let style, bounds.width > 0 else { return }
    let width = bounds.width - style.inspectorInset
    columns = width < 310 ? 1 : 2
    compact = columns == 2 && width < 520
    let base = w.matrixRows()
    var rows = pendingMatrix.map { projected(base, target: $0.target, ids: $0.ids, committed: true) } ?? base
    if let hover, pendingMatrix == nil {
      rows[hover] = projected(base, target: hover, ids: drag.activeTaskIDs, committed: false)[hover]
    }
    let cellWidth = max(1, (width - 4 - 8 * CGFloat(columns - 1)) / CGFloat(columns))
    for (i, group) in quadrants.enumerated() {
      if let changed, !changed.contains(i) { continue }
      group.subviews = []
      group.mounted.removeAll()
      group.tasks = rows.indices.contains(i) ? rows[i] : []
      group.heights = RowHeights(group.tasks.count, estimate: compact ? 44 : 75)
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
    tileRows()
  }

  @objc private func tileRows() {
    guard !busy, style != nil else { return }
    busy = true
    defer { busy = false }
    let visible = contentView.bounds.insetBy(dx: 0, dy: -32)
    var y: CGFloat = 2
    var bottom = y
    for (index, group) in quadrants.enumerated() {
      let width = group.frame.width
      let n = group.tasks.count
      let origin = y + group.start
      let (first, offset) = group.heights.locate(visible.minY - origin)
      var cursor = origin + offset
      var end = first
      let inset: CGFloat = 6
      let suppressed = drag.suppressedSourceTaskIDs(in: dragScope)
      let target = projectedTarget
      while cursor < visible.maxY && end < n {
        let view = group.mounted[end] ?? makeRow(group.tasks[end], index, width: width - pad * 2 + inset * 2, inset: inset)
        if view.superview == nil { group.addSubview(view); group.mounted[end] = view }
        view.frame.origin = CGPoint(x: pad - inset, y: cursor - y)
        let hide = !suppressed.isEmpty && group.index != target && suppressed.contains(group.tasks[end].id)
        let alpha: CGFloat = hide ? 0 : 1
        if view.alphaValue != alpha { view.alphaValue = alpha }
        let stride = view.frame.height + 8
        group.heights.measure(end, stride)
        cursor += stride
        end += 1
      }
      for (row, view) in group.mounted where !(first..<end).contains(row) {
        view.removeFromSuperview()
        group.mounted[row] = nil
      }
      let total = group.heights.total
      let height = max(compact ? 130 : 156, group.start + (n == 0 ? 44 : total - 8) + pad)
      let column = index % columns
      let x = style?.rtl == true ? columns - 1 - column : column
      group.frame = CGRect(x: 2 + CGFloat(x) * (width + 8), y: y, width: width, height: height)
      bottom = max(bottom, group.frame.maxY)
      if column == columns - 1 { y = bottom + 12 }
    }
    document.frame.size = CGSize(width: contentSize.width, height: max(bottom + 2, contentSize.height))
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
    let toggle = BoardButton("", symbol: "circle") { [weak w] in w?.toggle(task) }
    toggle.image = toggle.image?.withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
    toggle.contentTintColor = boardColor(HaruColors.secondaryTone(opacity: 0.65))
    toggle.frame = CGRect(x: inset - 2, y: round(firstLineMidY - 11), width: 22, height: 22)
    toggle.setAccessibilityLabel("Complete " + task.name)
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
  private func projected(_ base: [[Todo]], target: Int, ids: [UUID], committed: Bool) -> [[Todo]] {
    var rows = base
    guard rows.indices.contains(target) else { return rows }
    let moving = Set(ids)
    var additions = [UUID: Todo]()
    for source in rows.indices where source != target {
      for var row in rows[source] where moving.contains(row.id) {
        if source % 2 != target % 2 { row.date = target.isMultiple(of: 2) ? .now : nil }
        additions[row.id] = row
      }
      if committed { rows[source].removeAll { moving.contains($0.id) } }
    }
    rows[target].append(contentsOf: ids.compactMap { additions[$0] })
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
    var heights = RowHeights(0, estimate: 0)
    var mounted = [Int: NSView]()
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
      guard let owner, let scope = owner.dragScope,
        owner.canMove(draggedIDs(sender), to: index) else {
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

    private func destinationScreenRect(for ids: [UUID]) -> NSRect? {
      guard let window, let owner else { return nil }
      if let firstID = ids.first,
        let rowIndex = tasks.lastIndex(where: { $0.id == firstID }),
        let view = mounted[rowIndex] {
        return window.convertToScreen(convert(view.frame, to: nil))
      }
      let inset: CGFloat = 6
      let width = max(1, bounds.width - owner.pad * 2 + inset * 2)
      let height = owner.drag.draggedItemHeight ?? (owner.compact ? 36 : 52)
      let y = start + max(0, heights.total - height)
      let fallback = CGRect(x: owner.pad - inset, y: y, width: width, height: height)
      return window.convertToScreen(convert(fallback, to: nil))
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
