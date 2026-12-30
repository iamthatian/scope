#if TASKS
import SwiftUI
#if os(macOS)
import AppKit
private typealias ScheduleColor = NSColor
private typealias ScheduleFont = NSFont
private typealias SchedulePath = NSBezierPath
typealias ScheduleSurface = NSView
#else
import UIKit
private typealias ScheduleColor = UIColor
private typealias ScheduleFont = UIFont
private typealias SchedulePath = UIBezierPath
typealias ScheduleSurface = UIView
#endif

struct ScheduleStatus: View {
  @ObservedObject var w: TaskList
  let task: Todo

  var choice: NativeChoice {
    let state = w.statePresentation(for: task)
    let workflow = state.interaction == .selectWorkflowStatus
    let choices = workflow ? w.availableStages(for: task).map { stage in
      NativeChoice.Item(title: stage.name, symbol: stage.symbol, tint: stage.tint,
                        checked: stage.id == state.stage?.id) {
        if stage.id != state.stage?.id { w.change([task], "stage", .stage(stage)) }
      }
    } : []
    return NativeChoice(label: state.accessibilityLabel, title: "", symbol: state.symbol,
      tint: state.tint, items: choices, action: workflow ? nil : { w.toggle(task) })
  }

  var body: some View {
    let state = w.statePresentation(for: task)
    choice
      .frame(width: target, height: target)
      .disabled(task.trashed || Privacy.shared.locked)
      .accessibilityHint(state.accessibilityHint)
      .haruTooltip(state.tooltip)
  }

  #if os(macOS)
  private let target: CGFloat = 20
  #else
  private let target: CGFloat = 32
  #endif
}

// The tracking surface and drag handles stay in the schedule coordinate
// space. A mark owns its fill, end indicators and clipped title in one view.
struct NativeMark {
  let title: String
  let tint: Color
  let selected: Bool
  let hovered: Bool
  let closed: Bool
  let barWidth: CGFloat?
  let leading: [String]
  let trailing: [String]
  let statusWidth: CGFloat
  let infoWidth: CGFloat
}

final class ScheduleMarkView: ScheduleSurface {
  var mark: NativeMark? {
    didSet {
      #if os(macOS)
      needsDisplay = true
      #else
      setNeedsDisplay()
      #endif
    }
  }

  #if os(macOS)
  override var isFlipped: Bool { true }
  override func hitTest(_ point: CGPoint) -> NSView? { nil }
  private var rtl: Bool { userInterfaceLayoutDirection == .rightToLeft }
  #else
  private var rtl: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }
  #endif

  private func box(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: rtl ? bounds.width - x - width : x, y: bounds.midY - height / 2, width: width, height: height)
  }

  private func pill(_ rect: CGRect) -> SchedulePath {
    #if os(macOS)
    NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
    #else
    UIBezierPath(roundedRect: rect, cornerRadius: 6)
    #endif
  }

  private func icon(_ name: String, x: CGFloat) {
    let color: Color = name == "flag.fill" ? HaruColors.statusWaiting : .primary
    let rect = box(x, 13, 13)
    #if os(macOS)
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(paletteColors: [NSColor(color)]))?
      .draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    #else
    UIImage(systemName: name)?.withTintColor(UIColor(color), renderingMode: .alwaysOriginal).draw(in: rect)
    #endif
  }

  override func draw(_ dirtyRect: CGRect) {
    guard let mark else { return }
    let color = ScheduleColor(mark.tint)
    let highlight = mark.hovered || mark.selected
    if highlight {
      color.withAlphaComponent(0.08).setFill()
      pill(bounds).fill()
    }
    if let width = mark.barWidth {
      color.withAlphaComponent(width < 10 ? 0.55 : highlight ? 0.23 : 0.14).setFill()
      pill(box(0, min(bounds.width, max(4, width)), bounds.height)).fill()
    }
    if mark.selected {
      ScheduleColor(Kind.tasks.tint).withAlphaComponent(0.7).setStroke()
      pill(bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
    }
    var start: CGFloat = 8
    for symbol in mark.leading { icon(symbol, x: start); start += 18 }
    start += mark.statusWidth
    var end = bounds.width - 8
    for symbol in mark.trailing.reversed() { end -= 18; icon(symbol, x: end + 5) }
    end -= mark.infoWidth
    guard end > start else { return }
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    style.alignment = rtl ? .right : .left
    let text = NSAttributedString(string: mark.title, attributes: [
      .font: ScheduleFont.systemFont(ofSize: 13, weight: .medium),
      .foregroundColor: ScheduleColor(Color.primary), .paragraphStyle: style,
      .strikethroughStyle: mark.closed ? NSUnderlineStyle.single.rawValue : 0
    ])
    text.draw(in: box(start, end - start, ceil(text.size().height)))
  }
}

#if os(macOS)
extension NativeMark: NSViewRepresentable {
  func makeNSView(context: Context) -> ScheduleMarkView { ScheduleMarkView() }
  func updateNSView(_ view: ScheduleMarkView, context: Context) { view.mark = self }
}
#else
extension NativeMark: UIViewRepresentable {
  func makeUIView(context: Context) -> ScheduleMarkView {
    let view = ScheduleMarkView()
    view.isOpaque = false
    view.isUserInteractionEnabled = false
    view.contentMode = .redraw
    return view
  }
  func updateUIView(_ view: ScheduleMarkView, context: Context) { view.mark = self }
}
#endif
#endif
