#if TASKS
import Combine
import Foundation
#if os(macOS)
import AppKit

final class HabitWeekControlsView: NSView {
  private var anchor: Date
  private let count: Int
  private let weeks: Int
  private let onChange: (Date) -> Void
  private let rangeLabel = NSTextField(labelWithString: "")
  private let prevButton: NSButton
  private let todayButton: NSButton
  private let nextButton: NSButton
  private let stack = NSStackView()

  static func dates(anchor: Date, count: Int = 7) -> [Date] {
    let calendar = Calendar.current
    let start = count == 7 ? calendar.dateInterval(of: .weekOfYear, for: anchor)?.start ?? anchor : anchor
    return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
  }

  init(anchor: Date, count: Int = 7, weeks: Int = 1, onChange: @escaping (Date) -> Void) {
    self.anchor = anchor
    self.count = count
    self.weeks = weeks
    self.onChange = onChange
    self.prevButton = NSButton(image: NSImage(systemSymbolName: "chevron.left", accessibilityDescription: String(localized: "Previous dates")) ?? NSImage(), target: nil, action: nil)
    self.todayButton = NSButton(title: String(localized: "Today"), target: nil, action: nil)
    self.nextButton = NSButton(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: String(localized: "Next dates")) ?? NSImage(), target: nil, action: nil)
    super.init(frame: .zero)
    rangeLabel.font = HaruTypography.compactControl
    rangeLabel.textColor = HaruColors.textSecondary
    for button in [prevButton, todayButton, nextButton] {
      button.bezelStyle = .rounded
      button.controlSize = .small
      button.target = self
    }
    prevButton.action = #selector(goPrevious)
    todayButton.action = #selector(goToday)
    nextButton.action = #selector(goNext)
    prevButton.setAccessibilityLabel(String(localized: "Previous dates"))
    todayButton.setAccessibilityLabel(String(localized: "Today"))
    nextButton.setAccessibilityLabel(String(localized: "Next dates"))

    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 8
    stack.addArrangedSubview(rangeLabel)
    stack.addArrangedSubview(prevButton)
    stack.addArrangedSubview(todayButton)
    stack.addArrangedSubview(nextButton)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    update(anchor: anchor)
  }
  required init?(coder: NSCoder) { nil }

  func update(anchor: Date) {
    self.anchor = anchor
    let dates = Self.dates(anchor: anchor, count: count)
    if let first = dates.first, let last = dates.last {
      let start = Calendar.current.date(byAdding: .weekOfYear, value: 1 - weeks, to: first) ?? first
      rangeLabel.stringValue = (start..<last).formatted(.interval.month(.abbreviated).day())
    }
  }

  @objc private func goPrevious() { move(-count * weeks) }
  @objc private func goToday() { onChange(Date()) }
  @objc private func goNext() { move(count * weeks) }

  private func move(_ n: Int) {
    onChange(Calendar.current.date(byAdding: .day, value: n, to: anchor) ?? anchor)
  }
}

final class HabitCellView: NSView, NSPopoverDelegate {
  private weak var model: TaskList?
  private var progress: HabitProgress?
  private let grid: Bool
  private let size: CGFloat
  private let button = NSButton(title: "", target: nil, action: nil)
  private var panel: NSPopover?

  init(w: TaskList, progress: HabitProgress, grid: Bool = false, size: CGFloat = 16) {
    self.model = w
    self.progress = progress
    self.grid = grid
    self.size = size
    super.init(frame: .zero)
    button.isBordered = false
    button.target = self
    button.action = #selector(pressed)
    button.translatesAutoresizingMaskIntoConstraints = false
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
      widthAnchor.constraint(greaterThanOrEqualToConstant: 24),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
    ])
    update(w: w, progress: progress)
  }
  required init?(coder: NSCoder) { nil }

  func update(w: TaskList, progress: HabitProgress) {
    model = w
    self.progress = progress
    let checked = grid || progress.binary ? progress.amount > 0 : progress.complete
    let future = Calendar.current.compare(progress.date, to: Date(), toGranularity: .day) == .orderedDescending
    button.isEnabled = !future && progress.record.habit?.paused != true
    button.contentTintColor = checked ? HaruColors.nativeAccent : HaruColors.textSecondary
    button.setAccessibilityLabel("\(progress.record.name), \(progress.date.formatted(date: .abbreviated, time: .omitted))")
    button.setAccessibilityValue("\(progress.amount), \(progress.summary)")
    if grid && !progress.binary && checked {
      button.image = nil
      button.imagePosition = .noImage
      button.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
      button.title = progress.amount.formatted()
    } else {
      button.title = ""
      button.imagePosition = .imageOnly
      button.image = NSImage(systemSymbolName: checked ? "checkmark.circle.fill" : future ? "circle.dotted" : "circle",
        accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size, weight: .regular))
    }
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil { panel?.close() }
    super.viewWillMove(toWindow: newWindow)
  }

  @objc private func pressed() {
    guard button.isEnabled, let model, let progress else { return }
    if progress.binary {
      model.checkIn(progress, amount: progress.amount == 0 ? 1 : 0)
      return
    }
    panel?.close()
    let popup = NSPopover()
    popup.behavior = .transient
    popup.delegate = self
    let editor = HabitAmountController(progress: progress) { [weak popup] amount in
      if model.checkIn(progress, amount: amount) { popup?.close() }
    }
    popup.contentViewController = editor
    popup.contentSize = editor.view.frame.size
    panel = popup
    popup.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
  }

  func popoverDidClose(_ notification: Notification) {
    if notification.object as? NSPopover === panel { panel = nil }
  }
}

final class HabitTracker: DesktopSurface, RetainedSurface {
  private let w: TaskList
  private let count: Int
  private var anchor = Date()
  private var active = true
  private var renderedLibrary: UUID?
  private var renderedCatalog: UUID?
  private var renderedAnchor: Date?
  private var renderedDay: Date?
  private let header = DesktopSurface(HaruColors.surfaceBase)
  private let headerBar = NSStackView()
  private lazy var weekControls = HabitWeekControlsView(anchor: anchor, count: count) { [weak self] next in
    self?.anchor = next
    self?.refresh()
  }
  private let daysStack = NSStackView()
  private let goalLabel = NSTextField(labelWithString: String(localized: "Goal"))
  private let scroll = NSScrollView()
  private let listStack = NSStackView()
  private var rows: [HabitLine] = []
  private let newButton: BoardButton
  private var subscription: AnyCancellable?

  init(w: TaskList, count: Int) {
    self.w = w
    self.count = count
    self.newButton = BoardButton(String(localized: "New habit"), symbol: "plus") { [weak w] in
      w?.openComposer(habit: true)
    }
    super.init(HaruColors.surfaceBase)
    headerBar.orientation = .horizontal
    headerBar.alignment = .centerY
    headerBar.spacing = 0
    daysStack.orientation = .horizontal
    daysStack.spacing = 0
    goalLabel.font = HaruTypography.supporting
    goalLabel.textColor = HaruColors.textSecondary
    goalLabel.alignment = .right
    goalLabel.widthAnchor.constraint(equalToConstant: 116).isActive = true

    headerBar.addArrangedSubview(weekControls)
    headerBar.addArrangedSubview(NSView())
    headerBar.addArrangedSubview(daysStack)
    if count == 7 { headerBar.addArrangedSubview(goalLabel) }
    headerBar.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(headerBar)
    NSLayoutConstraint.activate([
      headerBar.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 24),
      headerBar.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -24),
      headerBar.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
      headerBar.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -8),
    ])

    listStack.orientation = .vertical
    listStack.alignment = .leading
    listStack.spacing = 0
    listStack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 16, right: 14)

    newButton.font = HaruTypography.body
    newButton.contentTintColor = HaruColors.textSecondary

    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.documentView = listStack

    addSubview(header)
    addSubview(scroll)

    refresh()
    subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
      guard let self, self.active else { return }
      self.refresh()
    }
  }
  required init?(coder: NSCoder) { nil }

  func activate() {
    guard !active else { return }
    active = true
    refresh()
  }

  func deactivate() {
    active = false
  }

  override func layout() {
    super.layout()
    let headerHeight: CGFloat = 46
    header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
    scroll.frame = CGRect(x: 0, y: headerHeight, width: bounds.width, height: max(0, bounds.height - headerHeight))
    let docWidth = scroll.contentSize.width
    listStack.frame = CGRect(x: 0, y: 0, width: docWidth, height: max(listStack.fittingSize.height, scroll.contentSize.height))
  }

  private func refresh() {
    guard active else { return }
    let library = w.libraryRevision
    let catalog = w.catalogRevision
    let day = Calendar.current.startOfDay(for: Date())
    guard renderedLibrary != library || renderedCatalog != catalog
      || renderedAnchor != anchor || renderedDay != day else { return }
    renderedLibrary = library
    renderedCatalog = catalog
    renderedAnchor = anchor
    renderedDay = day
    weekControls.update(anchor: anchor)
    let dates = HabitWeekControlsView.dates(anchor: anchor, count: count)
    daysStack.arrangedSubviews.forEach { daysStack.removeArrangedSubview($0); $0.removeFromSuperview() }
    for date in dates {
      let col = NSStackView()
      col.orientation = .vertical
      col.alignment = .centerX
      col.spacing = 2
      let weekday = NSTextField(labelWithString: date.formatted(.dateTime.weekday(.narrow)))
      weekday.font = HaruTypography.supporting
      let day = NSTextField(labelWithString: date.formatted(.dateTime.day()))
      day.font = HaruTypography.controlMedium
      let color = Calendar.current.isDateInToday(date) ? HaruColors.nativeAccent : HaruColors.textSecondary
      weekday.textColor = color
      day.textColor = color
      col.addArrangedSubview(weekday)
      col.addArrangedSubview(day)
      col.widthAnchor.constraint(equalToConstant: 42).isActive = true
      daysStack.addArrangedSubview(col)
    }

    let index = HabitIndex(w.catalog)
    listStack.arrangedSubviews.forEach { listStack.removeArrangedSubview($0); $0.removeFromSuperview() }
    while rows.count > index.definitions.count { rows.removeLast() }
    for (i, record) in index.definitions.enumerated() {
      let line: HabitLine
      if i < rows.count {
        line = rows[i]
      } else {
        line = HabitLine(frame: .zero)
        rows.append(line)
      }
      line.update(w, record, .grid(dates, index))
      listStack.addArrangedSubview(line)
      line.widthAnchor.constraint(equalTo: listStack.widthAnchor, constant: -28).isActive = true
      line.heightAnchor.constraint(equalToConstant: 34).isActive = true
    }
    listStack.addArrangedSubview(newButton)
    newButton.heightAnchor.constraint(equalToConstant: 36).isActive = true
    needsLayout = true
  }
}

final class HabitRowsView: NSStackView {
  private weak var model: TaskList?
  private var rows: [HabitLine] = []

  init() {
    super.init(frame: .zero)
    orientation = .vertical
    alignment = .leading
    spacing = 0
  }
  required init?(coder: NSCoder) { nil }

  func update(w: TaskList, rows items: [HabitProgress], agenda: Bool = false) {
    model = w
    arrangedSubviews.forEach { removeArrangedSubview($0); $0.removeFromSuperview() }
    guard !items.isEmpty else { return }
    if !agenda {
      let title = w.showCompletedInList
        ? "\(String(localized: "Habits"))  \(items.filter(\.complete).count)/\(items.count)"
        : String(localized: "Habits")
      let toggle = BoardButton(title, symbol: w.habitsCollapsed ? "arrowtriangle.right.fill" : "arrowtriangle.down.fill") { [weak w] in
        w?.habitsCollapsed.toggle()
      }
      toggle.font = HaruTypography.controlMedium
      toggle.contentTintColor = HaruColors.textPrimary
      addArrangedSubview(toggle)
      toggle.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      toggle.heightAnchor.constraint(equalToConstant: 28).isActive = true
    }
    guard agenda || !w.habitsCollapsed else { return }
    while rows.count > items.count { rows.removeLast() }
    for (i, progress) in items.enumerated() {
      let line: HabitLine
      if i < rows.count { line = rows[i] }
      else { line = HabitLine(frame: .zero); rows.append(line) }
      line.update(w, progress.record, .agenda(progress))
      addArrangedSubview(line)
      line.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      line.heightAnchor.constraint(equalToConstant: 34).isActive = true
    }
  }
}

final class HabitHistory: NSScrollView {
  private let w: TaskList
  private let stack = NSStackView()
  private var rows: [HabitLine] = []
  private var subscription: AnyCancellable?

  init(w: TaskList) {
    self.w = w
    super.init(frame: .zero)
    hasVerticalScroller = true
    drawsBackground = false
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 10
    stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
    documentView = stack
    refresh()
    subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
  }
  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    let width = contentSize.width
    stack.frame = CGRect(x: 0, y: 0, width: width, height: max(stack.fittingSize.height, contentSize.height))
  }

  private func refresh() {
    let index = HabitIndex(w.catalog)
    let names = Dictionary(uniqueKeysWithValues: w.catalog.groups(.habit).map { ($0.id, $0) })
    let entries = index.entries.values.compactMap(\.checkIn).filter {
      $0.amount > 0 && names[$0.habitID] != nil
    }.sorted { ($0.day, $0.recorded) > ($1.day, $1.recorded) }

    stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
    if entries.isEmpty {
      let empty = NSTextField(labelWithString: String(localized: "No habit check-ins"))
      empty.font = HaruTypography.body
      empty.textColor = HaruColors.textSecondary
      stack.addArrangedSubview(empty)
    } else {
      while rows.count > entries.count { rows.removeLast() }
      for (i, entry) in entries.enumerated() {
        guard let record = names[entry.habitID] else { continue }
        let line: HabitLine
        if i < rows.count { line = rows[i] }
        else { line = HabitLine(frame: .zero); rows.append(line) }
        line.update(w, record, .history(entry.day, entry.amount))
        stack.addArrangedSubview(line)
        line.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        line.heightAnchor.constraint(equalToConstant: 30).isActive = true
      }
    }
    needsLayout = true
  }
}
#else
import UIKit

final class HabitWeekControlsView: UIView {
  private var anchor: Date
  private let count: Int
  private let weeks: Int
  private let onChange: (Date) -> Void
  private let rangeLabel = UILabel()
  private let stack = UIStackView()

  static func dates(anchor: Date, count: Int = 7) -> [Date] {
    let calendar = Calendar.current
    let start = count == 7 ? calendar.dateInterval(of: .weekOfYear, for: anchor)?.start ?? anchor : anchor
    return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
  }

  init(anchor: Date, count: Int = 7, weeks: Int = 1, onChange: @escaping (Date) -> Void) {
    self.anchor = anchor
    self.count = count
    self.weeks = weeks
    self.onChange = onChange
    super.init(frame: .zero)

    rangeLabel.font = HaruTypography.input
    rangeLabel.adjustsFontForContentSizeCategory = true
    rangeLabel.textColor = HaruColors.textSecondary
    rangeLabel.numberOfLines = 1
    rangeLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    let prev = UIButton(type: .system)
    prev.setImage(UIImage(systemName: "chevron.left"), for: .normal)
    prev.accessibilityLabel = String(localized: "Previous dates")
    prev.addTarget(self, action: #selector(goPrevious), for: .touchUpInside)

    let today = UIButton(type: .system)
    today.setTitle(String(localized: "Today"), for: .normal)
    today.accessibilityLabel = String(localized: "Today")
    today.addTarget(self, action: #selector(goToday), for: .touchUpInside)

    let next = UIButton(type: .system)
    next.setImage(UIImage(systemName: "chevron.right"), for: .normal)
    next.accessibilityLabel = String(localized: "Next dates")
    next.addTarget(self, action: #selector(goNext), for: .touchUpInside)

    let arrows = UIStackView(arrangedSubviews: [prev, today, next])
    arrows.axis = .horizontal
    arrows.alignment = .center
    arrows.spacing = 10

    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = 10
    stack.addArrangedSubview(rangeLabel)
    stack.addArrangedSubview(arrows)
    stack.translatesAutoresizingMaskIntoConstraints = false
    addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: trailingAnchor),
      stack.topAnchor.constraint(equalTo: topAnchor),
      stack.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    update(anchor: anchor)
  }
  required init?(coder: NSCoder) { nil }

  func update(anchor: Date) {
    self.anchor = anchor
    let dates = Self.dates(anchor: anchor, count: count)
    if let first = dates.first, let last = dates.last {
      let start = Calendar.current.date(byAdding: .weekOfYear, value: 1 - weeks, to: first) ?? first
      rangeLabel.text = (start..<last).formatted(.interval.month(.abbreviated).day())
    }
  }

  @objc private func goPrevious() { move(-count * weeks) }
  @objc private func goToday() { onChange(Date()) }
  @objc private func goNext() { move(count * weeks) }

  private func move(_ n: Int) {
    onChange(Calendar.current.date(byAdding: .day, value: n, to: anchor) ?? anchor)
  }
}

final class HabitAmountEditorController: UIViewController, UIPopoverPresentationControllerDelegate {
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
    view.backgroundColor = HaruColors.surfacePopover
    let name = UILabel()
    name.text = progress.record.name
    name.font = .preferredFont(forTextStyle: .headline)
    name.textColor = HaruColors.textPrimary
    let date = UILabel()
    date.text = progress.date.formatted(.dateTime.weekday().month().day())
    date.textColor = HaruColors.textPrimary
    let goal = UILabel()
    goal.text = progress.goal.label
    goal.textColor = HaruColors.textSecondary
    for label in [name, date, goal] {
      label.numberOfLines = 0
      label.adjustsFontForContentSizeCategory = true
    }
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

final class HabitCellView: UIView {
  private weak var model: TaskList?
  private var progress: HabitProgress?
  private let grid: Bool
  private let size: CGFloat
  private let button = UIButton(type: .custom)

  init(w: TaskList, progress: HabitProgress, grid: Bool = false, size: CGFloat = 16) {
    self.model = w
    self.progress = progress
    self.grid = grid
    self.size = size
    super.init(frame: .zero)
    button.addTarget(self, action: #selector(pressed), for: .touchUpInside)
    button.translatesAutoresizingMaskIntoConstraints = false
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
      widthAnchor.constraint(greaterThanOrEqualToConstant: 28),
      heightAnchor.constraint(greaterThanOrEqualToConstant: 30),
    ])
    update(w: w, progress: progress)
  }
  required init?(coder: NSCoder) { nil }

  func update(w: TaskList, progress: HabitProgress) {
    model = w
    self.progress = progress
    let checked = grid || progress.binary ? progress.amount > 0 : progress.complete
    let future = Calendar.current.compare(progress.date, to: Date(), toGranularity: .day) == .orderedDescending
    let numeric = grid && !progress.binary && checked
    let symbol = checked ? "checkmark.circle.fill" : future ? "circle.dotted" : "circle"
    button.setImage(numeric ? nil : UIImage(systemName: symbol,
      withConfiguration: UIImage.SymbolConfiguration(pointSize: size)), for: .normal)
    button.setTitle(numeric ? progress.amount.formatted() : nil, for: .normal)
    button.titleLabel?.font = .monospacedDigitSystemFont(
      ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
    button.tintColor = checked ? Kind.tasks.tint : HaruColors.textSecondary
    button.setTitleColor(button.tintColor, for: .normal)
    button.isEnabled = !future && progress.record.habit?.paused != true
    button.accessibilityLabel = "\(progress.record.name), \(progress.date.formatted(date: .abbreviated, time: .omitted))"
    button.accessibilityValue = "\(progress.amount), \(progress.summary)"
  }

  @objc private func pressed() {
    guard button.isEnabled, let model, let progress else { return }
    if progress.binary {
      model.checkIn(progress, amount: progress.amount == 0 ? 1 : 0)
      return
    }
    var next: UIResponder? = self
    while let responder = next, !(responder is UIViewController) { next = responder.next }
    guard let parent = next as? UIViewController, parent.presentedViewController == nil else { return }
    let editor = HabitAmountEditorController(w: model, progress: progress)
    editor.popoverPresentationController?.sourceView = button
    editor.popoverPresentationController?.sourceRect = button.bounds
    parent.present(editor, animated: true)
  }
}

final class HabitTracker: UIViewController {
  private let w: TaskList
  private let count: Int
  private var anchor = Date()
  private let header = UIView()
  private lazy var weekControls = HabitWeekControlsView(anchor: anchor, count: count) { [weak self] next in
    self?.anchor = next
    self?.refresh()
  }
  private let daysStack = UIStackView()
  private let scroll = UIScrollView()
  private let listStack = UIStackView()
  private var rows: [PhoneHabitRow.Row] = []
  private let newButton = UIButton(type: .system)
  private var subscription: AnyCancellable?

  init(w: TaskList, count: Int) {
    self.w = w
    self.count = count
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfaceBase

    header.backgroundColor = HaruColors.surfaceBase
    header.translatesAutoresizingMaskIntoConstraints = false
    daysStack.axis = .horizontal
    daysStack.spacing = 0
    let headerRow = UIStackView(arrangedSubviews: [weekControls, UIView(), daysStack])
    headerRow.axis = .horizontal
    headerRow.alignment = .center
    headerRow.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(headerRow)
    NSLayoutConstraint.activate([
      headerRow.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
      headerRow.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
      headerRow.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
      headerRow.bottomAnchor.constraint(equalTo: header.bottomAnchor, constant: -8),
    ])

    var config = UIButton.Configuration.plain()
    config.title = String(localized: "New habit")
    config.image = UIImage(systemName: "plus")
    config.imagePadding = 6
    config.baseForegroundColor = HaruColors.textSecondary
    newButton.configuration = config
    newButton.contentHorizontalAlignment = .leading
    newButton.addAction(UIAction { [weak w] _ in w?.openComposer(habit: true) }, for: .touchUpInside)

    scroll.translatesAutoresizingMaskIntoConstraints = false
    listStack.axis = .vertical
    listStack.alignment = .fill
    listStack.spacing = 0
    listStack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(listStack)

    view.addSubview(header)
    view.addSubview(scroll)
    NSLayoutConstraint.activate([
      header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: header.bottomAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      listStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
      listStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
      listStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
      listStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
      listStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
    ])

    refresh()
    subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
  }

  private func refresh() {
    weekControls.update(anchor: anchor)
    let dates = HabitWeekControlsView.dates(anchor: anchor, count: count)
    daysStack.arrangedSubviews.forEach { daysStack.removeArrangedSubview($0); $0.removeFromSuperview() }
    for date in dates {
      let col = UIStackView()
      col.axis = .vertical
      col.alignment = .center
      col.spacing = 2
      let weekday = UILabel()
      weekday.text = date.formatted(.dateTime.weekday(.narrow))
      weekday.font = .preferredFont(forTextStyle: .caption1)
      let day = UILabel()
      day.text = date.formatted(.dateTime.day())
      day.font = HaruTypography.controlMedium
      let color = Calendar.current.isDateInToday(date) ? Kind.tasks.tint : HaruColors.textSecondary
      weekday.textColor = color
      day.textColor = color
      col.addArrangedSubview(weekday)
      col.addArrangedSubview(day)
      col.widthAnchor.constraint(equalToConstant: 42).isActive = true
      daysStack.addArrangedSubview(col)
    }

    let index = HabitIndex(w.catalog)
    listStack.arrangedSubviews.forEach { listStack.removeArrangedSubview($0); $0.removeFromSuperview() }
    while rows.count > index.definitions.count { rows.removeLast() }
    for (i, record) in index.definitions.enumerated() {
      let row: PhoneHabitRow.Row
      if i < rows.count { row = rows[i] }
      else { row = PhoneHabitRow.Row(); rows.append(row) }
      row.bind(PhoneHabitRow(w: w, record: record, dates: dates, index: index), enabled: true)
      listStack.addArrangedSubview(row)
      row.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
    }
    listStack.addArrangedSubview(newButton)
    newButton.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget).isActive = true
  }
}

final class HabitRowsView: UIStackView {
  private var rows: [PhoneHabitRow.Row] = []

  init() {
    super.init(frame: .zero)
    axis = .vertical
    alignment = .fill
    spacing = 0
  }
  required init(coder: NSCoder) { super.init(coder: coder) }

  func update(w: TaskList, rows items: [HabitProgress], agenda: Bool = false) {
    arrangedSubviews.forEach { removeArrangedSubview($0); $0.removeFromSuperview() }
    guard !items.isEmpty else { return }
    if !agenda {
      let title = w.showCompletedInList
        ? "\(String(localized: "Habits"))  \(items.filter(\.complete).count)/\(items.count)"
        : String(localized: "Habits")
      var config = UIButton.Configuration.plain()
      config.title = title
      config.image = UIImage(systemName: w.habitsCollapsed ? "arrowtriangle.right.fill" : "arrowtriangle.down.fill")
      config.imagePadding = 6
      config.baseForegroundColor = HaruColors.textPrimary
      let toggle = UIButton(configuration: config, primaryAction: UIAction { [weak w] _ in
        w?.habitsCollapsed.toggle()
      })
      toggle.contentHorizontalAlignment = .leading
      addArrangedSubview(toggle)
      toggle.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget).isActive = true
    }
    guard agenda || !w.habitsCollapsed else { return }
    while rows.count > items.count { rows.removeLast() }
    for (i, progress) in items.enumerated() {
      let row: PhoneHabitRow.Row
      if i < rows.count { row = rows[i] }
      else { row = PhoneHabitRow.Row(); rows.append(row) }
      row.bind(PhoneHabitRow(w: w, progress: progress), enabled: true)
      addArrangedSubview(row)
      row.heightAnchor.constraint(greaterThanOrEqualToConstant: 34).isActive = true
    }
  }
}

final class HabitHistory: UIViewController {
  private let w: TaskList
  private let scroll = UIScrollView()
  private let stack = UIStackView()
  private var rows: [PhoneHabitRow.Row] = []
  private var subscription: AnyCancellable?

  init(w: TaskList) {
    self.w = w
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfaceBase
    scroll.translatesAutoresizingMaskIntoConstraints = false
    stack.axis = .vertical
    stack.alignment = .fill
    stack.spacing = 10
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    view.addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
      stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
      stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -16),
      stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32),
    ])
    refresh()
    subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
  }

  private func refresh() {
    let index = HabitIndex(w.catalog)
    let names = Dictionary(uniqueKeysWithValues: w.catalog.groups(.habit).map { ($0.id, $0) })
    let entries = index.entries.values.compactMap(\.checkIn).filter {
      $0.amount > 0 && names[$0.habitID] != nil
    }.sorted { ($0.day, $0.recorded) > ($1.day, $1.recorded) }

    stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
    if entries.isEmpty {
      let empty = UILabel()
      empty.text = String(localized: "No habit check-ins")
      empty.font = HaruTypography.body
      empty.adjustsFontForContentSizeCategory = true
      empty.textColor = HaruColors.textSecondary
      stack.addArrangedSubview(empty)
    } else {
      while rows.count > entries.count { rows.removeLast() }
      for (i, entry) in entries.enumerated() {
        guard let record = names[entry.habitID] else { continue }
        let row: PhoneHabitRow.Row
        if i < rows.count { row = rows[i] }
        else { row = PhoneHabitRow.Row(); rows.append(row) }
        row.bind(PhoneHabitRow(w: w, record: record, day: entry.day, amount: entry.amount), enabled: true)
        stack.addArrangedSubview(row)
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
      }
    }
  }
}
#endif
#endif
