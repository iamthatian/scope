#if TASKS && os(macOS)
import SwiftUI
import AppKit

struct AppKitHabitRow: NSViewRepresentable {
  let w: TaskList
  let record: CollectionRecord
  enum Style {
    case grid([Date], HabitIndex)
    case history(String, Int)
    case agenda(HabitProgress)
  }
  let style: Style
  func makeNSView(context: Context) -> HabitLine { HabitLine() }
  func updateNSView(_ line: HabitLine, context: Context) { line.update(w, record, style) }
}

/// The list, calendar and tracker share the same check-in button, drag payload
/// and menu. Only an open editor or context menu needs a hosting controller.
final class HabitLine: NSView, NSPopoverDelegate {
  private weak var model: TaskList?
  private var record: CollectionRecord?
  private var panel: NSPopover?
  private var tracking: NSTrackingArea?
  private var hover = false { didSet { needsDisplay = true } }
  override var isFlipped: Bool { true }
  private let name = HabitNameButton()
  private var checks: [NSButton] = []
  private var values: [HabitProgress?] = []
  private let leading = NSTextField(labelWithString: "")
  private let trailing = NSTextField(labelWithString: "")
  private var grid = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    name.target = self
    name.action = #selector(open)
    name.menuAction = { [weak self] point in self?.menu(at: point) }
    addSubview(name)
    leading.textColor = .secondaryLabelColor
    trailing.alignment = .right
    addSubview(leading)
    addSubview(trailing)
  }
  required init?(coder: NSCoder) { nil }

  func update(_ w: TaskList, _ item: CollectionRecord, _ style: AppKitHabitRow.Style) {
    if item.id != record?.id { panel?.close() }
    model = w
    record = item
    name.title = item.name
    name.image = item.habit?.paused == true ? NSImage(systemSymbolName: "pause", accessibilityDescription: "Paused") : nil
    name.imagePosition = .imageTrailing
    name.setAccessibilityLabel(item.name)
    name.payload = "haru-habit|" + item.id
    grid = false
    leading.stringValue = ""
    trailing.stringValue = ""
    trailing.textColor = .secondaryLabelColor
    trailing.font = .systemFont(ofSize: 12)
    switch style {
    case .grid(let dates, let index):
      grid = true
      values = dates.map { index.progress(item, on: $0) }
      if dates.count == 7, let last = dates.last {
        let goal = item.habit?.goal(on: HabitGoal.dayKey(last))
        trailing.stringValue = goal?.schedule == .weekly ? values[6]?.summary ?? "" : goal?.label ?? ""
        trailing.font = .systemFont(ofSize: 10)
      }
    case .history(let day, let amount):
      values = []
      leading.stringValue = HabitGoal.localDate(day)?.formatted(date: .long, time: .omitted) ?? ""
      trailing.textColor = .labelColor
      trailing.font = .systemFont(ofSize: 13)
      trailing.stringValue = item.habit?.goal(on: day)?.unit == .minutes ? "\(amount) min" : amount.formatted()
    case .agenda(let progress):
      values = [progress]
      name.payload += "|" + HabitGoal.dayKey(progress.date)
      var details = [String]()
      if let time = progress.plannedTime { details.append(time.formatted(date: .omitted, time: .shortened)) }
      if w.scope == .upcoming && w.filter.grouping != nil {
        details.append(progress.date.formatted(.dateTime.weekday().month().day()))
      }
      if !progress.binary || progress.goal.schedule == .weekly { details.append(progress.summary) }
      trailing.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
      trailing.stringValue = details.joined(separator: "  ")
    }
    while checks.count > values.count { checks.removeLast().removeFromSuperview() }
    for (i, value) in values.enumerated() {
      if checks.count == i {
        let check = NSButton(title: "", target: self, action: #selector(checkIn(_:)))
        check.tag = i
        check.isBordered = false
        checks.append(check)
        addSubview(check)
      }
      let button = checks[i]
      button.image = nil
      button.title = ""
      button.setAccessibilityValue(nil)
      button.contentTintColor = .secondaryLabelColor
      guard let value else {
        button.title = "–"
        button.imagePosition = .noImage
        button.setAccessibilityLabel("Not scheduled")
        button.isEnabled = false
        continue
      }
      let future = Calendar.current.compare(value.date, to: .now, toGranularity: .day) == .orderedDescending
      let checked = grid || value.binary ? value.amount > 0 : value.complete
      button.isEnabled = !future && item.habit?.paused != true
      button.contentTintColor = checked ? boardColor(Kind.tasks.tint) : .secondaryLabelColor
      button.setAccessibilityLabel(item.name + ", " + value.date.formatted(date: .abbreviated, time: .omitted))
      button.setAccessibilityValue("\(value.amount), \(value.summary)")
      if grid && !value.binary && checked {
        button.imagePosition = .noImage
        button.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        button.title = value.amount.formatted()
      } else {
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: checked ? "checkmark.circle.fill" : future ? "circle.dotted" : "circle",
          accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
      }
    }
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let y = bounds.midY - 15
    var left: CGFloat = 10, right = bounds.width - 10
    if !leading.stringValue.isEmpty {
      leading.sizeToFit()
      leading.frame.origin = CGPoint(x: left, y: bounds.midY - leading.frame.height/2)
      left += leading.frame.width + 8
    }
    leading.isHidden = leading.stringValue.isEmpty
    trailing.isHidden = trailing.stringValue.isEmpty
    if !trailing.isHidden || (grid && checks.count == 7) {
      trailing.sizeToFit()
      let width = grid ? 116 : min(trailing.frame.width, max(0, right - left - 70))
      right -= width
      trailing.frame = CGRect(x: right, y: bounds.midY - trailing.frame.height/2, width: width, height: trailing.frame.height)
      if !grid { right -= 8 }
    }
    if grid {
      right -= CGFloat(checks.count) * 42
      for (i, check) in checks.enumerated() {
        check.frame = CGRect(x: right + CGFloat(i) * 42 + 9, y: y, width: 24, height: 30)
      }
    } else if let check = checks.first {
      check.frame = CGRect(x: left, y: y, width: 24, height: 30)
      left += 32
    }
    name.frame = CGRect(x: left, y: y, width: max(0, right - left), height: 30)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self, userInfo: nil)
    tracking = area
    addTrackingArea(area)
  }
  override func mouseEntered(with event: NSEvent) { hover = true }
  override func mouseExited(with event: NSEvent) { hover = false }
  override func draw(_ dirtyRect: NSRect) {
    if hover && !checks.isEmpty {
      NSColor.labelColor.withAlphaComponent(0.03).setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 7, yRadius: 7).fill()
    }
  }

  @objc private func open() { if let record { model?.openHabit(record) } }
  @objc private func checkIn(_ sender: NSButton) {
    guard let model, values.indices.contains(sender.tag), let value = values[sender.tag] else { return }
    if value.binary { model.checkIn(value, amount: value.amount == 0 ? 1 : 0); return }
    present(sender.frame) { binding in HabitAmountEditor(w: model, progress: value, editing: binding) }
  }
  private func menu(at point: CGPoint) {
    guard let model, let record else { return }
    present(CGRect(origin: point, size: CGSize(width: 1, height: 1))) { binding in
      HaruActionList(close: { binding.wrappedValue = false }) { HabitMenu(w: model, record: record) }
        .background(HaruColors.surfacePopover).haruTooltipHost()
    }
  }
  private func present<Content: View>(_ rect: CGRect, @ViewBuilder content: (Binding<Bool>) -> Content) {
    panel?.close()
    let popup = NSPopover()
    popup.behavior = .transient
    popup.delegate = self
    let binding = Binding<Bool>(get: { true }, set: { [weak popup] visible in if !visible { popup?.close() } })
    let controller = NSHostingController(rootView: content(binding))
    controller.sizingOptions = [.preferredContentSize]
    popup.contentViewController = controller
    popup.contentSize = controller.view.fittingSize
    panel = popup
    popup.show(relativeTo: rect, of: self, preferredEdge: .maxY)
  }
  func popoverDidClose(_ notification: Notification) {
    if notification.object as? NSPopover === panel { panel = nil }
  }
}

private final class HabitNameButton: NSButton, NSDraggingSource {
  var menuAction: ((CGPoint) -> Void)?
  var payload = ""
  private var down: NSEvent?
  init() {
    super.init(frame: .zero)
    alignment = .left
    isBordered = false
    font = .systemFont(ofSize: 14)
    lineBreakMode = .byTruncatingTail
  }
  required init?(coder: NSCoder) { nil }
  override func rightMouseDown(with event: NSEvent) {
    menuAction?(superview?.convert(event.locationInWindow, from: nil) ?? .zero)
  }
  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.control) { rightMouseDown(with: event); return }
    down = event
    highlight(true)
  }
  override func mouseUp(with event: NSEvent) {
    defer { down = nil; highlight(false) }
    if down != nil && bounds.contains(convert(event.locationInWindow, from: nil)) { performClick(nil) }
  }
  override func mouseDragged(with event: NSEvent) {
    guard let down, hypot(event.locationInWindow.x - down.locationInWindow.x,
      event.locationInWindow.y - down.locationInWindow.y) > 4 else { return }
    self.down = nil
    highlight(false)
    let item = NSDraggingItem(pasteboardWriter: payload as NSString)
    let image = NSImage(size: bounds.size)
    image.lockFocus()
    (title as NSString).draw(at: CGPoint(x: 0, y: 6), withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.labelColor])
    image.unlockFocus()
    item.setDraggingFrame(bounds, contents: image)
    beginDraggingSession(with: [item], event: down, source: self)
  }
  func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
    context == .withinApplication ? .move : .copy
  }
}
#endif
