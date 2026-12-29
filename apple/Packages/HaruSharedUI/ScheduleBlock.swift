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
  let drag: (ScheduleEdit.Edge, DragGesture.Value, Bool) -> Void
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
    let shape = RoundedRectangle(cornerRadius: 6)
    let tooltip = mark.tooltip
    let fill = selected ? Kind.tasks.tint : mark.tint
    let compact = block.width > block.span && Calendar.current.isDate(mark.start, inSameDayAs: mark.last)
    let barWidth = compact ? min(28, block.span - 2) : block.span - clipped - 2
    HStack(spacing: 5) {
      if clipped > 0 { Image(systemName: "chevron.left").font(.caption2) }
      if mark.kind == .deadline {
        Image(systemName: "flag.fill").foregroundStyle(HaruColors.statusWaiting)
      } else if mark.kind == .milestone {
        Image(systemName: "diamond.fill").foregroundStyle(HaruColors.statusWaiting)
      }
      if mark.habitID != nil { Image(systemName: "repeat.circle") }
      if let task { TaskCompletionButton(w: w, row: task) }
      Text(mark.title).font(.system(size: 13, weight: .medium))
        .lineLimit(1).strikethrough(closed).frame(maxWidth: .infinity, alignment: .leading)
      #if os(iOS)
      if selected && task != nil {
        HaruButton("Properties", systemImage: "info.circle") { properties = true }
          .labelStyle(.iconOnly).buttonStyle(.plain)
      }
      #endif
      if mark.warning {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(HaruColors.statusWaiting)
      }
      if !showsEnd && block.span > 80 {
        Image(systemName: "chevron.right").font(.caption2)
      }
    }
    .padding(.horizontal, 8)
    .frame(width: width, height: 28)
    .background(alignment: .leading) {
      if mark.kind != .deadline && mark.kind != .milestone {
        shape.fill(fill.opacity(barWidth < 10 ? 0.55 : hovered || selected ? 0.23 : 0.14))
          .frame(width: min(width, max(4, barWidth)))
      }
    }
    .background(shape.fill(fill.opacity(hovered || selected ? 0.08 : 0)))
    .overlay(shape.strokeBorder(Kind.tasks.tint.opacity(selected ? 0.7 : 0), lineWidth: 1))
    .opacity(closed ? 0.54 : 1)
    .frame(height: pitch)
    .contentShape(Rectangle())
    .onTapGesture(count: 2, perform: open)
    .onTapGesture(perform: select)
    .modifier(ScheduleGesture(enabled: editable, action: { drag(.move, $0, $1) }))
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
    .accessibilityAction(named: "Open details", open)
    .accessibilityActions {
      if let task {
        Button(closed ? "Reopen" : "Complete") { w.toggle(task) }
        Button("Change schedule") { w.present(.schedule, [task]) }
        Button("Change deadline") { w.present(.deadline, [task]) }
        if task.planned != nil {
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
        if task.planned != nil {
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
      #if os(macOS)
      .onHover { inside in
        if inside { NSCursor.resizeLeftRight.set() } else { NSCursor.arrow.set() }
      }
      #endif
      .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("scheduleViewport"))
        .onChanged { drag(edge, $0, false) }.onEnded { drag(edge, $0, true) })
  }
}

struct ScheduleGesture: ViewModifier {
  var enabled = true
  let action: (DragGesture.Value, Bool) -> Void
  func body(content: Content) -> some View {
    #if os(macOS)
    content.gesture(DragGesture(minimumDistance: ScheduleDrag.threshold, coordinateSpace: .named("scheduleViewport"))
      .onChanged { action($0, false) }.onEnded { action($0, true) }, including: enabled ? .all : .subviews)
    #else
    content.simultaneousGesture(LongPressGesture(minimumDuration: 0.32)
      .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named("scheduleViewport")))
      .onChanged { if case .second(true, let value?) = $0 { action(value, false) } }
      .onEnded { if case .second(true, let value?) = $0 { action(value, true) } },
      including: enabled ? .all : .subviews)
    #endif
  }
}
#endif
