#if TASKS
import SwiftUI

// Bounded to a single month or year. Reuse the hosts for dates that survive
// a selection, drop preview or calendar refresh.
struct TaskCalendarGrid<Cell: View> {
  let dates: [Date]
  let columns: Int
  let columnSpacing: CGFloat
  let rowSpacing: CGFloat
  var leading: Int = 0
  var weekday: ((Int) -> AnyView)? = nil
  @ViewBuilder let cell: (Date) -> Cell

  @MainActor func configure(_ grid: CalendarGridController, environment: EnvironmentValues) {
    var items = [(CalendarGridController.Key, Int, AnyView)]()
    if let weekday {
      for column in 0..<columns { items.append((.weekday(column), column, weekday(column))) }
    }
    let start = items.count + leading
    for (index, date) in dates.enumerated() {
      items.append((.date(date), start + index, AnyView(cell(date))))
    }
    grid.configure(items, columns: columns, gap: CGSize(width: columnSpacing, height: rowSpacing),
                   environment: environment)
  }
}

#if os(macOS)
import AppKit
private final class CalendarGridView: NSView { override var isFlipped: Bool { true } }
private typealias CalendarCellHost = NSHostingController<AnyView>
extension TaskCalendarGrid: NSViewControllerRepresentable {
  func makeNSViewController(context: Context) -> CalendarGridController { CalendarGridController() }
  func updateNSViewController(_ grid: CalendarGridController, context: Context) {
    configure(grid, environment: context.environment)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, nsViewController grid: CalendarGridController, context: Context) -> CGSize? {
    grid.measure(proposal.width)
  }
}
#else
import UIKit
private typealias CalendarCellHost = UIHostingController<AnyView>
extension TaskCalendarGrid: UIViewControllerRepresentable {
  func makeUIViewController(context: Context) -> CalendarGridController { CalendarGridController() }
  func updateUIViewController(_ grid: CalendarGridController, context: Context) {
    configure(grid, environment: context.environment)
  }
  func sizeThatFits(_ proposal: ProposedViewSize, uiViewController grid: CalendarGridController, context: Context) -> CGSize? {
    grid.measure(proposal.width)
  }
}
#endif

final class CalendarGridController: TaskViewportBase {
  enum Key: Hashable { case weekday(Int), date(Date) }
  private var hosts = [Key: CalendarCellHost]()
  private var slots = [(Int, CalendarCellHost)]()
  private var columns = 1
  private var gap = CGSize.zero
  private var rtl = false
  private var measured: CGSize?
  private var frames = [CGRect]()

  #if os(macOS)
  override func loadView() { view = CalendarGridView() }
  override func viewDidLayout() { super.viewDidLayout(); placeCells() }
  #else
  override func loadView() { view = UIView() }
  override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); placeCells() }
  #endif

  func configure(_ items: [(Key, Int, AnyView)], columns: Int, gap: CGSize, environment: EnvironmentValues) {
    self.columns = columns
    self.gap = gap
    rtl = environment.layoutDirection == .rightToLeft
    let keys = Set(items.map { $0.0 })
    for key in hosts.keys where !keys.contains(key) {
      guard let host = hosts.removeValue(forKey: key) else { continue }
      #if os(iOS)
      host.willMove(toParent: nil)
      #endif
      host.view.removeFromSuperview()
      host.removeFromParent()
    }
    slots = items.map { key, index, cell in
      let root = AnyView(cell.fixedSize(horizontal: false, vertical: true).environment(\.self, environment))
      if let host = hosts[key] {
        host.rootView = root
        return (index, host)
      }
      let host = CalendarCellHost(rootView: root)
      host.safeAreaRegions = []
      #if os(macOS)
      host.sizingOptions = []
      #else
      host.view.backgroundColor = .clear
      #endif
      addChild(host)
      view.addSubview(host.view)
      #if os(iOS)
      host.didMove(toParent: self)
      #endif
      hosts[key] = host
      return (index, host)
    }
    measured = nil
    #if os(macOS)
    view.needsLayout = true
    #else
    view.setNeedsLayout()
    #endif
  }

  func measure(_ width: CGFloat?) -> CGSize? {
    guard let width, width.isFinite, width > 0 else { return nil }
    if let measured, measured.width == width { return measured }
    let cellWidth = max(1, (width - CGFloat(columns - 1) * gap.width) / CGFloat(columns))
    var heights = [CGFloat](repeating: 0, count: (slots.last?.0 ?? 0) / columns + 1)
    frames = slots.map { slot, host in
      let column = rtl ? columns - 1 - slot % columns : slot % columns
      let height = ceil(host.sizeThatFits(in: CGSize(width: cellWidth, height: 1)).height)
      heights[slot / columns] = max(heights[slot / columns], height)
      return CGRect(x: CGFloat(column) * (cellWidth + gap.width), y: 0, width: cellWidth, height: height)
    }
    var y: CGFloat = 0
    let origins = heights.map { height in
      defer { y += height + gap.height }
      return y
    }
    for (index, slot) in slots.enumerated() {
      let row = slot.0 / columns
      frames[index].origin.y = origins[row] + (heights[row] - frames[index].height) / 2
    }
    measured = CGSize(width: width, height: y - gap.height)
    return measured
  }

  private func placeCells() {
    guard measure(view.bounds.width) != nil else { return }
    for ((_, host), frame) in zip(slots, frames) where host.view.frame != frame { host.view.frame = frame }
  }
}
#endif
