#if TASKS
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct ScheduleBlock: Equatable {
  // The document moves the block. Refresh its contents only when clipping
  // changes what is visible. Gesture callbacks use the live scroll position.
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.w === rhs.w && lhs.selected == rhs.selected && lhs.pitch == rhs.pitch
      && lhs.axis == rhs.axis && lhs.origin == rhs.origin && lhs.block == rhs.block
      && lhs.clipped == rhs.clipped && lhs.width == rhs.width && lhs.showsEnd == rhs.showsEnd
  }

  let axis: ScheduleAxis
  let w: TaskList
  let block: ScheduleLayout.Block
  let viewport: CGRect
  let origin: CGFloat
  let pitch: CGFloat
  let selected: Bool
  let select: () -> Void
  let open: () -> Void
  let drag: (ScheduleEdit.Edge, SchedulePointer, Bool) -> Void
  fileprivate var mark: ScheduleMark { block.mark }
  fileprivate var task: Todo? { mark.task }
  fileprivate var closed: Bool { task?.completed != nil }
  fileprivate var editable: Bool { mark.habitID == nil && (mark.kind == .work || mark.kind == .project) }
  fileprivate var showsEnd: Bool { block.x + block.span <= viewport.maxX }
  fileprivate var clipped: CGFloat { min(max(0, viewport.minX - block.x), max(0, block.span - 72)) }
  fileprivate var width: CGFloat {
    let available = max(72, viewport.maxX - block.x - clipped)
    return max(1, min(block.width - clipped, available))
  }

}

final class ScheduleBlockView: ScheduleSurface {
  private var value: ScheduleBlock?
  private let surface = ScheduleTracking.Surface(frame: .zero)
  private let start = ScheduleTracking.Surface(frame: .zero)
  private let end = ScheduleTracking.Surface(frame: .zero)
  private let markView = ScheduleMarkView(frame: .zero)
  private var status: TaskCompletionButton?
  private var info: CalendarCommandButton?
  private var hovered = false
  override init(frame: CGRect) {
    super.init(frame: frame)
    addSubview(surface)
    addSubview(markView)
    #if os(macOS)
      addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited], owner: self))
    #else
      markView.isOpaque = false
      markView.isUserInteractionEnabled = false
      markView.contentMode = .redraw
      addInteraction(UIContextMenuInteraction(delegate: self))
    #endif
    for grip in [start, end] {
      addSubview(grip)
      let line = ScheduleSurface(frame: CGRect(x: 3, y: 7, width: 2, height: 13))
      #if os(macOS)
        line.wantsLayer = true
        line.layer?.backgroundColor = HaruColors.textSecondary.cgColor
      #else
        line.backgroundColor = HaruColors.textSecondary
        line.isUserInteractionEnabled = false
      #endif
      grip.addSubview(line)
    }
  }
  required init?(coder: NSCoder) { nil }
  #if os(macOS)
    override var isFlipped: Bool { true }
    override func mouseEntered(with event: NSEvent) { hovered = true; update() }
    override func mouseExited(with event: NSEvent) { hovered = false; update() }
  #endif
  func apply(_ next: ScheduleBlock, offset: CGPoint) {
    frame = CGRect(x: offset.x + next.clipped, y: offset.y, width: next.width, height: next.pitch)
    let changed = value != next
    value = next
    if changed { update() }
  }

  private func update() {
    guard let value else { return }
    let mark = value.mark, block = value.block, task = value.task
    let selected = value.selected, clipped = value.clipped, showsEnd = value.showsEnd
    let w = value.w
    let tooltip = mark.tooltip
    let fill = selected ? Kind.tasks.tint : mark.tint
    let compact = block.width > block.span && Calendar.current.isDate(mark.start, inSameDayAs: mark.last)
    let barWidth = compact ? min(28, block.span - 2) : block.span - clipped - 2
    let leading = (clipped > 0 ? ["chevron.left"] : [])
      + (mark.kind == .deadline ? ["flag.fill"] : mark.kind == .milestone ? ["diamond.fill"] : [])
      + (mark.habitID == nil ? [] : ["repeat.circle"])
    let trailing = (mark.warning ? ["exclamationmark.triangle.fill"] : [])
      + (!showsEnd && block.span > 80 ? ["chevron.right"] : [])
    #if os(iOS)
    let statusWidth: CGFloat = task == nil ? 0 : 37
    let infoWidth: CGFloat = selected && task != nil ? 29 : 0
    #else
    let statusWidth: CGFloat = task == nil ? 0 : 25
    let infoWidth: CGFloat = 0
    #endif
    markView.mark = NativeMark(title: mark.title, tint: fill, selected: selected, hovered: hovered, closed: value.closed,
      barWidth: mark.kind == .deadline || mark.kind == .milestone ? nil : barWidth,
      leading: leading, trailing: trailing, statusWidth: statusWidth, infoWidth: infoWidth)
    surface.frame = bounds
    markView.frame = CGRect(x: 0, y: bounds.midY - 14, width: bounds.width, height: 28)
    ScheduleTracking(enabled: value.editable || (mark.kind == .deadline && task != nil),
      tap: { [weak self] _ in self?.value?.select() }, open: { [weak self] in self?.value?.open() },
      drag: { [weak self] in self?.value?.drag(.move, $0, $1) }).mount(surface)
    let grips = value.editable && (hovered || selected) && block.span >= 34
    start.isHidden = !grips || clipped != 0
    end.isHidden = !grips || !showsEnd
    start.frame = CGRect(x: 0, y: bounds.midY - 14, width: 8, height: 28)
    end.frame = start.frame.offsetBy(dx: block.span - clipped - 10, dy: 0)
    ScheduleTracking(mode: .horizontal) { [weak self] in self?.value?.drag(.leading, $0, $1) }.mount(start)
    ScheduleTracking(mode: .horizontal) { [weak self] in self?.value?.drag(.trailing, $0, $1) }.mount(end)
    status?.removeFromSuperview()
    info?.removeFromSuperview()
    if let task {
      let control = TaskCompletionButton(w: w, row: task)
      status = control
      addSubview(control)
      let target = statusWidth - 5
      control.frame = CGRect(x: 8 + CGFloat(leading.count) * 18, y: bounds.midY - target / 2, width: target, height: target)
      #if os(iOS)
        if infoWidth > 0 {
          let button = TaskRowSymbol(name: "info.circle", label: String(localized: "Properties"), size: 16,
            tint: Kind.tasks.tint, minimum: CGSize(width: 24, height: 32)) {
              w.scheduleID = task.id
              value.open()
            }.makeControl()
          button.frame.origin = CGPoint(x: bounds.width - 32 - CGFloat(trailing.count) * 18, y: bounds.midY - 16)
          addSubview(button)
          info = button
        }
      #endif
    }
    #if os(macOS)
      alphaValue = value.closed ? 0.54 : 1
      toolTip = tooltip.nativeHelp
      setAccessibilityElement(true)
      setAccessibilityLabel(tooltip.nativeHelp)
      setAccessibilityRole(.button)
      setAccessibilityValue(value.closed ? "Completed" : "Open")
      var actions = [BoardAction("Open details", "arrow.up.right.square", run: value.open)]
      if let task {
        let targets = w.selection.contains(task.id) ? w.visible.filter { w.selection.contains($0.id) } : [task]
        actions += BoardCommands(w: w, row: task, targets: targets).menu(up: nil, down: nil,
          selection: BoardAction(selected ? "Deselect" : "Select") { w.toggleSelection(task.id) })
        if task.taskDate?.end != nil {
          actions.append(BoardAction("Extend by one day", "arrow.right.to.line") { w.editSchedule([task], edge: .trailing, days: 1) })
        }
      }
      surface.menu = TaskMenuItem.menu(actions) { key in
        if let task { w.present(.schedule, [task]) }
      }
    #else
      alpha = value.closed ? 0.54 : 1
      surface.isAccessibilityElement = true
      surface.accessibilityLabel = tooltip.nativeHelp
      surface.accessibilityTraits = .button
      surface.accessibilityValue = value.closed ? String(localized: "Completed") : String(localized: "Open")
      var actions = [UIAccessibilityCustomAction(name: String(localized: "Open details")) { _ in value.open(); return true }]
      if let task {
        actions.append(UIAccessibilityCustomAction(name: value.closed ? "Reopen" : "Complete") { _ in w.toggle(task); return true })
        actions.append(UIAccessibilityCustomAction(name: "Change schedule") { _ in w.present(.schedule, [task]); return true })
        if task.scheduledStart != nil {
          for delta in [-1, 1] {
            actions.append(UIAccessibilityCustomAction(name: delta < 0 ? "Move one day earlier" : "Move one day later") { _ in
              w.editSchedule([task], edge: .move, days: delta)
              return true
            })
          }
          actions.append(UIAccessibilityCustomAction(name: "Remove schedule") { _ in w.change([task], "schedule"); return true })
        }
      }
      surface.accessibilityCustomActions = actions
    #endif
  }
  #if os(macOS)
    override func accessibilityPerformPress() -> Bool { value?.select(); return true }
  #endif
}
#if os(iOS)
extension ScheduleBlockView: UIContextMenuInteractionDelegate {
  func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                              configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
    guard let value else { return nil }
    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
      var items: [UIMenuElement] = [UIAction(title: "Open details") { _ in value.open() }]
      if let task = value.task {
        items += value.w.taskMenu(for: task).children
        if task.taskDate?.end != nil {
          items.append(UIAction(title: "Extend by one day") { _ in value.w.editSchedule([task], edge: .trailing, days: 1) })
        }
      }
      return UIMenu(children: items)
    }
  }
}
#endif
#endif
