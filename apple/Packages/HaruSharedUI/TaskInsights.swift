#if TASKS
#if os(macOS)
import AppKit
final class TaskTrendChart: NSView {
  let info: ProjectInsights
  init(_ info: ProjectInsights) {
    self.info = info
    super.init(frame: .zero)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
    setAccessibilityLabel(info.weeks.map { "\($0.start.formatted(date: .abbreviated, time: .omitted)), \($0.count) completed, \($0.added) added" }.joined(separator: ". "))
  }
  required init?(coder: NSCoder) { nil }
  override func draw(_ dirtyRect: NSRect) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    context.translateBy(x: 0, y: bounds.height)
    context.scaleBy(x: 1, y: -1)
    drawTrend(info, bounds, context)
  }
}
#else
import UIKit
final class TaskTrendChart: UIView {
  let info: ProjectInsights
  init(_ info: ProjectInsights) {
    self.info = info
    super.init(frame: .zero)
    backgroundColor = .clear
    isAccessibilityElement = true
    accessibilityLabel = info.weeks.map { "\($0.start.formatted(date: .abbreviated, time: .omitted)), \($0.count) completed, \($0.added) added" }.joined(separator: ". ")
  }
  required init?(coder: NSCoder) { nil }
  override func draw(_ rect: CGRect) {
    if let context = UIGraphicsGetCurrentContext() { drawTrend(info, bounds, context) }
  }
}
#endif

private func drawTrend(_ info: ProjectInsights, _ bounds: CGRect, _ context: CGContext) {
  let area = bounds.insetBy(dx: 4, dy: 5)
  let maxCount = max(1, info.weeks.map { max($0.added, $0.count) }.max() ?? 0)
  let pitch = area.width / CGFloat(max(1, info.weeks.count))
  let scale = area.height / CGFloat(maxCount)
  let path = CGMutablePath()
  context.setStrokeColor(HaruColors.divider.cgColor)
  for step in 0...4 {
    let y = area.minY + CGFloat(step) * area.height / 4
    context.move(to: CGPoint(x: area.minX, y: y))
    context.addLine(to: CGPoint(x: area.maxX, y: y))
    context.strokePath()
  }
  for (i, week) in info.weeks.enumerated() {
    let x = area.minX + (CGFloat(i) + 0.5) * pitch
    let height = CGFloat(week.count) * scale
    context.setFillColor(Kind.tasks.tint.cgColor)
    context.fill(CGRect(x: x - pitch * 0.32, y: area.maxY - height, width: pitch * 0.64, height: height))
    let point = CGPoint(x: x, y: area.maxY - CGFloat(week.added) * scale)
    if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
    context.setFillColor(HaruColors.statusWaiting.cgColor)
    context.fillEllipse(in: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
  }
  context.setLineWidth(2)
  context.setStrokeColor(HaruColors.statusWaiting.cgColor)
  context.addPath(path)
  context.strokePath()
}

final class TaskInsights: TaskForm {
  init(info: ProjectInsights, stages: [Stage] = Stage.standard) {
    super.init()
    label("Last eight weeks", heading: true)
    append(TaskTrendChart(info), height: 124)
    label("■  Completed       ●  Added")
    label("Open estimates     \(info.workload) min")
    label("No changes in 14 days     \(info.stale)")
    if info.estimate > 0 { label("Estimated / focused    \(info.estimate) / \(Int(info.actual / 60)) min") }
    if let forecast = info.forecast { label("Projected finish    " + forecast.formatted(date: .abbreviated, time: .omitted)) }
    if !info.statusTime.isEmpty {
      label("Time in stage", heading: true)
      for key in info.statusTime.keys.sorted() {
        let name = stages.first { $0.id == key }?.name ?? (UUID(uuidString: key) == nil ? key : "Custom stage")
        label(name + "    " + Duration.seconds(info.statusTime[key] ?? 0).formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated)))
      }
    }
  }
  #if os(macOS)
  required init?(coder: NSCoder) { nil }
  #else
  required init(coder: NSCoder) { fatalError("Programmatic insights") }
  #endif
}
#endif
