#if TASKS
import SwiftUI

// Keep the grid origin fixed. An overlapping group shares the space to the
// right of the time ruler, including while a block is being previewed.
struct HourColumns: Layout {
  struct Interval: LayoutValueKey {
    static let defaultValue: CGRect? = nil
  }

  struct Identity: LayoutValueKey {
    static let defaultValue: String? = nil
  }

  // Owned by one calendar panel. Remember only actual overlaps from the
  // last placement, never a measurement pass or a saved calendar record.
  final class History {
    var previous: [String: Int] = [:]
  }
  let history: History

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

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    proposal.replacingUnspecifiedDimensions(by: CGSize(width: 300, height: 24 * 52))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    let rects = subviews.map { $0[Interval.self] ?? .null }
    let lanes = Self.columns(rects, ids: subviews.map { $0[Identity.self] }, history: history)
    for i in subviews.indices {
      let rect = rects[i]
      guard !rect.isNull else {
        subviews[i].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        continue
      }
      let lane = lanes[i]
      let pitch = max(0, bounds.width - 42) / CGFloat(lane.count)
      let origin = CGPoint(x: bounds.minX + 42 + pitch * CGFloat(lane.index), y: bounds.minY + rect.minY)
      subviews[i].place(at: origin, proposal: ProposedViewSize(width: max(0, pitch - 4), height: rect.height))
    }
  }
}

extension View {
  @MainActor @ViewBuilder func hourPosition(_ y: CGFloat, _ height: CGFloat, key: Int, id: String? = nil, hidden: Bool = false) -> some View {
    if CalendarDragSurfaceMode.enabled {
      opacity(hidden ? 0 : 1).allowsHitTesting(!hidden)
        .layoutValue(key: HourColumns.Identity.self, value: id)
        .layoutValue(key: HourColumns.Interval.self,
          value: hidden ? nil : CGRect(x: CGFloat(key), y: y, width: 1, height: height))
    } else {
      padding(.leading, 42).padding(.trailing, 4).offset(y: y)
    }
  }

  @MainActor @ViewBuilder func calendarLanding(_ enabled: Bool, id: UUID, moving: Bool = false, spacing: CGFloat = 0) -> some View {
    if CalendarDragSurfaceMode.enabled {
      modifier(LandingRow(id: id, enabled: enabled, moving: moving, spacing: spacing))
    } else { self }
  }
}

private struct LandingRow: ViewModifier {
  let id: UUID
  let enabled: Bool
  let moving: Bool
  let spacing: CGFloat
  @ObservedObject private var landing = LandingVisibility.shared
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  func body(content: Content) -> some View {
    // Keep the native drag source alive while reclaiming its entire stack pitch.
    let collapsed = moving && !enabled && !landing.returning.contains(id.uuidString)
    let hidden = enabled || moving || landing.ids.contains(id.uuidString)
    content.opacity(hidden ? 0 : 1)
      .animation(nil, value: hidden)
      .accessibilityHidden(hidden)
      .overlay { if enabled { CalendarSlot() } }
      .padding(.bottom, spacing)
      .frame(height: collapsed ? 0 : nil)
      .clipped()
      .modifier(RowDisplacement())
      .transition(.identity)
  }
}

// Measure outside the visual offset so movement never changes the next
// measurement. The native target immediately occupies the new layout slot.
private struct RowDisplacement: ViewModifier {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @SwiftUI.State private var initialY: CGFloat?
  @SwiftUI.State private var displacement: CGFloat = 0

  func body(content: Content) -> some View {
    content
      .modifier(AnimatedShift(target: displacement, animatableData: displacement))
      .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: displacement)
      .frame(maxWidth: .infinity, alignment: .leading)

      .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("calendarRows")).minY } action: { y in
        if let initialY { displacement = y - initialY }
        else { initialY = y }
      }
  }
}

private struct AnimatedShift: ViewModifier, Animatable {
  let target: CGFloat
  var animatableData: CGFloat
  func body(content: Content) -> some View {
    content.offset(y: animatableData - target).transaction { $0.animation = nil }
  }
}

struct CalendarSlot: View {
  var body: some View {
    RoundedRectangle(cornerRadius: DragDropTuning.previewCornerRadius)
      .fill(Kind.tasks.tint.opacity(0.075))
      .background(Landing())
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .transaction { $0.disablesAnimations = true; $0.animation = nil }
  }
}

struct Landing {
  @MainActor func make() -> MarkerView {
    let view = Region.Marker()
    Regions.shared.landings.add(view)
    return view
  }
}
#if os(macOS)
extension Landing: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView { make() }
  func updateNSView(_ view: NSView, context: Context) {}
}
#else
extension Landing: UIViewRepresentable {
  func makeUIView(context: Context) -> UIView { let view = make(); view.isUserInteractionEnabled = false; return view }
  func updateUIView(_ view: UIView, context: Context) {}
}
#endif

// Date-only rows have their own local order. A drag here has no schedule payload.
struct DueRows: View {
  let tasks: [Todo]
  let row: (Todo) -> AnyView
  @SwiftUI.State private var order: [UUID] = []
  @SwiftUI.State private var hover: [UUID]?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    let ids = tasks.map(\.id)
    let base = order.filter(ids.contains) + ids.filter { !order.contains($0) }
    let displayed = hover ?? base
    // Match the original untimed stack so the 00:00 origin never moves.
    let spacing: CGFloat = 4
    VStack(spacing: spacing) {
      ForEach(displayed, id: \.self) { id in
        if let task = tasks.first(where: { $0.id == id }) {
          row(task)
            .calendarLanding(hover != nil && Regions.shared.dueID == id, id: id)
        }
      }
    }
    .frame(maxWidth: .infinity)
    .coordinateSpace(name: "calendarRows")
    .background(Region(handler: SpatialStringDropDelegate(
      onEntered: { _ in },
      onUpdated: { point in
        guard let id = Regions.shared.dueID, base.contains(id) else { return .forbidden }
        var next = base.filter { $0 != id }
        guard let height = Regions.shared.current?.bounds.height, height > 0 else { return .forbidden }
        let pitch = (height + spacing) / CGFloat(base.count)
        let slot = Int((point.y + spacing / 2) / pitch)
        next.insert(id, at: min(next.count, max(0, slot)))
        if hover != next { hover = next }
        return .move
      }, onExited: { hover = nil },
      onPerform: { _, _ in
        guard let hover else { return false }
        order = hover
        return true
      }), dueOnly: true))
  }
}

extension View {
  @MainActor @ViewBuilder func calendarDateAction(_ task: Todo, in w: TaskList) -> some View {
    #if os(iOS)
    if CalendarDragSurfaceMode.enabled {
      // A context menu competes with UIDragInteraction for the same long press.
      overlay(alignment: .trailing) {
        CalendarDateButton(task: task, w: w)
      }
    } else {
      haruContextMenu { Button("Due date") { w.present(.schedule, [task]) } }
    }
    #else
    haruContextMenu { Button("Due date") { w.present(.schedule, [task]) } }
    #endif
  }
}

#if os(iOS)
private struct CalendarDateButton: View {
  let task: Todo
  let w: TaskList
  @SwiftUI.State private var showing = false
  var body: some View {
    TaskRowSymbol(name: "calendar", label: "Due date", size: 13, tint: .secondary,
      minimum: CGSize(width: 32, height: 28)) { showing = true }
      .popover(isPresented: $showing) {
        TaskDateEditor(task.taskDate) { value in
          showing = false
          if let current = w.item(task.id) {
            _ = w.change([current], "schedule", value.map(TaskValue.taskDate))
          }
        }.padding()
      }
  }
}
#endif
#endif
