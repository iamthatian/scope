#if TASKS
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// Keep the grid origin fixed. An overlapping group shares the space to the
// right of the time ruler, including while a block is being previewed.
enum HourColumns {
  // Owned by one calendar panel. Remember only actual overlaps from the
  // last placement, never a measurement pass or a saved calendar record.
  final class History {
    var previous: [String: Int] = [:]
  }

  struct Item {
    let view: ScheduleSurface
    let y: CGFloat
    let height: CGFloat
    let key: Int
    let id: String?
    let hidden: Bool
  }

  static func columns(_ intervals: [CGRect], ids: [String?] = [], history: History? = nil)
    -> [(index: Int, count: Int)] {
    precondition(history == nil || ids.count == intervals.count)
    var next: [String: Int] = [:]
    var result = Array(repeating: (index: 0, count: 1), count: intervals.count)
    var ends = [CGFloat]()
    var group = [Int]()
    func finish() {
      // First pack by time, then permute whole columns. This preserves
      // collision-free placement even for chains and three-way overlaps.
      if ends.count > 1 {
        var assigned: [Int: Int] = [:]
        var free = Array(ends.indices)
        if let history {
          for i in group {
            guard let id = ids[i], let old = history.previous[id],
              assigned[result[i].index] == nil, let slot = free.firstIndex(of: old) else { continue }
            assigned[result[i].index] = free.remove(at: slot)
          }
        }
        for lane in ends.indices where assigned[lane] == nil {
          assigned[lane] = free.removeFirst()
        }
        for i in group {
          let lane = assigned[result[i].index]!
          result[i] = (lane, ends.count)
          if history != nil, let id = ids[i] { next[id] = lane }
        }
      }
      group.removeAll(keepingCapacity: true)
      ends.removeAll(keepingCapacity: true)
    }
    let order = intervals.indices.filter { !intervals[$0].isNull }.sorted {
      let a = intervals[$0], b = intervals[$1]
      return (a.minY, a.minX) < (b.minY, b.minX)
    }
    for i in order {
      let rect = intervals[i]
      if ends.allSatisfy({ $0 <= rect.minY }) { finish() }
      let lane = ends.firstIndex { $0 <= rect.minY } ?? ends.count
      if lane == ends.count { ends.append(rect.maxY) } else { ends[lane] = rect.maxY }
      result[i].index = lane
      group.append(i)
    }
    finish()
    history?.previous = next
    return result
  }

  @MainActor static func layout(items: [Item], in bounds: CGRect, history: History?, rtl: Bool = false) {
    let rects = items.map { item -> CGRect in
      item.hidden ? .null : CGRect(x: CGFloat(item.key), y: item.y, width: 1, height: item.height)
    }
    let lanes = columns(rects, ids: items.map(\.id), history: history)
    for (index, item) in items.enumerated() {
      let rect = rects[index]
      #if os(macOS)
      item.view.alphaValue = item.hidden ? 0 : 1
      #else
      item.view.alpha = item.hidden ? 0 : 1
      item.view.isUserInteractionEnabled = !item.hidden
      #endif
      guard !rect.isNull else { continue }
      let lane = lanes[index]
      let pitch = max(0, bounds.width - 42) / CGFloat(lane.count)
      let width = max(0, pitch - 4)
      let x = rtl
        ? bounds.maxX - 42 - pitch * CGFloat(lane.index) - width
        : bounds.minX + 42 + pitch * CGFloat(lane.index)
      item.view.frame = CGRect(x: x, y: bounds.minY + rect.minY, width: width, height: rect.height)
    }
  }
}

/// Native marker registered with Regions.shared.landings for smooth drag-card settlement.
enum Landing {
  @MainActor static func make() -> MarkerView {
    let view = Region.Marker()
    #if os(iOS)
    view.isUserInteractionEnabled = false
    #endif
    Regions.shared.landings.add(view)
    return view
  }
}

/// Native rounded landing placeholder shown when a drop targets a calendar row.
@MainActor final class CalendarSlotView: ScheduleSurface {
  private let marker = Landing.make()

  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(marker)
    #if os(macOS)
    wantsLayer = true
    layer?.cornerRadius = DragDropTuning.previewCornerRadius
    layer?.backgroundColor = Kind.tasks.tint.withAlphaComponent(0.075).cgColor
    setAccessibilityElement(false)
    #else
    isUserInteractionEnabled = false
    isAccessibilityElement = false
    layer.cornerRadius = DragDropTuning.previewCornerRadius
    backgroundColor = Kind.tasks.tint.withAlphaComponent(0.075)
    #endif
  }
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
  override var isFlipped: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func layout() { super.layout(); marker.frame = bounds }
  #else
  override func layoutSubviews() { super.layoutSubviews(); marker.frame = bounds }
  #endif
}

/// Native row container that collapses moving sources and displays a CalendarSlotView landing gap.
@MainActor final class CalendarLandingRow: ScheduleSurface {
  let id: UUID
  let content: ScheduleSurface
  private let slotView = CalendarSlotView(frame: .zero)
  private var enabled = false
  private var moving = false
  var contentHeight: CGFloat
  var spacing: CGFloat

  init(id: UUID, content: ScheduleSurface, height: CGFloat, spacing: CGFloat = 0) {
    self.id = id
    self.content = content
    self.contentHeight = height
    self.spacing = spacing
    super.init(frame: .zero)
    addSubview(content)
    addSubview(slotView)
    slotView.isHidden = true
    #if os(macOS)
    wantsLayer = true
    #else
    clipsToBounds = true
    #endif
  }
  required init?(coder: NSCoder) { nil }

  var effectiveHeight: CGFloat {
    let collapsed = moving && !enabled && !LandingVisibility.shared.returning.contains(id.uuidString)
    return collapsed ? 0 : contentHeight + spacing
  }

  func update(enabled: Bool, moving: Bool) {
    self.enabled = enabled
    self.moving = moving
    let hidden = enabled || moving || LandingVisibility.shared.ids.contains(id.uuidString)
    #if os(macOS)
    content.alphaValue = hidden ? 0 : 1
    content.setAccessibilityElement(!hidden)
    #else
    content.alpha = hidden ? 0 : 1
    content.isAccessibilityElement = !hidden
    #endif
    slotView.isHidden = !enabled
  }

  #if os(macOS)
  override var isFlipped: Bool { true }
  override func layout() {
    super.layout()
    let h = max(0, bounds.height - spacing)
    content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
    slotView.frame = content.frame
  }
  #else
  override func layoutSubviews() {
    super.layoutSubviews()
    let h = max(0, bounds.height - spacing)
    content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
    slotView.frame = content.frame
  }
  #endif
}

/// Native drag source container for calendar tasks, events, and habits.
@MainActor final class CalendarDragItemView: ScheduleSurface {
  let content: ScheduleSurface
  var payload: () -> String
  var onBegin: (CGSize) -> Void
  var onEnd: (Bool) -> Void
  var contextMenuProvider: (() -> AnyObject?)?

  #if os(macOS)
  private var downEvent: NSEvent?
  private var didDrag = false
  override var isFlipped: Bool { true }
  #else
  private var dragSource: NativeDragSource?
  #endif

  init(content: ScheduleSurface, payload: @escaping () -> String,
       onBegin: @escaping (CGSize) -> Void, onEnd: @escaping (Bool) -> Void) {
    self.content = content
    self.payload = payload
    self.onBegin = onBegin
    self.onEnd = onEnd
    super.init(frame: .zero)
    addSubview(content)
    #if os(iOS)
    dragSource = NativeDragSource(
      view: self,
      enabled: true,
      payload: payload,
      onBegin: { [weak self] in
        guard let self else { return }
        self.onBegin(self.bounds.size)
        if let root = self.window {
          DragCard.shared.begin(source: self, canvas: root)
        }
      },
      onEnd: onEnd
    )
    #endif
  }
  required init?(coder: NSCoder) { nil }

  #if os(macOS)
  override func layout() {
    super.layout()
    content.frame = bounds
  }

  override func mouseDown(with event: NSEvent) {
    downEvent = event
    didDrag = false
    super.mouseDown(with: event)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let down = downEvent, !didDrag else { super.mouseDragged(with: event); return }
    let p0 = convert(down.locationInWindow, from: nil)
    let p1 = convert(event.locationInWindow, from: nil)
    guard hypot(p1.x - p0.x, p1.y - p0.y) >= 4 else { return }
    didDrag = true
    let text = payload()
    guard !text.isEmpty else { return }
    onBegin(bounds.size)
    let coordinator = DragSessionCoordinator.shared
    coordinator.localPayload = text
    coordinator.beginDragging()
    if let root = window?.contentView {
      DragCard.shared.begin(source: self, canvas: root)
      DragCard.shared.capture(bounds, in: self, at: p0)
    }
    let pbItem = NSPasteboardItem()
    pbItem.setString(text, forType: .string)
    let item = NSDraggingItem(pasteboardWriter: pbItem)
    let preview = NativeDragPreview.snapshot(of: self, padding: 0, cornerRadius: 6, shadow: false)
    item.setDraggingFrame(bounds, contents: DragCard.shared.isLifting ? nil : preview)
    beginDraggingSession(with: [item], event: down, source: self)
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    (contextMenuProvider?() as? NSMenu) ?? super.menu(for: event)
  }
  #else
  override func layoutSubviews() {
    super.layoutSubviews()
    content.frame = bounds
  }
  #endif
}

#if os(macOS)
extension CalendarDragItemView: NSDraggingSource {
  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .withinApplication ? [.move, .copy] : .copy
  }

  func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
    DragCard.shared.move(screen: screenPoint)
  }

  func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
    let committed = operation != []
    DragCard.shared.end(committed: committed)
    onEnd(committed)
  }
}
#endif

/// Date-only rows have their own local order. A drag here has no schedule payload.
@MainActor final class DueRowsView: ScheduleSurface {
  private var tasks: [Todo] = []
  private var order: [UUID] = []
  private var hover: [UUID]?
  private var rowBuilder: ((Todo) -> ScheduleSurface)?
  private var rowHeight: CGFloat = 28
  private let spacing: CGFloat = 4
  private var rowViews: [CalendarLandingRow] = []
  private var dropMarker: Region.Marker?

  override init(frame: CGRect) {
    super.init(frame: frame)
    let marker = Region(handler: SpatialStringDropDelegate(
      onEntered: { _ in },
      onUpdated: { [weak self] point in
        guard let self else { return .forbidden }
        let base = self.baseOrder()
        guard let id = Regions.shared.dueID, base.contains(id), !base.isEmpty else { return .forbidden }
        var next = base.filter { $0 != id }
        let height = self.bounds.height
        guard height > 0 else { return .forbidden }
        let pitch = (height + self.spacing) / CGFloat(base.count)
        let slot = Int((point.y + self.spacing / 2) / pitch)
        next.insert(id, at: min(next.count, max(0, slot)))
        if self.hover != next {
          self.hover = next
          self.rebuildRows()
        }
        return .move
      },
      onExited: { [weak self] in
        guard let self else { return }
        if self.hover != nil {
          self.hover = nil
          self.rebuildRows()
        }
      },
      onPerform: { [weak self] _, _ in
        guard let self, let hover = self.hover else { return false }
        self.order = hover
        self.hover = nil
        self.rebuildRows()
        return true
      }
    ), dueOnly: true).make()
    dropMarker = marker
    addSubview(marker)
  }
  required init?(coder: NSCoder) { nil }

  private func baseOrder() -> [UUID] {
    let ids = tasks.map(\.id)
    return order.filter(ids.contains) + ids.filter { !order.contains($0) }
  }

  func configure(tasks: [Todo], rowHeight: CGFloat, makeRow: @escaping (Todo) -> ScheduleSurface) {
    self.tasks = tasks
    self.rowHeight = rowHeight
    self.rowBuilder = makeRow
    rebuildRows()
  }

  var totalHeight: CGFloat {
    let displayed = hover ?? baseOrder()
    guard !displayed.isEmpty else { return 0 }
    return CGFloat(displayed.count) * rowHeight + CGFloat(max(0, displayed.count - 1)) * spacing
  }

  private func rebuildRows() {
    rowViews.forEach { $0.removeFromSuperview() }
    rowViews.removeAll()
    guard let rowBuilder else { return }
    let displayed = hover ?? baseOrder()
    for (idx, id) in displayed.enumerated() {
      guard let task = tasks.first(where: { $0.id == id }) else { continue }
      let content = rowBuilder(task)
      let landing = CalendarLandingRow(
        id: id,
        content: content,
        height: rowHeight,
        spacing: idx == displayed.count - 1 ? 0 : spacing
      )
      landing.update(enabled: hover != nil && Regions.shared.dueID == id, moving: false)
      addSubview(landing)
      rowViews.append(landing)
    }
    arrange()
  }

  private func arrange() {
    dropMarker?.frame = bounds
    var y: CGFloat = 0
    for row in rowViews {
      let h = row.effectiveHeight
      row.frame = CGRect(x: 0, y: y, width: bounds.width, height: h)
      y += h
    }
  }

  #if os(macOS)
  override var isFlipped: Bool { true }
  override func layout() { super.layout(); arrange() }
  #else
  override func layoutSubviews() { super.layoutSubviews(); arrange() }
  #endif
}

#if os(iOS)
/// Native trailing due-date trigger button for iOS calendar agenda rows (avoids competing with UIDragInteraction).
@MainActor final class CalendarDateActionButton: ScheduleSurface {
  private let task: Todo
  private let w: TaskList
  private lazy var button: CalendarCommandButton = TaskRowSymbol(
    name: "calendar",
    label: String(localized: "Due date"),
    size: 13,
    tint: HaruColors.textSecondary,
    minimum: CGSize(width: 32, height: 28)
  ) { [weak self] in
    self?.presentEditor()
  }.makeControl()

  init(task: Todo, w: TaskList) {
    self.task = task
    self.w = w
    super.init(frame: CGRect(x: 0, y: 0, width: 32, height: 28))
    addSubview(button)
  }
  required init?(coder: NSCoder) { nil }

  override func layoutSubviews() {
    super.layoutSubviews()
    button.frame = bounds
  }

  private func presentEditor() {
    let controller = TaskFormController()
    let editor = TaskDateEditor(task.taskDate) { [weak self, weak controller] value in
      controller?.dismiss(animated: true)
      if let self, let current = self.w.item(self.task.id) {
        _ = self.w.change([current], "schedule", value.map(TaskValue.taskDate))
      }
    }
    controller.form.append(editor)
    controller.modalPresentationStyle = .popover
    var responder: UIResponder? = next
    while let current = responder {
      if let vc = current as? UIViewController {
        controller.popoverPresentationController?.sourceView = self
        controller.popoverPresentationController?.sourceRect = bounds
        vc.present(controller, animated: true)
        return
      }
      responder = current.next
    }
  }
}
#endif
#endif
