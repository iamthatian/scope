#if TASKS
#if os(macOS)
import AppKit
private typealias LineLabel = NSTextField
#else
import UIKit
private typealias LineLabel = UILabel
#endif

/// Native timed habit row with binary toggle or native amount popover editor.
@MainActor final class TimedHabitRow: ScheduleSurface {
  private let w: TaskList
  private let progress: HabitProgress
  private let time: Date
  private let row = CalendarLine.Row(frame: .zero)
  #if os(macOS)
  private var popover: NSPopover?
  override var isFlipped: Bool { true }
  override func layout() { super.layout(); row.frame = bounds }
  #else
  override func layoutSubviews() { super.layoutSubviews(); row.frame = bounds }
  #endif

  init(w: TaskList, progress: HabitProgress, time: Date) {
    self.w = w
    self.progress = progress
    self.time = time
    super.init(frame: .zero)
    addSubview(row)
    configure()
  }
  required init?(coder: NSCoder) { nil }

  private func configure() {
    let checked = progress.binary ? progress.amount > 0 : progress.complete
    let future = Calendar.current.compare(progress.date, to: Date(), toGranularity: .day) == .orderedDescending
    let name = progress.record.name
    let status = CalendarLine.StatusAction(
      label: "\(name), \(progress.date.formatted(date: .abbreviated, time: .omitted)), \(progress.amount), \(progress.summary)",
      symbol: checked ? "checkmark.circle.fill" : future ? "circle.dotted" : "circle",
      tint: checked ? Kind.tasks.tint : HaruColors.textSecondary,
      action: { [weak self] in
        guard let self else { return }
        if self.progress.binary {
          self.w.checkIn(self.progress, amount: self.progress.amount == 0 ? 1 : 0)
        } else {
          self.presentAmountEditor()
        }
      }
    )
    let model = CalendarLine(
      style: .habit,
      name: name,
      status: status,
      statusEnabled: !future && progress.record.habit?.paused != true,
      open: { [weak w = self.w, record = self.progress.record] in w?.openHabit(record) },
      time: time.formatted(date: .omitted, time: .shortened)
    )
    row.apply(model, enabled: !Privacy.shared.locked)
  }

  private func presentAmountEditor() {
    let controller = TaskFormController()
    var entered = String(progress.amount)
    controller.form.label(progress.record.name, heading: true)
    controller.form.label(progress.summary)
    controller.form.text(String(localized: "Amount"), value: entered) { entered = $0 }
    controller.form.button(String(localized: "Save"), primary: true) { [weak self, weak controller] in
      guard let self else { return }
      if let value = Int(entered.trimmingCharacters(in: .whitespacesAndNewlines)), value >= 0 {
        self.w.checkIn(self.progress, amount: value)
      }
      #if os(macOS)
      self.popover?.close()
      self.popover = nil
      #else
      controller?.dismiss(animated: true)
      #endif
    }
    #if os(macOS)
    controller.preferredContentSize = CGSize(width: 240, height: 150)
    let popover = NSPopover()
    popover.behavior = .transient
    popover.contentViewController = controller
    popover.show(relativeTo: bounds, of: self, preferredEdge: .maxY)
    self.popover = popover
    #else
    controller.modalPresentationStyle = .popover
    controller.preferredContentSize = CGSize(width: 260, height: 180)
    if let host = nearestViewController() {
      controller.popoverPresentationController?.sourceView = self
      controller.popoverPresentationController?.sourceRect = bounds
      host.present(controller, animated: true)
    }
    #endif
  }

  #if os(iOS)
  private func nearestViewController() -> UIViewController? {
    var responder: UIResponder? = next
    while let current = responder {
      if let vc = current as? UIViewController { return vc }
      responder = current.next
    }
    return nil
  }
  #endif
}

/// One native layout for a calendar drag source and its floating copy.
/// Time placement, resizing and the landing gap remain with the calendar.
struct CalendarLine {
  enum Style { case month, week, tray, agenda, habit }

  struct StatusAction {
    let label: String
    let symbol: String
    let tint: HaruColors.Native
    var action: (() -> Void)?
  }

  let style: Style
  let name: String
  var current = false
  var due = false
  var status: StatusAction?
  var statusView: ScheduleSurface?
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
    private var checkButton: CalendarCommandButton?
    private var customStatus: ScheduleSurface?
    private var scheduleButton: CalendarCommandButton?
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
      #if os(macOS)
      clock.textColor = HaruColors.textSecondary
      #else
      clock.textColor = HaruColors.textSecondary
      #endif
    }
    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: CGSize {
      CGSize(width: 160, height: model?.height ?? 28)
    }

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
        text.textColor = tray ? HaruColors.textPrimary : HaruColors.textSecondary
        #else
        text.text = value.name
        text.textColor = tray ? HaruColors.textPrimary : HaruColors.textSecondary
        #endif
      }

      customStatus?.removeFromSuperview()
      customStatus = nil
      checkButton?.removeFromSuperview()
      checkButton = nil

      if let statusView = value.statusView {
        customStatus = statusView
        addSubview(statusView)
      } else {
        // An unscheduled row has a decorative circle, never a completion action.
        let state = tray
          ? StatusAction(label: "", symbol: "circle", tint: HaruColors.textSecondary, action: nil)
          : value.status
        if let state {
          let button = CalendarCommandButton(state.label, symbol: state.symbol) {
            state.action?()
          }
          button.color(state.tint)
          button.isEnabled = !tray && enabled && value.statusEnabled && state.action != nil
          let symbolSize: CGFloat = (tray || value.style == .week) ? 10 : 15
          #if os(macOS)
          button.setAccessibilityElement(!tray)
          button.setAccessibilityHelp(value.hint)
          button.toolTip = tray ? nil : state.label
          button.image = button.image?.withSymbolConfiguration(.init(pointSize: symbolSize, weight: .regular))
          #else
          button.isAccessibilityElement = !tray
          button.accessibilityHint = value.hint
          button.isUserInteractionEnabled = !tray && enabled && value.statusEnabled && state.action != nil
          button.setPreferredSymbolConfiguration(.init(pointSize: symbolSize), forImageIn: .normal)
          #endif
          checkButton = button
          addSubview(button)
        }
      }

      scheduleButton?.removeFromSuperview()
      scheduleButton = nil
      if let block = value.block {
        let label = tray ? String(localized: "Schedule time block") : String(localized: "Block time")
        let button = CalendarCommandButton(label, symbol: "calendar.badge.plus", invoke: block)
        button.color(value.current ? Kind.tasks.tint : HaruColors.textSecondary)
        button.isEnabled = enabled
        #if os(macOS)
        button.toolTip = label
        button.image = button.image?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        #else
        button.setPreferredSymbolConfiguration(.init(pointSize: 11), forImageIn: .normal)
        #endif
        scheduleButton = button
        addSubview(button)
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
      if model.style == .agenda { right -= 32 }
      #endif

      if let statusControl = customStatus ?? checkButton, !statusControl.isHidden {
        let size = min(h, compact ? 16 : tray ? 10 : target)
        statusControl.frame = rect(left, size, size)
        left += size + (compact ? 4 : tray ? 6 : 8)
      }
      if let scheduleButton, !scheduleButton.isHidden {
        let size = min(h, target)
        right -= size
        scheduleButton.frame = rect(right, size, size)
        right -= 4
      }
      if !clock.isHidden {
        let width = min(ceil(clock.intrinsicContentSize.width), max(0, (right - left) / 2))
        right -= width
        clock.frame = rect(right, width, min(h, ceil(clock.intrinsicContentSize.height)))
        right -= 6
      }
      let room = max(0, right - left)
      if !text.isHidden {
        text.frame = rect(left, room, min(h, ceil(text.intrinsicContentSize.height)))
      }
      if let action, !action.isHidden {
        action.frame = rect(left, compact ? room : min(room, titleWidth), h)
      }
    }
  }
}
#endif
