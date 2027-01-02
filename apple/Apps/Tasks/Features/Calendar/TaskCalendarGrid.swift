#if TASKS
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Native multi-column grid bounded to a single month or year.
/// Reuses keyed native views for dates that survive selection, drop preview, or calendar refresh.
@MainActor final class TaskCalendarGrid: ScheduleSurface {
  enum Key: Hashable {
    case weekday(Int)
    case date(Date)
  }

  struct Item {
    let key: Key
    let slot: Int
    let view: ScheduleSurface
    let height: CGFloat
  }

  private var views = [Key: ScheduleSurface]()
  private var slots = [(slot: Int, view: ScheduleSurface, height: CGFloat)]()
  private var columns = 1
  private var gap = CGSize.zero
  private var measured: CGSize?
  private var frames = [CGRect]()

  #if os(macOS)
  override var isFlipped: Bool { true }
  override func layout() { super.layout(); placeCells() }
  private var rtl: Bool { userInterfaceLayoutDirection == .rightToLeft }
  #else
  override func layoutSubviews() { super.layoutSubviews(); placeCells() }
  private var rtl: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
  #endif

  func configure(
    dates: [Date],
    columns: Int,
    columnSpacing: CGFloat,
    rowSpacing: CGFloat,
    leading: Int = 0,
    weekday: ((Int) -> (ScheduleSurface, CGFloat))? = nil,
    cell: (Date, ScheduleSurface?) -> (ScheduleSurface, CGFloat)
  ) {
    self.columns = max(1, columns)
    self.gap = CGSize(width: columnSpacing, height: rowSpacing)
    var items = [Item]()
    if let weekday {
      for column in 0..<self.columns {
        let (surface, height) = weekday(column)
        items.append(Item(key: .weekday(column), slot: column, view: surface, height: height))
      }
    }
    let start = items.count + leading
    for (index, date) in dates.enumerated() {
      let existing = views[.date(date)]
      let (surface, height) = cell(date, existing)
      items.append(Item(key: .date(date), slot: start + index, view: surface, height: height))
    }

    let keys = Set(items.map(\.key))
    for key in views.keys where !keys.contains(key) {
      views.removeValue(forKey: key)?.removeFromSuperview()
    }
    slots = items.map { item in
      if let previous = views[item.key], previous !== item.view {
        previous.removeFromSuperview()
      }
      if item.view.superview !== self {
        addSubview(item.view)
      }
      views[item.key] = item.view
      return (item.slot, item.view, item.height)
    }
    measured = nil
    #if os(macOS)
    needsLayout = true
    #else
    setNeedsLayout()
    #endif
  }

  func measure(_ width: CGFloat) -> CGSize {
    guard width.isFinite, width > 0 else { return .zero }
    if let measured, measured.width == width { return measured }
    let cellWidth = max(1, (width - CGFloat(columns - 1) * gap.width) / CGFloat(columns))
    let maxSlot = slots.map(\.slot).max() ?? 0
    var heights = [CGFloat](repeating: 0, count: maxSlot / columns + 1)
    frames = slots.map { slot, _, height in
      let column = rtl ? columns - 1 - slot % columns : slot % columns
      let row = slot / columns
      heights[row] = max(heights[row], ceil(height))
      return CGRect(x: CGFloat(column) * (cellWidth + gap.width), y: 0, width: cellWidth, height: ceil(height))
    }
    var y: CGFloat = 0
    let origins = heights.map { height in
      defer { y += height + gap.height }
      return y
    }
    for (index, entry) in slots.enumerated() {
      let row = entry.slot / columns
      frames[index].origin.y = origins[row] + (heights[row] - frames[index].height) / 2
    }
    let totalHeight = max(0, y - gap.height)
    measured = CGSize(width: width, height: totalHeight)
    return CGSize(width: width, height: totalHeight)
  }

  private func placeCells() {
    guard bounds.width > 0 else { return }
    _ = measure(bounds.width)
    for (entry, frame) in zip(slots, frames) where entry.view.frame != frame {
      entry.view.frame = frame
    }
  }
}

final class CalendarGridController: TaskViewportBase {
  let grid = TaskCalendarGrid(frame: .zero)

  #if os(macOS)
  override func loadView() { view = grid }
  #else
  override func loadView() { view = grid }
  #endif
}
#endif
