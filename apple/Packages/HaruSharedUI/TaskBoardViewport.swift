#if os(macOS) && TASKS
import AppKit

private final class BoardDocument: NSView {
  override var isFlipped: Bool { true }
}

@MainActor struct BoardStrip {
  let ids: [String]
  let hasHidden: Bool
  let width: CGFloat
  let trailing: CGFloat
  let selection: String?
  let save: (String) -> Void
  let heading: (Int) -> BoardHeading?
  let hidden: () -> BoardHidden?

  final class Strip: NSScrollView {
    private let canvas = BoardDocument()
    private var hosts = [String?: NSView]()
    private var positions = [String: BoardRows.Position]()
    private var model: BoardStrip?
    private var environment = BoardStyle()
    private var last: String?
    private var busy = false

    func resetPosition() {
      last = nil
      positions.removeAll()
      contentView.scroll(to: .zero)
    }

    func endEditingSession() {
      for host in hosts.values { (host as? BoardHeading.Column)?.endEditingSession() }
    }

    func update(_ value: BoardStrip, environment: BoardStyle) {
      if model == nil {
        drawsBackground = false
        hasHorizontalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        horizontalScrollElasticity = .automatic
        verticalScrollElasticity = .none
        documentView = canvas
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
          name: NSView.boundsDidChangeNotification, object: contentView)
      }
      model = value
      self.environment = environment
      tileColumns(refresh: true)
    }

    override func layout() {
      super.layout()
      tileColumns(refresh: false)
    }

    @objc private func scrolled() {
      guard !busy, let model, contentSize.width > 0, !model.ids.isEmpty else { return }
      tileColumns(refresh: false)
      let offset = environment.rtl ? canvas.frame.width - contentView.bounds.maxX : contentView.bounds.minX
      let index = min(model.ids.count - 1, max(0, Int((offset + 1) / (model.width + 12))))
      let id = model.ids[index]
      if last != id {
        last = id
        DispatchQueue.main.async { [weak self] in
          guard let self, self.last == id, let model = self.model else { return }
          model.save(id)
        }
      }
    }

    private func tileColumns(refresh: Bool) {
      guard !busy, let model, contentSize.width > 0, contentSize.height > 0 else { return }
      busy = true
      defer { busy = false }
      let pitch = model.width + 12
      let count = model.ids.count + (model.hasHidden ? 1 : 0)
      let size = CGSize(width: max(contentSize.width, pitch * CGFloat(count) - 12 + model.trailing),
        height: contentSize.height)
      if canvas.frame.size != size { canvas.setFrameSize(size) }
      if let id = model.selection ?? (environment.rtl ? model.ids.first : nil), (refresh || last == nil), last != id,
        let i = model.ids.firstIndex(of: id) {
        last = id
        let offset = min(CGFloat(i) * pitch, size.width - contentSize.width)
        contentView.scroll(to: CGPoint(x: environment.rtl ? size.width - contentSize.width - offset : offset, y: 0))
        reflectScrolledClipView(contentView)
      }
      var visible = contentView.bounds
      if environment.rtl { visible.origin.x = size.width - visible.maxX }
      let lower = max(0, Int(floor(visible.minX / pitch)))
      let upper = min(count, Int(ceil(visible.maxX / pitch)))
      var keep = Set<String?>()
      for i in lower..<max(lower, upper) {
        let key = i < model.ids.count ? model.ids[i] : nil
        keep.insert(key)
        let frame = CGRect(x: environment.rtl ? size.width - model.width - CGFloat(i) * pitch : CGFloat(i) * pitch, y: 0, width: model.width, height: size.height)
        if !refresh, let host = hosts[key] {
          if host.frame != frame { host.frame = frame }
          continue
        }
        let previous = hosts[key]
        let view: NSView
        if let heading = model.heading(i) {
          let column = previous as? BoardHeading.Column ?? BoardHeading.Column()
          if column.frame != frame { column.frame = frame }
          column.configure(heading, environment)
          view = column
        } else {
          guard let data = model.hidden() else { continue }
          let drawer = previous as? BoardHidden.Drawer ?? BoardHidden.Drawer()
          drawer.frame = frame
          drawer.configure(data)
          view = drawer
        }
        if view !== previous {
          if let key, let previous, let stack = rows(in: previous) { positions[key] = stack.position }
          previous?.removeFromSuperview()
          hosts[key] = view
          canvas.addSubview(view)
          view.layoutSubtreeIfNeeded()
          if let key, let position = positions[key] { rows(in: view)?.restore(position) }
        }
      }
      for (key, host) in hosts where !keep.contains(key) {
        if let key, let rows = rows(in: host) { positions[key] = rows.position }
        host.removeFromSuperview()
        hosts.removeValue(forKey: key)
      }
    }

    private func rows(in view: NSView) -> BoardRows.Stack? {
      if let stack = view as? BoardRows.Stack { return stack }
      for child in view.subviews {
        if let stack = rows(in: child) { return stack }
      }
      return nil
    }
  }
}

@MainActor struct BoardRows {
  let w: TaskList
  let columnID: String
  let rows: [BoardSlot]
  let stage: Stage?
  let properties: Set<TaskPropertyKey>
  let destination: TaskDropDestination?
  let labels: [UUID: String]
  let open: (Todo) -> Void
  let actions: (Todo) -> [BoardAction]
  let hover: (TaskDropDestination?) -> Void
  let canDrop: ([String], TaskDropDestination) -> Bool
  let drop: ([String], TaskDropDestination) -> Bool

  // Keep only lightweight state when a column leaves the horizontal viewport.
  struct Position {
    let id: UUID?
    let offset: CGFloat
    let expanded: Set<UUID>
  }

  // Heights are estimates only for rows that have never been seen. The
  // visible run is always laid out from measured sizes in this same pass.
  final class Stack: NSScrollView {
    private let canvas = BoardDocument()
    private var model: BoardRows?
    private var environment = BoardStyle()
    private var tiles = [UUID: Tile]()
    private var expanded = Set<UUID>()
    private var starts = [CGFloat]()
    private var estimate: CGFloat = 120
    private var width: CGFloat = 0
    private var busy = false
    private var invalid = true
    private var placeholder: BoardGap?
    private var fallbackPlaceholderHeight: CGFloat = 64
    private var frozenDestination: TaskDropDestination?
    private var settledResult: Bool?
    private var placeholderHeights = [String: CGFloat]()

    func update(_ value: BoardRows, environment: BoardStyle) {
      if model == nil {
        drawsBackground = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .automatic
        documentView = canvas
        contentView.postsBoundsChangedNotifications = true
        registerForDraggedTypes([.string, .URL, .init("public.text"), .init("public.plain-text")])
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
          name: NSView.boundsDidChangeNotification, object: contentView)
      }
      let reflowOnly = model.map { previous in
        previous.columnID == value.columnID
          && previous.w === value.w
          && previous.w.rowsRevision == value.w.rowsRevision
          && previous.stage?.id == value.stage?.id
          && previous.properties == value.properties
          && previous.labels == value.labels
          && previous.rows.map(\.id) == value.rows.map(\.id)
      } ?? false
      model = value
      self.environment = environment
      if !reflowOnly { invalid = true }
      render()
    }

    override func layout() {
      super.layout()
      render()
    }

    override func scrollWheel(with event: NSEvent) {
      if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY), let outer = superview?.enclosingScrollView {
        outer.scrollWheel(with: event)
      } else {
        super.scrollWheel(with: event)
      }
    }

    func endEditingSession() {
      for tile in tiles.values { tile.closePanel() }
    }

    var position: Position {
      let y = contentView.bounds.minY
      let i = firstIndex(at: max(0, y))
      guard let model, model.rows.indices.contains(i), starts.indices.contains(i) else {
        return Position(id: nil, offset: y, expanded: expanded)
      }
      return Position(id: model.rows[i].id, offset: y - starts[i], expanded: expanded)
    }

    func restore(_ position: Position) {
      expanded = position.expanded
      invalid = true
      render()
      var y = position.offset
      if let id = position.id, let i = model?.rows.firstIndex(where: { $0.id == id }), starts.indices.contains(i) {
        y += starts[i]
      }
      contentView.scroll(to: CGPoint(x: 0, y: min(max(0, y), max(0, canvas.frame.height - contentSize.height))))
      reflectScrolledClipView(contentView)
      render()
    }

    @objc private func scrolled() { render() }

    private func toggle(_ id: UUID) {
      if !expanded.insert(id).inserted { expanded.remove(id) }
      invalid = true
      render()
    }

    private func firstIndex(at y: CGFloat) -> Int {
      var lo = 0, hi = starts.count - 1
      while lo + 1 < hi {
        let mid = (lo + hi) / 2
        if starts[mid] <= y { lo = mid } else { hi = mid }
      }
      return lo
    }

    private var activeIDs: Set<UUID> {
      DragSessionCoordinator.shared.suppressedSourceTaskIDs(in: presentationScope)
    }

    private func logicalRows(for model: BoardRows) -> [BoardSlot] {
      let active = activeIDs
      return model.rows.filter { !active.contains($0.id) }
    }

    private func insertionIndex(for destination: TaskDropDestination, in rows: [BoardSlot]) -> Int {
      if let before = destination.beforeID, let index = rows.firstIndex(where: { $0.id == before }) {
        return index
      }
      if let after = destination.afterID, let index = rows.firstIndex(where: { $0.id == after }) {
        return index + 1
      }
      return rows.count
    }

    private func placeholderHeight(for model: BoardRows, rows: [BoardSlot]) -> CGFloat {
      let drag = DragSessionCoordinator.shared
      if let id = drag.activeTaskIDs.first, let tile = tiles[id], tile.height > 20 {
        return tile.height
      }
      if drag.dragSourceKind == .boardCard, let height = drag.draggedItemHeight, height > 20 {
        return height
      }
      if let id = drag.activeTaskIDs.first, let row = model.w.item(id) {
        return measuredCardHeight(row, model: model)
      }
      return max(24, drag.draggedItemHeight ?? fallbackPlaceholderHeight)
    }

    private func measuredCardHeight(_ row: Todo, model: BoardRows) -> CGFloat {
      let key = row.id.uuidString + "|" + String(Int((width * 2).rounded()))
        + "|" + (model.stage?.id ?? "") + "|" + String(model.properties.count)
        + "|" + String(model.w.rowsRevision)
      if let cached = placeholderHeights[key] { return cached }
      var task = row
      if let stage = model.stage { task.status = stage.id }
      let source = BoardFields(w: model.w, row: task, properties: model.properties, columnStage: model.stage)
      let chips = task.trashed ? [] : source.chips(showEmpty: false)
      let card = BoardFace(row: task, slot: task, showMenu: { _ in }, chips: chips, created: nil,
        expandable: false, expanded: false, editing: nil, toggle: {}, open: {}, expand: {}, edit: { _, _ in })
      let face = BoardFace.Face()
      face.configure(card, environment: environment, fields: source)
      let height = ceil(face.measure(width).height) + (model.labels[task.id] == nil ? 0 : 22)
      if placeholderHeights.count >= 32 { placeholderHeights.removeAll(keepingCapacity: true) }
      placeholderHeights[key] = height
      return height
    }

    private func render() {
      guard !busy, let model, contentSize.width > 0, contentSize.height > 0 else { return }
      busy = true
      defer { busy = false }
      let active = activeIDs
      let rows = model.rows.filter { !active.contains($0.id) }
      let insertion = model.destination.map { insertionIndex(for: $0, in: rows) }
      let count = rows.count + (insertion == nil ? 0 : 1)
      let visible = contentView.bounds
      let widthChanged = width != contentSize.width
      let reset = widthChanged || starts.count != count + 1
      if reset {
        width = contentSize.width
        if widthChanged { invalid = true }
        starts = (0...count).map { CGFloat($0) * estimate }
      }
      let first = firstIndex(at: max(0, visible.minY))
      var i = first
      var keep = Set<UUID>()
      var y = starts[i]
      while i < count && y < visible.maxY {
        if let insertion, i == insertion {
          let marker = placeholder ?? BoardGap()
          if placeholder == nil {
            marker.wantsLayer = true
            marker.alphaValue = 0
            canvas.addSubview(marker)
            placeholder = marker
          }
          let height = placeholderHeight(for: model, rows: rows)
          let frame = CGRect(x: 0, y: y, width: width, height: height)
          marker.moveWithSpring(to: frame, reduceMotion: environment.accessibilityReduceMotion)
          marker.needsDisplay = true
          marker.animateDragAppearance(reduceMotion: environment.accessibilityReduceMotion)
          starts[i] = y
          y += height + 9
          i += 1
          continue
        }
        let rowIndex = insertion.map { i > $0 ? i - 1 : i } ?? i
        let item = rows[rowIndex].task
        let id = item.id
        let tile = tiles[id] ?? Tile()
        keep.insert(id)
        if tiles[id] == nil || invalid {
          tile.configure(model, row: item, width: width, environment: environment,
            expanded: expanded.contains(id), expand: { [weak self] in self?.toggle(id) })
          if tiles[id] == nil {
            tiles[id] = tile
            canvas.addSubview(tile)
          }
        }
        tile.alphaValue = 1
        let frame = CGRect(x: 0, y: y, width: width, height: tile.height)
        tile.moveWithSpring(to: frame, reduceMotion: environment.accessibilityReduceMotion)
        starts[i] = y
        y += tile.height + 9
        i += 1
      }
      if reset && first == 0 && i > 0 {
        estimate = y / CGFloat(i)
        for j in i...count { starts[j] = y + CGFloat(j - i) * estimate }
      } else if starts[i] != y {
        let delta = y - starts[i]
        for j in i...count { starts[j] += delta }
      }
      invalid = false
      if insertion == nil, let marker = placeholder {
        marker.removeFromSuperview()
        placeholder = nil
      }
      for (id, tile) in tiles where !keep.contains(id) {
        // The native drag source must stay mounted for the session's lifetime.
        if active.contains(id) {
          tile.alphaValue = 0
          continue
        }
        tile.removeFromSuperview()
        tiles.removeValue(forKey: id)
      }
      let size = CGSize(width: width, height: max(contentSize.height, starts[count] - 9))
      if canvas.frame.size != size {
        canvas.setFrameSize(size)
        // AppKit can clamp the clip origin after a resize or deletion.
        if visible.origin != contentView.bounds.origin { needsLayout = true }
      }
    }

    private var presentationScope: DropPresentationID? {
      guard let model, let window else { return nil }
      return DropPresentationID(windowID: window.windowNumber,
        paneID: ObjectIdentifier(model.w), surface: "board")
    }

    private var currentDestination: TaskDropDestination? {
      guard let model, let scope = presentationScope,
        case .taskDestination(let destination) = DragSessionCoordinator.shared.proposal(for: scope),
        destination.containerID == model.columnID else { return nil }
      return destination
    }

    private func resolveDestination(at y: CGFloat, rows: [BoardSlot]) -> TaskDropDestination? {
      guard let model else { return nil }
      if rows.isEmpty {
        return TaskDropDestination(containerID: model.columnID, parentID: nil,
          beforeID: nil, afterID: nil, depth: 0)
      }
      var samples = [(index: Int, midY: CGFloat)]()
      samples.reserveCapacity(rows.count)
      for (index, slot) in rows.enumerated() {
        if let frame = tiles[slot.id]?.frame, frame.height > 0 {
          samples.append((index, frame.midY))
        }
      }
      guard !samples.isEmpty else { return currentDestination }
      var raw = samples.last!.index + 1
      for sample in samples where y < sample.midY {
        raw = sample.index
        break
      }
      if let current = currentDestination {
        let currentIndex = insertionIndex(for: current, in: rows)
        if currentIndex != raw {
          let margin = DragDropTuning.insertionHysteresis
          if raw > currentIndex {
            if currentIndex < rows.count, let mid = tiles[rows[currentIndex].id]?.frame.midY,
              y < mid + margin {
              raw = currentIndex
            }
          } else if currentIndex > 0, let mid = tiles[rows[currentIndex - 1].id]?.frame.midY,
            y > mid - margin {
            raw = currentIndex
          }
        }
      }
      return TaskDropDestination(
        containerID: model.columnID,
        parentID: nil,
        beforeID: raw < rows.count ? rows[raw].id : nil,
        afterID: raw > 0 ? rows[raw - 1].id : nil,
        depth: 0
      )
    }

    private func updateDestination(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard let model else { return [] }
      let drag = DragSessionCoordinator.shared
      let values = boardDropValues(sender)
      guard !values.isEmpty else {
        if currentDestination != nil { model.hover(nil) }
        return []
      }
      let rows = logicalRows(for: model)
      let point = canvas.convert(sender.draggingLocation, from: nil)
      guard let destination = resolveDestination(at: point.y, rows: rows),
        model.canDrop(values, destination) else {
        // A forbidden destination must never look accepted during hover.
        if currentDestination != nil { model.hover(nil) }
        return []
      }
      if destination != currentDestination {
        model.hover(destination)
      }
      return drag.localPayload == nil ? .copy : .move
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard window?.interaction.permits(.receiveDrop, self) == true else { draggingExited(sender); return [] }
      dragAutoscroll(for: sender.draggingLocation)
      return updateDestination(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard window?.interaction.permits(.receiveDrop, self) == true else { draggingExited(sender); return [] }
      dragAutoscroll(for: sender.draggingLocation)
      return updateDestination(sender)
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
      frozenDestination = nil
      if let sender, let parent = superview {
        let point = parent.convert(sender.draggingLocation, from: nil)
        if parent.bounds.contains(point) { return }
      }
      model?.hover(nil)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard window?.interaction.permits(.receiveDrop, self) == true else { draggingExited(sender); return false }
      guard let model else { return false }
      let values = boardDropValues(sender)
      guard !values.isEmpty else {
        if currentDestination != nil { model.hover(nil) }
        return false
      }
      let rows = logicalRows(for: model)
      let point = canvas.convert(sender.draggingLocation, from: nil)
      var destination = currentDestination
      if destination == nil, let resolved = resolveDestination(at: point.y, rows: rows) {
        // Some external drags arrive without a final draggingUpdated. Install
        // the destination now so the placeholder exists before animation.
        guard model.canDrop(values, resolved) else {
          if currentDestination != nil { model.hover(nil) }
          return false
        }
        model.hover(resolved)
        destination = currentDestination ?? resolved
      }
      guard let destination, model.canDrop(values, destination) else {
        if currentDestination != nil { model.hover(nil) }
        return false
      }
      frozenDestination = destination
      let local = DragSessionCoordinator.shared.localPayload != nil
      // Freeze the placeholder at its final model frame so settlement and
      // real-card reveal agree on the exact rectangle with no jump.
      placeholder?.layer?.removeAnimation(forKey: "displace")
      sender.animatesToDestination = local && placeholder != nil
      if local && placeholder != nil {
        DragSessionCoordinator.shared.beginSettlement()
      }
      return true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard window?.interaction.permits(.receiveDrop, self) == true else { draggingExited(sender); return false }
      guard let model, let destination = frozenDestination ?? currentDestination else { return false }
      let values = boardDropValues(sender)
      guard !values.isEmpty, model.canDrop(values, destination) else {
        frozenDestination = nil
        if currentDestination != nil { model.hover(nil) }
        return false
      }
      let local = DragSessionCoordinator.shared.localPayload != nil
      if local, sender.animatesToDestination, let placeholder, let window {
        let screen = window.convertToScreen(canvas.convert(placeholder.frame, to: nil))
        settleDraggingItems(sender, toScreen: screen)
      }
      frozenDestination = nil
      let ok = model.drop(values, destination)
      settledResult = local ? ok : nil
      if !local {
        DragSessionCoordinator.shared.endDrag(committed: ok)
      }
      return ok
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
      guard let result = settledResult else { return }
      settledResult = nil
      if DragSessionCoordinator.shared.localPayload != nil {
        DragSessionCoordinator.shared.endDrag(committed: result)
      }
    }
  }

  // AppKit composites the silhouette separately from text and symbols. The
  // shadow path never requires rasterizing a card's descendants.
  private final class Tile: NSView {
    override var isFlipped: Bool { true }
    private let surface = NSView()
    private let shape = CAShapeLayer()
    private let hoverShape = CAShapeLayer()
    private var cardHovered = false
    private var face: BoardFace.Face?
    private var laneLabel: NSTextField?
    private var panel: BoardPanel?
    private var actionPanel: BoardPanel?
    private var actionGeneration = 0
    private var editKey: TaskLinePriority?
    private(set) var height: CGFloat = 0

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layerContentsRedrawPolicy = .onSetNeedsDisplay
      surface.wantsLayer = true
      surface.layer?.addSublayer(shape)
      surface.layer?.addSublayer(hoverShape)
      shape.lineWidth = 0.75
      shape.shadowOpacity = 0.04
      shape.shadowRadius = 1
      shape.shadowOffset = CGSize(width: 0, height: -1)
      addSubview(surface)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic Board tile") }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      updateCardAppearance()
    }

    private func updateCardAppearance() {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      effectiveAppearance.performAsCurrentDrawingAppearance {
        shape.fillColor = HaruColors.surfaceCard.cgColor
        shape.strokeColor = NSColor.labelColor.withAlphaComponent(cardHovered ? 0.18 : 0.08).cgColor
        hoverShape.fillColor = cardHovered ? NSColor.labelColor.withAlphaComponent(0.03).cgColor : nil
      }
      CATransaction.commit()
    }

    override func viewWillMove(toWindow next: NSWindow?) {
      if window != nil && next !== window {
        if let face { MacDragController.shared.unregister(for: face) }
        closePanel()
      }
      super.viewWillMove(toWindow: next)
    }

    func configure(_ model: BoardRows, row: Todo, width: CGFloat, environment env: BoardStyle,
      expanded: Bool, expand: @escaping () -> Void) {
      closeActionPanel()
      let lane = model.labels[row.id]
      if let lane {
        let field = laneLabel ?? NSTextField(labelWithString: "")
        field.font = .systemFont(ofSize: 10, weight: .bold)
        field.stringValue = lane
        field.frame = CGRect(x: 0, y: 0, width: width, height: 13)
        if laneLabel == nil { addSubview(field); laneLabel = field }
      } else { laneLabel?.removeFromSuperview(); laneLabel = nil }
      let top: CGFloat = lane == nil ? 0 : 22
      let view = face ?? BoardFace.Face()
      if face == nil {
        face = view
        view.onHoverChanged = { [weak self] hovered in
          guard let self, self.cardHovered != hovered else { return }
          self.cardHovered = hovered
          self.updateCardAppearance()
        }
        surface.addSubview(view)
      }
      let source = BoardFields(w: model.w, row: row, properties: model.properties, columnStage: model.stage)
      let chips = row.trashed ? [] : source.chips(showEmpty: expanded)
      let card = BoardFace(row: row, slot: row, paneID: ObjectIdentifier(model.w), showMenu: { [weak self] point in
        self?.presentContextMenu(model, row: row, at: point)
      }, chips: chips, created: model.properties.contains(.created) ? row.created : nil,
        expandable: false, expanded: false, editing: editKey,
        toggle: { model.w.toggle(row) }, open: { model.open(row) }, expand: expand, edit: { [weak self] key, rect in
          guard let self else { return }
          if self.editKey == key { self.closePanel(); return }
          let commands = BoardCommands(w: model.w, row: row)
          self.present(commands.editor(key), rect: rect, key: key)
        })
      card.register(view)
      view.configure(card, environment: env, fields: source)
      let size = view.measure(width)
      height = top + size.height
      let previous = surface.frame
      surface.frame = CGRect(origin: CGPoint(x: 0, y: top), size: size)
      surface.layer?.removeAnimation(forKey: "insert")
      view.frame = surface.bounds
      view.layoutSubtreeIfNeeded()
      // Communicate completion via checkmark and muted strikethrough title rather
      // than fading the entire card surface.
      let opacity: CGFloat = 1
      if !env.accessibilityReduceMotion, !previous.isEmpty, surface.alphaValue != opacity {
        NSAnimationContext.runAnimationGroup { context in
          context.duration = 0.09
          context.timingFunction = CAMediaTimingFunction(name: .easeOut)
          surface.animator().alphaValue = opacity
        }
      } else {
        surface.alphaValue = opacity
      }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      shape.frame = surface.bounds
      shape.path = boardPath(surface.bounds, 10)
      shape.shadowPath = shape.path
      effectiveAppearance.performAsCurrentDrawingAppearance {
        shape.fillColor = env.cardSurface.cgColor
      }
      hoverShape.frame = surface.bounds
      hoverShape.path = shape.path
      CATransaction.commit()
      updateCardAppearance()
    }

    func closePanel() {
      closeActionPanel()
      // An idle card has no editor state to clear. Repainting every card
      // here also charges layout switches between two other surfaces.
      guard panel != nil || editKey != nil else { return }
      panel?.close()
      panel = nil
      editKey = nil
      face?.setEditor(nil)
    }

    private func closeActionPanel() {
      guard actionPanel != nil else { return }
      actionGeneration &+= 1
      let panel = actionPanel
      actionPanel = nil
      panel?.close()
      editKey = nil
      face?.setEditor(nil)
    }

    private func presentContextMenu(_ model: BoardRows, row: Todo, at point: CGPoint) {
      guard let face, face.window != nil, !Privacy.shared.locked else { return }
      closePanel()
      actionGeneration &+= 1
      let generation = actionGeneration
      actionPanel = BoardPanel.presentContextMenu(model.actions(row), at: point, in: face,
        edit: { [weak self] key in
          let editor = BoardCommands(w: model.w, row: row).editor(key)
          self?.actionPanel = editor
          self?.editKey = key
          self?.face?.setEditor(key)
          return editor
        },
        onClose: { [weak self] in
          guard let self, self.actionGeneration == generation else { return }
          self.actionPanel = nil
          self.editKey = nil
          self.face?.setEditor(nil)
        })
    }

    private func present(_ host: BoardPanel, rect: CGRect, key: TaskLinePriority?) {
      closePanel()
      guard let face else { return }
      panel = host
      editKey = key
      face.setEditor(key)
      host.closed = { [weak self, weak host] in
        if self?.panel === host { self?.panel = nil; self?.editKey = nil; self?.face?.setEditor(nil) }
      }
      host.show(from: face, rect: rect)
    }
  }
}

@MainActor private func boardDropValues(_ sender: NSDraggingInfo) -> [String] {
  if let text = DragSessionCoordinator.shared.localPayload { return [text] }
  return sender.draggingPasteboard.pasteboardItems?.compactMap {
    $0.string(forType: .string) ?? $0.string(forType: .URL) ?? $0.string(forType: .init("public.plain-text"))
      ?? $0.string(forType: .init("public.text"))
  } ?? []
}

@MainActor struct BoardHeading {
  let title: String
  let rows: BoardRows
  let hide: () -> Void
  let add: (() -> Void)?
  let context: TaskCreationContext?
  let dismiss: () -> Void
  let hover: (TaskDropDestination?) -> Void
  let drop: ([String], TaskDropDestination) -> Bool

  private final class Control: NSButton {
    private var symbol: NSImage?
    private let tipID = UUID()
    private var tip: HaruTooltipContent?
    private var tracking: NSTrackingArea?
    init(_ name: String, target: AnyObject, action: Selector) {
      super.init(frame: .zero)
      wantsLayer = true
      title = ""
      isBordered = false
      self.target = target
      self.action = action
      symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
          .applying(.init(paletteColors: [.labelColor])))
    }
    required init?(coder: NSCoder) { fatalError("Programmatic Board control") }
    func configure(_ title: String, _ env: BoardStyle) {
      isEnabled = env.isEnabled
      setAccessibilityLabel(title)
      tip = HaruTooltipContent(title: title)
    }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
        owner: self, userInfo: nil)
      addTrackingArea(area)
      tracking = area
    }
    override func mouseEntered(with event: NSEvent) {
      guard isEnabled, let tip else { return }
      _ = haruRequestTooltip(id: tipID, content: tip, in: bounds)
    }
    override func mouseExited(with event: NSEvent) {
      haruExitTooltip(id: tipID)
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
      if window != nil, newWindow == nil { haruInvalidateTooltip(id: tipID) }
      super.viewWillMove(toWindow: newWindow)
    }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { updateTaskBacking { paint() } }
    override func draw(_ dirtyRect: NSRect) { paint() }

    private func paint() {
      guard let symbol else { return }
      let rect = CGRect(x: bounds.midX - symbol.size.width / 2, y: bounds.midY - symbol.size.height / 2,
        width: symbol.size.width, height: symbol.size.height)
      symbol.draw(in: rect, from: .zero, operation: .sourceOver,
        fraction: isHighlighted || !isEnabled ? 0.5 : 1, respectFlipped: true, hints: nil)
    }
  }

  final class Column: NSView {
    private let stack = BoardRows.Stack()
    private lazy var options = Control("ellipsis", target: self, action: #selector(showOptions))
    private lazy var plus = Control("plus", target: self, action: #selector(create))
    private var model: BoardHeading?
    private var environment = BoardStyle()
    private var panel: BoardPanel?
    private var quick: BoardComposer?
    private let heading = CALayer()
    private var headerHeight: CGFloat = 28
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.cornerRadius = 12
      layer?.cornerCurve = .continuous
      layer?.addSublayer(heading)
      addSubview(stack)
      addSubview(options)
      addSubview(plus)
      setAccessibilityRole(.group)
      registerForDraggedTypes([.string, .URL, .init("public.text"), .init("public.plain-text")])
    }
    required init?(coder: NSCoder) { fatalError("Programmatic Board column") }

    func configure(_ value: BoardHeading, _ env: BoardStyle) {
      model = value
      environment = env
      setAccessibilityLabel(value.title + ", " + value.rows.rows.count.formatted())
      if let context = value.context, quick == nil {
        let editor = BoardComposer(w: value.rows.w, context: context, dismiss: value.dismiss)
        addSubview(editor)
        quick = editor
      } else if value.context == nil {
        quick?.removeFromSuperview()
        quick = nil
      }
      plus.isHidden = value.add == nil
      plus.configure("Add to " + value.title, env)
      options.configure(String(localized: "Column options"), env)
      prepareHeading(value)
      place()
      stack.isHidden = value.rows.rows.isEmpty && value.rows.destination == nil
      if !stack.isHidden || stack.documentView != nil { stack.update(value.rows, environment: env) }
      needsDisplay = true
    }

    private func place() {
      let start = headerHeight + 22
      quick?.frame = CGRect(x: 10, y: start, width: max(0, bounds.width - 20), height: 38)
      let top = start + (quick == nil ? 0 : 50)
      let area = CGRect(x: 10, y: top, width: max(0, bounds.width - 20), height: max(0, bounds.height - top - 10))
      if stack.frame != area { stack.frame = area }
      plus.frame = CGRect(x: environment.rtl ? 10 : area.maxX - 25.5, y: headerHeight / 2 - 0.5, width: 25.5, height: 21)
      options.frame = CGRect(x: environment.rtl ? (plus.isHidden ? 10 : plus.frame.maxX + 8) : (plus.isHidden ? area.maxX : plus.frame.minX - 8) - 24,
        y: headerHeight / 2 - 3, width: 24, height: 26)
    }

    override func layout() {
      super.layout()
      place()
    }

    override func viewWillMove(toWindow next: NSWindow?) {
      if window != nil, window !== next {
        panel?.close()
        panel = nil
      }
      super.viewWillMove(toWindow: next)
    }

    // Keep column backgrounds transparent so elevated solid cards read as movable objects.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
      guard let layer else { return }
      layer.backgroundColor = nil
    }

    func endEditingSession() {
      panel?.close()
      quick?.endEditingSession()
      stack.endEditingSession()
    }

    private func prepareHeading(_ value: BoardHeading) {
      let title = NSAttributedString(string: value.title, attributes: [
        .font: NSFont.systemFont(ofSize: 13, weight: .bold), .foregroundColor: NSColor.labelColor])
      let count = NSAttributedString(string: value.rows.rows.count.formatted(), attributes: [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor])
      let symbol = value.rows.stage.flatMap { stage in
        NSImage(systemSymbolName: stage.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(
          NSImage.SymbolConfiguration(pointSize: 13, weight: .regular).applying(.init(paletteColors: [stage.tint])))
      }
      let leading = symbol.map { $0.alignmentRect.width + 8 } ?? 0
      let scale = environment.displayScale
      let width = max(1, bounds.width - 20)
      let limit = max(1, width - leading - count.size().width - (plus.isHidden ? 48 : 81.5))
      let measured = title.boundingRect(with: CGSize(width: limit, height: 32), options: .usesLineFragmentOrigin)
      let size = CGSize(width: min(limit, ceil(measured.width * scale) / scale), height: min(32, ceil(measured.height)))
      headerHeight = max(28, size.height)
      let rtl = environment.rtl
      let image = NSImage(size: CGSize(width: width, height: headerHeight), flipped: true) { rect in
        if let symbol {
          symbol.draw(at: CGPoint(x: rtl ? width - symbol.size.width : 0, y: rect.midY - symbol.size.height / 2),
            from: .zero, operation: .sourceOver, fraction: 1)
        }
        title.draw(with: CGRect(origin: CGPoint(x: rtl ? width - leading - size.width : leading,
          y: rect.midY - size.height / 2), size: size), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        let x = leading + size.width + 8
        count.draw(at: CGPoint(x: rtl ? width - x - count.size().width : x, y: rect.midY - count.size().height / 2))
        return true
      }
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      heading.frame = CGRect(x: 10, y: 10, width: width, height: headerHeight)
      heading.contentsScale = scale
      heading.contents = image.layerContents(forContentsScale: scale)
      CATransaction.commit()
    }

    @objc private func create() { model?.add?() }

    @objc private func showOptions() {
      if let panel { panel.close(); return }
      guard options.window != nil else { return }
      let host = BoardPanel(actions: [BoardAction("Hide column", "eye.slash") { [weak self] in self?.model?.hide() }], width: 190)
      panel = host
      host.closed = { [weak self, weak host] in
        if self?.panel === host { self?.panel = nil }
      }
      host.show(from: options, rect: options.bounds)
    }

    private var validTarget = false

    private func fallbackDestination() -> TaskDropDestination? {
      guard let model else { return nil }
      let active = DragSessionCoordinator.shared.activeTaskIDSet
      let remaining = model.rows.rows.filter { !active.contains($0.id) }
      return TaskDropDestination(
        containerID: model.rows.columnID,
        parentID: nil,
        beforeID: nil,
        afterID: remaining.last?.id,
        depth: 0
      )
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard window?.interaction.permits(.receiveDrop, self) == true else { draggingExited(sender); return [] }
      let values = boardDropValues(sender)
      guard let model, !values.isEmpty, let destination = fallbackDestination(),
        model.rows.canDrop(values, destination) else {
        validTarget = false
        model?.hover(nil)
        return []
      }
      validTarget = true
      model.hover(destination)
      return DragSessionCoordinator.shared.localPayload == nil ? .copy : .move
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard window?.interaction.permits(.receiveDrop, self) == true else { draggingExited(sender); return [] }
      guard validTarget else { return [] }
      return DragSessionCoordinator.shared.localPayload == nil ? .copy : .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
      validTarget = false
      if let sender {
        let point = convert(sender.draggingLocation, from: nil)
        if bounds.contains(point) { return }
      }
      model?.hover(nil)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard window?.interaction.permits(.receiveDrop, self) == true else { draggingExited(sender); return false }
      let values = boardDropValues(sender)
      guard let model, !values.isEmpty, let destination = fallbackDestination(),
        model.rows.canDrop(values, destination) else {
        validTarget = false
        model?.hover(nil)
        return false
      }
      validTarget = true
      model.hover(destination)
      return true
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      guard window?.interaction.permits(.receiveDrop, self) == true else { draggingExited(sender); return false }
      guard let destination = fallbackDestination(), let model else { return false }
      let values = boardDropValues(sender)
      validTarget = false
      guard !values.isEmpty, model.rows.canDrop(values, destination) else {
        model.hover(nil)
        return false
      }
      return model.drop(values, destination)
    }
  }
}
#endif
