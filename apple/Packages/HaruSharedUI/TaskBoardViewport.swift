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
  let rows: [BoardSlot]
  let stage: Stage?
  let properties: Set<TaskPropertyKey>
  let previews: [UUID: Todo]
  let incoming: Todo?
  let target: UUID?
  let open: (Todo) -> Void
  let labels: [UUID: String]
  let actions: (Todo) -> [BoardAction]
  let hover: (UUID, Bool) -> Void
  let drop: (UUID, [String]) -> Bool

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

    func update(_ value: BoardRows, environment: BoardStyle) {
      if model == nil {
        drawsBackground = false
        horizontalScrollElasticity = .none
        verticalScrollElasticity = .automatic
        documentView = canvas
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
          name: NSView.boundsDidChangeNotification, object: contentView)
      }
      model = value
      self.environment = environment
      invalid = true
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

    private func render() {
      guard !busy, let model, contentSize.width > 0, contentSize.height > 0 else { return }
      busy = true
      defer { busy = false }
      let count = model.rows.count + (model.incoming == nil ? 0 : 1)
      let visible = contentView.bounds
      let reset = width != contentSize.width || starts.count != count + 1
      if reset {
        width = contentSize.width
        starts = (0...count).map { CGFloat($0) * estimate }
      }
      let first = firstIndex(at: max(0, visible.minY))
      var i = first
      var keep = Set<UUID>()
      var y = starts[i]
      while i < count && y < visible.maxY {
        let slot = i < model.rows.count ? model.rows[i].task : nil
        guard let item = slot ?? model.incoming else { break }
        let row = model.previews[item.id] ?? item
        let id = item.id
        let tile = tiles[id] ?? Tile()
        keep.insert(id)
        if tiles[id] == nil || invalid || reset {
          let gap = model.target == id && model.previews[id] == nil &&
            !DragSessionCoordinator.shared.activeTaskIDSet.contains(id)
          tile.configure(model, slot: slot, row: row, width: width, environment: environment,
            gap: gap, expanded: expanded.contains(id), expand: { [weak self] in self?.toggle(id) })
          if tiles[id] == nil {
            tiles[id] = tile
            canvas.addSubview(tile)
          }
        }
        let frame = CGRect(x: 0, y: y, width: width, height: tile.height)
        if tile.frame != frame { tile.frame = frame }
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
      for (id, tile) in tiles where !keep.contains(id) {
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
    private var insertion: BoardGap?
    private var panel: BoardPanel?
    private var editKey: TaskLinePriority?
    private var hover: ((Bool) -> Void)?
    private var drop: (([String]) -> Bool)?
    private(set) var height: CGFloat = 0

    override init(frame: NSRect) {
      super.init(frame: frame)
      surface.wantsLayer = true
      surface.layer?.addSublayer(shape)
      surface.layer?.addSublayer(hoverShape)
      shape.lineWidth = 0.75
      shape.shadowOpacity = 0.04
      shape.shadowRadius = 1
      shape.shadowOffset = CGSize(width: 0, height: -1)
      addSubview(surface)
      registerForDraggedTypes([.string, .URL, .init("public.text"), .init("public.plain-text")])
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
        shape.strokeColor = NSColor.labelColor.withAlphaComponent(cardHovered ? 0.20 : 0.08).cgColor
        hoverShape.fillColor = cardHovered ? NSColor.labelColor.withAlphaComponent(0.035).cgColor : nil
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

    func configure(_ model: BoardRows, slot: Todo?, row: Todo, width: CGFloat, environment env: BoardStyle,
      gap: Bool, expanded: Bool, expand: @escaping () -> Void) {
      if let slot {
        let id = slot.id
        hover = { [action = model.hover] in action(id, $0) }
        drop = { [action = model.drop] in action(id, $0) }
      } else {
        hover = nil
        drop = nil
      }
      let lane = model.labels[row.id]
      if let lane {
        let field = laneLabel ?? NSTextField(labelWithString: "")
        field.font = .systemFont(ofSize: 10, weight: .bold)
        field.stringValue = lane
        field.frame = CGRect(x: 0, y: 0, width: width, height: 13)
        if laneLabel == nil { addSubview(field); laneLabel = field }
      } else { laneLabel?.removeFromSuperview(); laneLabel = nil }
      let top: CGFloat = lane == nil ? 0 : 22
      let offset = top + (gap ? 36 : 0)
      if gap && insertion == nil {
        let marker = BoardGap()
        addSubview(marker)
        insertion = marker
      } else if !gap {
        insertion?.removeFromSuperview()
        insertion = nil
      }
      insertion?.frame = CGRect(x: 0, y: top, width: width, height: 30)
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
      let card = BoardFace(row: row, slot: slot ?? row, showMenu: { [weak self] point in
        guard let self else { return }
        self.present(BoardPanel(actions: model.actions(row), width: 246),
          rect: CGRect(origin: point, size: CGSize(width: 1, height: 1)), key: nil)
      }, chips: chips, created: model.properties.contains(.created) ? row.created : nil,
        expandable: !row.trashed && source.hasEmptyProperties, expanded: expanded, editing: editKey,
        toggle: { model.w.toggle(row) }, open: { model.open(row) }, expand: expand, edit: { [weak self] key, rect in
          guard let self else { return }
          if self.editKey == key { self.closePanel(); return }
          let commands = BoardCommands(w: model.w, row: row)
          self.present(commands.editor(key), rect: rect, key: key)
        })
      if slot != nil { card.register(view) }
      view.configure(card, environment: env, fields: source)
      let size = view.measure(width)
      height = offset + size.height
      let previous = surface.frame
      surface.frame = CGRect(origin: CGPoint(x: 0, y: offset), size: size)
      if !env.accessibilityReduceMotion, gap, previous.minY != offset, !previous.isEmpty {
        // Match DragDropTuning.displacementSpring.
        let spring = CASpringAnimation(keyPath: "position.y")
        let frequency = 2 * Double.pi / 0.18
        spring.stiffness = frequency * frequency
        spring.damping = 2 * 0.92 * frequency
        spring.fromValue = previous.minY - offset
        spring.toValue = 0
        spring.isAdditive = true
        spring.duration = spring.settlingDuration
        surface.layer?.add(spring, forKey: "insert")
      } else if !gap {
        surface.layer?.removeAnimation(forKey: "insert")
      }
      view.frame = surface.bounds
      view.layoutSubtreeIfNeeded()
      let closed = row.completed != nil || row.canceled != nil
      let opacity: CGFloat = closed ? 0.62 : 1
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
      shape.fillColor = env.paper.cgColor
      hoverShape.frame = surface.bounds
      hoverShape.path = shape.path
      CATransaction.commit()
      updateCardAppearance()
    }

    func closePanel() {
      // An idle card has no editor state to clear. Repainting every card
      // here also charges layout switches between two other surfaces.
      guard panel != nil || editKey != nil else { return }
      panel?.close()
      panel = nil
      editKey = nil
      face?.setEditor(nil)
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

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      hover?(true)
      return draggingUpdated(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      guard drop != nil else { return [] }
      if let event = NSApp.currentEvent { _ = autoscroll(with: event) }
      return DragSessionCoordinator.shared.localPayload == nil ? .copy : .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hover?(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { drop != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      hover?(false)
      let values = boardDropValues(sender)
      return !values.isEmpty && drop?(values) == true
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
  let highlighted: Bool
  let hide: () -> Void
  let add: (() -> Void)?
  let context: TaskCreationContext?
  let dismiss: () -> Void
  let hover: (Bool) -> Void
  let drop: ([String]) -> Bool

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
      let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited],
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
    private let marker = CAShapeLayer()
    private var headerHeight: CGFloat = 28
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      layer?.cornerRadius = 12
      layer?.cornerCurve = .continuous
      layer?.addSublayer(heading)
      marker.fillColor = nil
      marker.lineWidth = 1
      marker.lineDashPattern = [4, 4]
      layer?.addSublayer(marker)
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
      stack.isHidden = value.rows.rows.isEmpty && value.rows.incoming == nil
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

    // Back the large surfaces with solid colors. Drawing even a plain
    // rounded fill in the full-height backing store is costly at first flush.
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
      guard let model, let layer else { return }
      let tint = boardColor(Kind.tasks.tint)
      layer.backgroundColor = (model.highlighted ? tint.withAlphaComponent(0.08)
        : NSColor.labelColor.withAlphaComponent(0.025)).cgColor
      layer.borderColor = tint.withAlphaComponent(0.6).cgColor
      layer.borderWidth = model.highlighted ? 1.5 : 0
      marker.isHidden = !model.highlighted || !stack.isHidden
      if !marker.isHidden {
        marker.frame = bounds
        marker.strokeColor = NSColor.secondaryLabelColor.withAlphaComponent(0.2).cgColor
        marker.path = boardPath(CGRect(x: 10.5, y: 50.5, width: bounds.width - 21, height: 55), 9.5)
      }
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
          NSImage.SymbolConfiguration(pointSize: 13, weight: .regular).applying(.init(paletteColors: [boardColor(stage.tint)])))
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
      let host = BoardPanel(actions: [BoardAction("Hide column", "eye.slash") { [weak self] in self?.model?.hide() }], width: 190)
      panel = host
      host.closed = { [weak self] in self?.panel = nil }
      host.show(from: options, rect: options.bounds)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
      model?.hover(true)
      return draggingUpdated(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
      DragSessionCoordinator.shared.localPayload == nil ? .copy : .move
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { model?.hover(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { model != nil }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
      model?.hover(false)
      let values = boardDropValues(sender)
      return !values.isEmpty && model?.drop(values) == true
    }
  }
}
#endif
