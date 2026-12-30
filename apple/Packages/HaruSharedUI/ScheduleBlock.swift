#if TASKS
import SwiftUI

struct ScheduleBlock: View, Equatable {
  // The document moves the block. Refresh its contents only when clipping
  // changes what is visible. Gesture callbacks use the live scroll position.
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.w === rhs.w && lhs.selected == rhs.selected && lhs.pitch == rhs.pitch
      && lhs.axis == rhs.axis && lhs.origin == rhs.origin && lhs.block == rhs.block
      && lhs.clipped == rhs.clipped && lhs.width == rhs.width && lhs.showsEnd == rhs.showsEnd
  }

  let axis: ScheduleAxis
  @ObservedObject var w: TaskList
  let block: ScheduleLayout.Block
  let viewport: CGRect
  let origin: CGFloat
  let pitch: CGFloat
  let selected: Bool
  let select: () -> Void
  let open: () -> Void
  let drag: (ScheduleEdit.Edge, SchedulePointer, Bool) -> Void
  @SwiftUI.State private var hovered = false
  #if os(iOS)
  @SwiftUI.State private var properties = false
  #endif
  private var mark: ScheduleMark { block.mark }
  private var task: Todo? { mark.task }
  private var closed: Bool { task?.completed != nil }
  private var editable: Bool { mark.habitID == nil && (mark.kind == .work || mark.kind == .project) }
  private var showsEnd: Bool { block.x + block.span <= viewport.maxX }
  private var clipped: CGFloat { min(max(0, viewport.minX - block.x), max(0, block.span - 72)) }
  private var width: CGFloat {
    let available = max(72, viewport.maxX - block.x - clipped)
    return max(1, min(block.width - clipped, available))
  }

  var body: some View {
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
    NativeMark(title: mark.title, tint: fill, selected: selected, hovered: hovered, closed: closed,
      barWidth: mark.kind == .deadline || mark.kind == .milestone ? nil : barWidth,
      leading: leading, trailing: trailing, statusWidth: statusWidth, infoWidth: infoWidth)
    .allowsHitTesting(false)
    .frame(width: width, height: 28)
    .frame(height: pitch)
    .background {
      ScheduleTracking(enabled: editable || (mark.kind == .deadline && task != nil),
        tap: { _ in select() }, open: open) { drag(.move, $0, $1) }
    }
    .overlay(alignment: .leading) {
      if let task {
        ScheduleStatus(w: w, task: task)
          .padding(.leading, 8 + CGFloat(leading.count) * 18)
      }
    }
    #if os(iOS)
    .overlay(alignment: .trailing) {
      if infoWidth > 0 {
        TaskRowSymbol(name: "info.circle", label: String(localized: "Properties"), size: 16,
          tint: Kind.tasks.tint, minimum: CGSize(width: 24, height: 32)) { properties = true }
          .padding(.trailing, 8 + CGFloat(trailing.count) * 18)
          .haruTooltip(String(localized: "Show task properties"))
      }
    }
    #endif
    .opacity(closed ? 0.54 : 1)
    .overlay(alignment: .leading) {
      if editable && (hovered || selected) && block.span >= 34 {
        if clipped == 0 { handle(.leading) }
        if showsEnd {
          handle(.trailing).offset(x: block.span - clipped - 10)
        }
      }
    }
    .haruHover(id: block.id) { hovered = $0 }
    .offset(x: clipped)
    #if os(iOS)
    .sheet(isPresented: $properties) {
      TaskDetailsSidebarContent(w: w).presentationDetents([.medium, .large]).haruTooltipHost()
    }
    #endif
    .haruTooltip(tooltip)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(tooltip.nativeHelp)
    .accessibilityValue(closed ? "Completed" : "Open")
    .accessibilityAction(.default, select)
    .accessibilityAction(named: "Open details", open)
    .accessibilityActions {
      if let task {
        Button(closed ? "Reopen" : "Complete") { w.toggle(task) }
        Button("Change schedule") { w.present(.schedule, [task]) }
        if task.scheduledStart != nil {
          Button("Move one day earlier") { w.editSchedule([task], edge: .move, days: -1) }
          Button("Move one day later") { w.editSchedule([task], edge: .move, days: 1) }
          Button("Remove schedule") { w.change([task], "schedule") }
        }
      }
    }
    .haruContextMenu {
      if let task {
        TaskContextMenu(w: w, row: task,
          targets: w.selection.contains(task.id) ? w.visible.filter { w.selection.contains($0.id) } : [task],
          isSelected: selected, onOpen: open, onToggleSelection: { w.toggleSelection(task.id) })
        if task.taskDate?.end != nil {
          HaruButton("Extend by one day", systemImage: "arrow.right.to.line") {
            w.editSchedule([task], edge: .trailing, days: 1)
          }
        }
      } else { HaruButton("Open project", action: open) }
    }
  }

  private func handle(_ edge: ScheduleEdit.Edge) -> some View {
    Capsule().fill(.secondary).frame(width: 2, height: 13)
      .frame(width: 8, height: 28).contentShape(Rectangle())
      .overlay {
        ScheduleTracking(mode: .horizontal) { drag(edge, $0, $1) }
      }
  }
}
#endif
