#if TASKS
import SwiftUI
#if os(macOS)
import AppKit
private typealias LineColor = NSColor
private typealias LineLabel = NSTextField
#else
import UIKit
private typealias LineColor = UIColor
private typealias LineLabel = UILabel
#endif

struct TimedHabitLine: View {
  @ObservedObject var w: TaskList
  let progress: HabitProgress
  let time: Date
  @SwiftUI.State private var editing = false

  var body: some View {
    let checked = progress.binary ? progress.amount > 0 : progress.complete
    let future = Calendar.current.compare(progress.date, to: Date(), toGranularity: .day) == .orderedDescending
    let name = progress.record.name
    let state = NativeChoice(label: "\(name), \(progress.date.formatted(date: .abbreviated, time: .omitted)), \(progress.amount), \(progress.summary)",
      title: "", symbol: checked ? "checkmark.circle.fill" : future ? "circle.dotted" : "circle",
      tint: checked ? Kind.tasks.tint : .secondary, action: {
        if progress.binary { w.checkIn(progress, amount: progress.amount == 0 ? 1 : 0) }
        else { editing = true }
      })
    CalendarLine(style: .habit, name: name, status: state,
      statusEnabled: !future && progress.record.habit?.paused != true,
      open: { w.openHabit(progress.record) }, time: time.formatted(date: .omitted, time: .shortened))
      .haruAnchoredPopover(id: "habit-amount-\(progress.id)", isPresented: $editing) {
        HabitAmountEditor(w: w, progress: progress, editing: $editing)
      }
  }
}

/// One native layout for a calendar drag source and its floating copy.
/// Time placement, resizing and the landing gap remain with the calendar.
struct CalendarLine {
  enum Style { case month, week, tray, agenda, habit }
  let style: Style
  let name: String
  var current = false
  var due = false
  var status: NativeChoice?
  var statusEnabled = true
  var hint: String?
  var open: (() -> Void)?
  var block: (() -> Void)?
  var time: String?

  private var title: AgendaTitle {
    AgendaTitle(name: name, current: current, due: due, size: style == .week ? 11 : 12.5, open: open ?? {})
  }

  var height: CGFloat {
    switch style {
    case .month: 13
    case .week: 22
    case .tray: 25
    case .habit: 30
    case .agenda:
      #if os(macOS)
      28
      #else
      40
      #endif
    }
  }

  @MainActor final class Row: ScheduleSurface {
    private let text = LineLabel()
    private let clock = LineLabel()
    private var action: AgendaTitle.Control?
    private var check: NativeChoice.Button?
    private var schedule: NativeChoice.Button?
    private var model: CalendarLine?
    private var titleWidth: CGFloat = 0
    #if os(macOS)
    override var isFlipped: Bool { true }
    override func layout() { super.layout(); place(rtl: userInterfaceLayoutDirection == .rightToLeft) }
    #else
    override func layoutSubviews() { super.layoutSubviews(); place(rtl: effectiveUserInterfaceLayoutDirection == .rightToLeft) }
    #endif

    override init(frame: CGRect) {
      super.init(frame: frame)
      for label in [text, clock] {
        #if os(macOS)
        label.isEditable = false
        label.isSelectable = false
        label.isBordered = false
        label.drawsBackground = false
        label.maximumNumberOfLines = 1
        #endif
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
      }
      clock.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    }
    required init?(coder: NSCoder) { nil }

    func apply(_ value: CalendarLine, enabled: Bool) {
      model = value
      let tray = value.style == .tray
      text.isHidden = value.open != nil
      action?.isHidden = !text.isHidden
      clock.isHidden = value.time == nil
      if text.isHidden {
        let button = action ?? value.title.makeControl()
        if action == nil { action = button; addSubview(button) }
        value.title.configure(button, enabled: enabled)
        titleWidth = value.title.width(button)
        #if os(macOS)
        button.toolTip = value.name
        #endif
      } else {
        text.font = .systemFont(ofSize: tray ? 12 : 10)
        #if os(macOS)
        text.stringValue = value.name
        text.textColor = tray ? .labelColor : .secondaryLabelColor
        #else
        text.text = value.name
        text.textColor = tray ? .label : .secondaryLabel
        #endif
      }
      // An unscheduled row has a decorative circle, never a completion action.
      let state = tray ? NativeChoice(label: "", title: "", symbol: "circle", tint: .secondary) : value.status
      check?.isHidden = state == nil
      if let state {
        let button = check ?? state.makeButton()
        if check == nil { check = button; addSubview(button) }
        state.configure(button, enabled: !tray && enabled && value.statusEnabled)
        #if os(macOS)
        button.setAccessibilityElement(!tray)
        button.setAccessibilityHelp(value.hint)
        button.toolTip = state.label
        if tray || value.style == .week {
          button.image = button.image?.withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
        }
        #else
        button.isAccessibilityElement = !tray
        button.accessibilityHint = value.hint
        button.isUserInteractionEnabled = !tray
        button.configuration?.contentInsets = .zero
        button.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: tray || value.style == .week ? 10 : 15)
        #endif
      }
      schedule?.isHidden = value.block == nil
      if let block = value.block {
        let label = tray ? String(localized: "Schedule time block") : String(localized: "Block time")
        let choice = NativeChoice(label: label, title: "", symbol: "calendar.badge.plus",
          tint: value.current ? Kind.tasks.tint : .secondary, action: block)
        let button = schedule ?? choice.makeButton()
        if schedule == nil { schedule = button; addSubview(button) }
        choice.configure(button, enabled: enabled)
        #if os(macOS)
        button.toolTip = label
        #else
        button.configuration?.contentInsets = .zero
        button.configuration?.preferredSymbolConfigurationForImage = .init(pointSize: 11)
        #endif
      }
      #if os(macOS)
      clock.stringValue = value.time ?? ""
      needsLayout = true
      #else
      clock.text = value.time
      setNeedsLayout()
      #endif
    }

    private func place(rtl: Bool) {
      guard let model else { return }
      let w = bounds.width, h = bounds.height
      let compact = model.style == .week
      let tray = model.style == .tray
      let inset: CGFloat = model.style == .month ? 0 : compact ? 4 : tray ? 8 : 6
      var left = inset, right = w - inset
      func rect(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(x: rtl ? w - x - width : x, y: (h - height) / 2, width: max(0, width), height: height)
      }
      #if os(macOS)
      let target: CGFloat = 20
      #else
      let target: CGFloat = 32
      if model.style == .agenda && CalendarDragSurfaceMode.enabled { right -= 32 }
      #endif
      if let check, !check.isHidden {
        let size = min(h, compact ? 16 : tray ? 10 : target)
        check.frame = rect(left, size, size)
        left += size + (compact ? 4 : tray ? 6 : 8)
      }
      if let schedule, !schedule.isHidden {
        let size = min(h, target)
        right -= size
        schedule.frame = rect(right, size, size)
        right -= 4
      }
      if !clock.isHidden {
        let width = min(ceil(clock.intrinsicContentSize.width), max(0, (right - left) / 2))
        right -= width
        clock.frame = rect(right, width, min(h, ceil(clock.intrinsicContentSize.height)))
        right -= 6
      }
      let room = max(0, right - left)
      if !text.isHidden { text.frame = rect(left, room, min(h, ceil(text.intrinsicContentSize.height))) }
      if let action, !action.isHidden {
        action.frame = rect(left, compact ? room : min(room, titleWidth), h)
      }
    }
  }

  func measure(_ proposal: ProposedViewSize) -> CGSize {
    let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 160
    return CGSize(width: width, height: style == .habit ? max(height, proposal.height.flatMap { $0.isFinite ? $0 : nil } ?? 0) : height)
  }
}

#if os(macOS)
extension CalendarLine: NSViewRepresentable {
  func makeNSView(context: Context) -> Row { Row(frame: .zero) }
  func updateNSView(_ view: Row, context: Context) { view.apply(self, enabled: context.environment.isEnabled) }
  func sizeThatFits(_ proposal: ProposedViewSize, nsView: Row, context: Context) -> CGSize? { measure(proposal) }
}
#else
extension CalendarLine: UIViewRepresentable {
  func makeUIView(context: Context) -> Row { Row(frame: .zero) }
  func updateUIView(_ view: Row, context: Context) { view.apply(self, enabled: context.environment.isEnabled) }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Row, context: Context) -> CGSize? { measure(proposal) }
}
#endif
#endif
