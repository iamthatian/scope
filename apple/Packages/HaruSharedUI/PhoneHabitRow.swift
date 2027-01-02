#if os(iOS) && TASKS
import UIKit
import SwiftUI

/// The tracker, history and agenda share the same name, drag and check-in controls.
struct PhoneHabitRow: UIViewRepresentable {
  private enum Content {
    case tracker([HabitProgress?], goal: String?)
    case history(date: Date?, amount: String)
    case agenda(HabitProgress)
  }

  private let w: TaskList
  private let record: CollectionRecord
  private let content: Content

  init(w: TaskList, record: CollectionRecord, dates: [Date], index: HabitIndex) {
    self.w = w
    self.record = record
    let days = dates.map { index.progress(record, on: $0) }
    var summary: String?
    if dates.count == 7, let last = dates.last {
      let goal = record.habit?.goal(on: HabitGoal.dayKey(last))
      summary = goal?.schedule == .weekly ? days.last.flatMap { $0 }?.summary ?? "" : goal?.label ?? ""
    }
    content = .tracker(days, goal: summary)
  }

  init(w: TaskList, record: CollectionRecord, day: String, amount: Int) {
    self.w = w
    self.record = record
    let minutes = record.habit?.goal(on: day)?.unit == .minutes
    content = .history(date: HabitGoal.localDate(day),
      amount: minutes ? String(localized: "\(amount) min") : amount.formatted())
  }

  init(w: TaskList, progress: HabitProgress) {
    self.w = w
    record = progress.record
    content = .agenda(progress)
  }

  func makeUIView(context: Context) -> Row { Row() }
  func updateUIView(_ view: Row, context: Context) {
    view.bind(self, enabled: context.environment.isEnabled)
  }
  static func dismantleUIView(_ view: Row, coordinator: ()) { view.detach() }
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Row, context: Context) -> CGSize? {
    guard let width = proposal.width else { return nil }
    let height: CGFloat
    if case .history = content { height = max(30, UIFont.preferredFont(forTextStyle: .body).lineHeight) }
    else { height = 34 }
    return CGSize(width: width, height: height)
  }

  final class Row: UIView, UIDragInteractionDelegate, UIEditMenuInteractionDelegate {
    private let name = UIButton(type: .custom)
    private let title = UILabel()
    private let pause = UIImageView(image: UIImage(systemName: "pause"))
    private let date = UILabel()
    private let time = UILabel()
    private let summary = UILabel()
    private var buttons = [UIButton]()
    private lazy var actions = UIEditMenuInteraction(delegate: self)
    private weak var amountEditor: UIViewController?
    private var value: PhoneHabitRow?
    private var rtl: Bool { effectiveUserInterfaceLayoutDirection == .rightToLeft }

    override init(frame: CGRect) {
      super.init(frame: frame)
      title.font = .systemFont(ofSize: 14)
      title.lineBreakMode = .byTruncatingTail
      name.addSubview(title)
      name.addTarget(self, action: #selector(open), for: .touchUpInside)
      pause.tintColor = .secondaryLabel
      pause.contentMode = .center
      for label in [date, time, summary] {
        label.textColor = .secondaryLabel
        label.adjustsFontForContentSizeCategory = true
        addSubview(label)
      }
      addSubview(name)
      addSubview(pause)
      let drag = UIDragInteraction(delegate: self)
      drag.isEnabled = true
      name.addInteraction(drag)
      name.addInteraction(actions)
      name.addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(menu(_:))))
      let click = UITapGestureRecognizer(target: self, action: #selector(menu(_:)))
      click.buttonMaskRequired = .secondary
      click.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
      name.addGestureRecognizer(click)
      name.accessibilityCustomActions = [
        UIAccessibilityCustomAction(name: String(localized: "Show actions")) { [weak self] _ in self?.showMenu() ?? false }
      ]
      layer.cornerRadius = 7
      layer.cornerCurve = .continuous
      addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    }
    required init?(coder: NSCoder) { nil }

    func detach() {
      actions.dismissMenu()
      amountEditor?.dismiss(animated: false)
      amountEditor = nil
      value = nil
      backgroundColor = .clear
    }

    func bind(_ row: PhoneHabitRow, enabled: Bool) {
      if value?.identity != row.identity { detach() }
      value = row
      isUserInteractionEnabled = enabled
      title.text = row.record.name
      name.accessibilityLabel = row.record.name
      pause.isHidden = row.record.habit?.paused != true
      name.accessibilityValue = pause.isHidden ? nil : String(localized: "Paused")
      date.font = .preferredFont(forTextStyle: .body)
      time.font = .preferredFont(forTextStyle: .callout)
      summary.textColor = .secondaryLabel
      date.text = nil
      time.text = nil
      summary.text = nil
      switch row.content {
      case .tracker(let days, let goal):
        configure(days, grid: true)
        summary.font = .preferredFont(forTextStyle: .caption1)
        summary.text = goal
      case .history(let day, let amount):
        configure([], grid: false)
        date.text = day?.formatted(date: .long, time: .omitted)
        summary.text = amount
        summary.font = .preferredFont(forTextStyle: .body)
        summary.textColor = .label
      case .agenda(let progress):
        configure([progress], grid: false)
        time.text = progress.plannedTime?.formatted(date: .omitted, time: .shortened)
        if row.w.scope == .upcoming && row.w.filter.grouping != nil {
          date.text = progress.date.formatted(.dateTime.weekday().month().day())
        }
        if !progress.binary || progress.goal.schedule == .weekly {
          summary.font = .monospacedDigitSystemFont(ofSize: time.font.pointSize, weight: .regular)
          summary.text = progress.summary
        }
      }
      summary.textAlignment = rtl ? .left : .right
      for label in [date, time, summary] { label.isHidden = label.text == nil }
      setNeedsLayout()
    }

    private func configure(_ days: [HabitProgress?], grid: Bool) {
      while buttons.count > days.count { buttons.removeLast().removeFromSuperview() }
      while buttons.count < days.count {
        let button = UIButton(type: .custom)
        button.tag = buttons.count
        button.addTarget(self, action: #selector(checkIn(_:)), for: .touchUpInside)
        buttons.append(button)
        addSubview(button)
      }
      let now = Date()
      for (button, progress) in zip(buttons, days) {
        guard let progress else {
          button.isEnabled = false
          button.setImage(nil, for: .normal)
          button.setTitle("–", for: .normal)
          button.titleLabel?.font = .preferredFont(forTextStyle: .body)
          button.setTitleColor(.tertiaryLabel, for: .normal)
          button.accessibilityLabel = String(localized: "Not scheduled")
          button.accessibilityValue = nil
          button.accessibilityTraits = .staticText
          continue
        }
        let checked = grid || progress.binary ? progress.amount > 0 : progress.complete
        let future = Calendar.current.compare(progress.date, to: now, toGranularity: .day) == .orderedDescending
        let numeric = grid && !progress.binary && checked
        let symbol = checked ? "checkmark.circle.fill" : future ? "circle.dotted" : "circle"
        button.setImage(numeric ? nil : UIImage(systemName: symbol,
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 16)), for: .normal)
        button.setTitle(numeric ? progress.amount.formatted() : nil, for: .normal)
        button.titleLabel?.font = .monospacedDigitSystemFont(
          ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
        button.tintColor = checked ? UIColor(Kind.tasks.tint) : .secondaryLabel
        button.setTitleColor(button.tintColor, for: .normal)
        button.accessibilityTraits = .button
        button.isEnabled = !future && progress.record.habit?.paused != true
        button.accessibilityLabel = "\(progress.record.name), \(progress.date.formatted(date: .abbreviated, time: .omitted))"
        button.accessibilityValue = "\(progress.amount), \(progress.summary)"
      }
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let value else { return }
      var leading: CGFloat = 0
      var end = bounds.width
      func frame(_ x: CGFloat, _ width: CGFloat) -> CGRect {
        CGRect(x: rtl ? bounds.width - x - width : x, y: 0, width: width, height: bounds.height)
      }
      func trailing(_ label: UILabel) {
        guard !label.isHidden else { return }
        let width = min(ceil(label.intrinsicContentSize.width), max(0, end - leading - 36))
        end -= width
        label.frame = frame(end, width)
        end -= 8
      }
      switch value.content {
      case .tracker(_, let goal):
        if goal != nil {
          end -= 116
          summary.frame = frame(end, 116)
        }
        for button in buttons.reversed() {
          end -= 42
          button.frame = frame(end, 42)
        }
      case .history:
        trailing(summary)
        if !date.isHidden {
          let width = min(ceil(date.intrinsicContentSize.width), max(0, end - 54))
          date.frame = frame(0, width)
          leading = width + 8
        }
      case .agenda:
        buttons.first?.frame = frame(0, 24)
        leading = 32
        trailing(summary)
        trailing(date)
        trailing(time)
      }
      let width = max(0, end - leading)
      name.frame = frame(leading, width)
      let reserve: CGFloat = pause.isHidden ? 0 : 24
      title.frame = CGRect(x: rtl ? reserve : 0, y: 0, width: max(0, width - reserve), height: bounds.height)
      if !pause.isHidden {
        let length = min(max(0, width - reserve), ceil(title.intrinsicContentSize.width))
        pause.frame = frame(leading + length + 8, 16)
      }
    }

    @objc private func open() {
      if let value { value.w.openHabit(value.record) }
    }
    @objc private func checkIn(_ button: UIButton) {
      guard let value, button.isEnabled else { return }
      let progress: HabitProgress
      switch value.content {
      case .tracker(let days, _):
        guard days.indices.contains(button.tag), let day = days[button.tag] else { return }
        progress = day
      case .agenda(let day): progress = day
      case .history: return
      }
      if progress.binary {
        value.w.checkIn(progress, amount: progress.amount == 0 ? 1 : 0)
      } else {
        let editor = PhoneHabitAmountEditor(w: value.w, progress: progress)
        amountEditor = editor
        present(editor, from: button)
      }
    }
    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      guard let value else { return }
      if case .history = value.content { return }
      if gesture.state == .began { backgroundColor = UIColor(HaruColors.primaryTone(opacity: 0.03)) }
      if gesture.state == .ended || gesture.state == .cancelled { backgroundColor = .clear }
    }
    @objc private func menu(_ gesture: UIGestureRecognizer) {
      if gesture.state == .began || (gesture is UITapGestureRecognizer && gesture.state == .ended) {
        _ = showMenu()
      }
    }
    private func present(_ editor: UIViewController, from anchor: UIView) {
      var next: UIResponder? = anchor
      while let responder = next, !(responder is UIViewController) { next = responder.next }
      guard let parent = next as? UIViewController, parent.presentedViewController == nil else { return }
      editor.popoverPresentationController?.sourceView = anchor
      editor.popoverPresentationController?.sourceRect = anchor.bounds
      parent.present(editor, animated: true)
    }

    private func showMenu() -> Bool {
      guard let value else { return false }
      actions.presentEditMenu(with: .init(identifier: value.identity as NSString,
        sourcePoint: CGPoint(x: name.bounds.midX, y: name.bounds.midY)))
      return true
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration,
                             suggestedActions: [UIMenuElement]) -> UIMenu? {
      guard let value, configuration.identifier as? String == value.identity else { return nil }
      let w = value.w, record = value.record
      var items: [UIAction] = []
      func add(_ title: String, _ symbol: String, action: @escaping () -> Void) {
        items.append(UIAction(title: title, image: UIImage(systemName: symbol)) { _ in action() })
      }
      if w.selectedHabitID != record.id {
        add(String(localized: "Open habit"), "repeat.circle") { w.openHabit(record) }
      }
      add(String(localized: "Properties"), "sidebar.right") {
        if w.selectedHabitID != record.id { w.openHabit(record) }
        w.habitPropertiesPresented = true
      }
      if let url = URL(string: "haru-tasks://habits/" + record.id) {
        add(String(localized: "Share habit link"), "square.and.arrow.up") { [weak self] in
          guard let self else { return }
          present(UIActivityViewController(activityItems: [url], applicationActivities: nil), from: name)
        }
      }
      if record.habit?.stopped != true {
        let paused = record.habit?.paused == true
        add(paused ? String(localized: "Resume") : String(localized: "Pause"), paused ? "play" : "pause") {
          w.editHabit(record.id) { $0.paused.toggle() }
        }
        if let goal = record.habit?.goals.last, goal.unit == .count && goal.target == 1 {
          add(String(localized: "Add routine step"), "checklist") {
            if w.selectedHabitID != record.id { w.openHabit(record) }
            w.addingHabitStep = record.id
          }
        }
        add(String(localized: "Switch to recurring task"), "repeat") {
          if let current = w.catalog.activeGroup(record.id) { w.stopTracking(current) }
        }
      }
      items.append(UIAction(title: String(localized: "Move to Trash"), image: UIImage(systemName: "trash"),
        attributes: .destructive) { _ in
        if let latest = w.catalog.activeGroup(record.id), w.trashCollection(latest) { w.selectedHabitID = nil }
      })
      return UIMenu(children: items)
    }

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
      guard let value else { return [] }
      var payload = "haru-habit|" + value.record.id
      if case .agenda(let progress) = value.content { payload += "|" + HabitGoal.dayKey(progress.date) }
      return [UIDragItem(itemProvider: NSItemProvider(object: payload as NSString))]
    }
  }

  private var identity: String {
    if case .agenda(let progress) = content { return progress.id }
    return record.id
  }
}

private final class PhoneHabitAmountEditor: UIViewController, UIPopoverPresentationControllerDelegate {
  private let w: TaskList
  private let progress: HabitProgress
  private let field = UITextField()
  private let save = UIButton(type: .system)

  init(w: TaskList, progress: HabitProgress) {
    self.w = w
    self.progress = progress
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .popover
    popoverPresentationController?.delegate = self
  }

  required init?(coder: NSCoder) { nil }

  func adaptivePresentationStyle(for controller: UIPresentationController,
                                 traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemBackground
    let name = UILabel()
    name.text = progress.record.name
    name.font = .preferredFont(forTextStyle: .headline)
    let date = UILabel()
    date.text = progress.date.formatted(.dateTime.weekday().month().day())
    let goal = UILabel()
    goal.text = progress.goal.label
    goal.textColor = .secondaryLabel
    for label in [name, date, goal] { label.numberOfLines = 0 }
    field.text = progress.amount.formatted(.number.grouping(.never))
    field.placeholder = String(localized: "Amount")
    field.keyboardType = .numberPad
    field.borderStyle = .roundedRect
    field.addTarget(self, action: #selector(validateAmount), for: .editingChanged)
    field.addTarget(self, action: #selector(submit), for: .editingDidEndOnExit)
    let clear = UIButton(type: .system)
    clear.setTitle(String(localized: "Clear"), for: .normal)
    clear.addAction(UIAction { [weak self] _ in self?.commit(0) }, for: .touchUpInside)
    save.setTitle(String(localized: "Save"), for: .normal)
    save.addTarget(self, action: #selector(submit), for: .touchUpInside)
    let actions = UIStackView(arrangedSubviews: [clear, UIView(), save])
    let stack = UIStackView(arrangedSubviews: [name, date, field, goal, actions])
    stack.axis = .vertical
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 16),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
    ])
    let size = stack.systemLayoutSizeFitting(CGSize(width: 228, height: 0),
      withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
    preferredContentSize = CGSize(width: 260, height: size.height + 32)
    validateAmount()
  }

  private var amount: Int? {
    guard let value = try? Int(field.text ?? "", format: .number.grouping(.never), lenient: false),
          (0...99999).contains(value) else { return nil }
    return value
  }

  @objc private func validateAmount() { save.isEnabled = amount != nil }
  @objc private func submit() { if let amount { commit(amount) } }
  private func commit(_ amount: Int) {
    if w.checkIn(progress, amount: amount) { dismiss(animated: true) }
  }
}
#endif
