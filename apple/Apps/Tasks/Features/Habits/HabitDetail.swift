#if TASKS
import Combine
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension TaskList {
  @discardableResult func editHabit(_ id: String, _ edit: (inout HabitDefinition) -> Void) -> Bool {
    guard var row = catalog.activeGroup(id), var definition = row.habit else { return false }
    edit(&definition)
    guard definition != row.habit else { return true }
    row.habit = definition
    return saveGroup(row)
  }

  func changeGoal(_ id: String, to goal: HabitGoal, today: Date = Date()) {
    let key = HabitGoal.dayKey(today)
    let logged = HabitIndex(catalog).entries[id + ":" + key]?.checkIn?.amount ?? 0
    let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today
    editHabit(id) { definition in
      guard let previous = definition.goals.last, goal != previous else { return }
      var next = goal
      next.from = max(previous.from, logged > 0 ? HabitGoal.dayKey(tomorrow) : key)
      definition.goals.removeAll { $0.from >= next.from }
      definition.goals.append(next)
    }
  }
}

#if os(macOS)
final class HabitDetail: DesktopSurface, NSPopoverDelegate {
  private let w: TaskList
  private var record: CollectionRecord
  private var baseline: CollectionRecord
  private var titleText: String
  private var detailsText: String
  private var anchor = Date()
  private var activityLimit = 12
  private var saveTask: Task<Void, Never>?
  private var subscription: AnyCancellable?
  private var inspectorPopover: NSPopover?

  private let scroll = NSScrollView()
  private let document = DesktopSurface()
  private let checkCellHost = NSView()
  private var checkCell: HabitCellView?
  private let titleField: TaskTitleField
  private let detailsField: TaskTitleField
  private let routineView = HabitRoutineView()
  private let historyView = HabitHistoryGridView()
  private let activityHeading = NSTextField(labelWithString: String(localized: "Activity"))
  private let activityRows = HabitActivityRowsView()
  private let showMoreButton: BoardButton
  private let sourceTaskButton: BoardButton
  private let createdLabel = NSTextField(labelWithString: "")

  init(w: TaskList, record: CollectionRecord) {
    self.w = w
    self.record = record
    self.baseline = record
    self.titleText = record.name
    self.detailsText = record.habit?.details ?? ""
    self.titleField = TaskTitleField(value: record.name, placeholder: String(localized: "Habit name"),
      size: HaruMetrics.documentTitle, label: String(localized: "Habit name"))
    self.detailsField = TaskTitleField(value: record.habit?.details ?? "", placeholder: String(localized: "Add details…"),
      size: HaruTypography.body.pointSize, multiline: true, label: String(localized: "Add details…"))
    self.showMoreButton = BoardButton(String(localized: "Show more"), symbol: nil) {}
    self.sourceTaskButton = BoardButton("", symbol: "arrow.uturn.backward") {}
    super.init(HaruColors.surfaceBase)

    clipsToBounds = true
    scroll.hasVerticalScroller = true
    scroll.drawsBackground = false
    scroll.documentView = document
    addSubview(scroll)

    titleField.submit = { [weak self] in self?.save() }
    titleField.onEditingEnded = { [weak self] in self?.save() }
    detailsField.onEditingEnded = { [weak self] in self?.save() }

    activityHeading.font = HaruTypography.inlineTitle
    activityHeading.textColor = HaruColors.textPrimary
    createdLabel.font = HaruTypography.supporting
    createdLabel.textColor = HaruColors.textTertiary
    createdLabel.stringValue = String(localized: "Created \(record.created?.formatted(date: .abbreviated, time: .shortened) ?? "")")

    showMoreButton.font = HaruTypography.compactControl
    showMoreButton.contentTintColor = HaruColors.textSecondary
    showMoreButton.click = { [weak self] in
      self?.activityLimit += 12
      self?.refresh()
    }

    sourceTaskButton.font = HaruTypography.compactControl
    sourceTaskButton.contentTintColor = HaruColors.textSecondary

    let contentStack = NSStackView(views: [
      titleField,
      detailsField,
      routineView,
      historyView,
      activityHeading,
      activityRows,
      showMoreButton,
      sourceTaskButton,
      createdLabel,
    ])
    contentStack.orientation = .vertical
    contentStack.alignment = .leading
    contentStack.spacing = HaruMetrics.sectionGap
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    checkCellHost.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(checkCellHost)
    document.addSubview(contentStack)

    NSLayoutConstraint.activate([
      checkCellHost.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 36),
      checkCellHost.topAnchor.constraint(equalTo: document.topAnchor, constant: 18),
      checkCellHost.widthAnchor.constraint(equalToConstant: 28),
      checkCellHost.heightAnchor.constraint(equalToConstant: 30),

      contentStack.leadingAnchor.constraint(equalTo: checkCellHost.trailingAnchor, constant: 12),
      contentStack.topAnchor.constraint(equalTo: document.topAnchor, constant: 16),
      contentStack.trailingAnchor.constraint(lessThanOrEqualTo: document.trailingAnchor, constant: -36),
      contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: HaruMetrics.documentWidth),
      contentStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -26),
    ])
    for view: NSView in [titleField, detailsField, routineView, historyView, activityRows] {
      view.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    }

    refresh()
    subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
      self?.syncFromModel()
    }
  }
  required init?(coder: NSCoder) { nil }

  override func layout() {
    super.layout()
    scroll.frame = bounds
    let width = scroll.contentSize.width
    let height = max(document.fittingSize.height, scroll.contentSize.height)
    document.frame = CGRect(x: 0, y: 0, width: width, height: height)
  }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if newWindow == nil {
      saveTask?.cancel()
      save()
      inspectorPopover?.close()
    }
    super.viewWillMove(toWindow: newWindow)
  }

  private func scheduleSave() {
    saveTask?.cancel()
    saveTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      if !Task.isCancelled { self?.save() }
    }
  }

  private func syncFromModel() {
    if let latest = w.catalog.activeGroup(record.id) ?? w.catalog.groups(.habit).first(where: { $0.id == record.id }) {
      if titleField.value == baseline.name && detailsField.value == (baseline.habit?.details ?? "") {
        baseline = latest
        titleText = latest.name
        detailsText = latest.habit?.details ?? ""
        if !titleField.editing { titleField.field.stringValue = titleText; titleField.value = titleText }
        if !detailsField.editing { detailsField.field.stringValue = detailsText; detailsField.value = detailsText }
      }
      record = latest
    }
    if titleField.value != titleText || detailsField.value != detailsText {
      titleText = titleField.value
      detailsText = detailsField.value
      scheduleSave()
    }
    if w.habitPropertiesPresented && inspectorPopover == nil {
      presentInspector()
    } else if !w.habitPropertiesPresented, let popover = inspectorPopover {
      popover.close()
    }
    refresh()
  }

  private func presentInspector() {
    guard window != nil else { return }
    let controller = HabitInspector(w: w, record: record)
    let popover = NSPopover()
    popover.behavior = .transient
    popover.delegate = self
    popover.contentViewController = controller
    popover.contentSize = CGSize(width: 320, height: 480)
    inspectorPopover = popover
    popover.show(relativeTo: titleField.bounds, of: titleField, preferredEdge: .maxX)
  }

  func popoverDidClose(_ notification: Notification) {
    if notification.object as? NSPopover === inspectorPopover {
      inspectorPopover = nil
      if w.habitPropertiesPresented { w.habitPropertiesPresented = false }
    }
  }

  private func refresh() {
    let index = HabitIndex(w.catalog, activityFor: record.id)
    if let today = index.progress(record, on: .now) {
      if let cell = checkCell {
        cell.update(w: w, progress: today)
      } else {
        let cell = HabitCellView(w: w, progress: today, size: 22)
        cell.translatesAutoresizingMaskIntoConstraints = false
        checkCellHost.addSubview(cell)
        NSLayoutConstraint.activate([
          cell.leadingAnchor.constraint(equalTo: checkCellHost.leadingAnchor),
          cell.trailingAnchor.constraint(equalTo: checkCellHost.trailingAnchor),
          cell.topAnchor.constraint(equalTo: checkCellHost.topAnchor),
          cell.bottomAnchor.constraint(equalTo: checkCellHost.bottomAnchor),
        ])
        checkCell = cell
      }
      checkCellHost.isHidden = false
    } else {
      checkCellHost.isHidden = true
    }

    let showRoutine = w.addingHabitStep == record.id || record.habit?.steps?.isEmpty == false
    routineView.isHidden = !showRoutine
    if showRoutine { routineView.update(w: w, record: record, index: index) }

    historyView.update(w: w, record: record, index: index, anchor: anchor) { [weak self] next in
      self?.anchor = next
      self?.refresh()
    }

    let logs = index.activity
    activityRows.isHidden = logs.isEmpty
    if !logs.isEmpty {
      activityRows.update(entries: logs.prefix(activityLimit), habit: record.habit)
    }
    showMoreButton.isHidden = logs.count <= activityLimit

    if let task = record.habit?.sourceTask.flatMap({ w.item($0) }) {
      sourceTaskButton.isHidden = false
      sourceTaskButton.title = task.name
      sourceTaskButton.click = { [weak w] in w?.jump(task) }
    } else {
      sourceTaskButton.isHidden = true
    }
    needsLayout = true
  }

  private func save() {
    let currentTitle = titleField.value
    let currentDetails = detailsField.value
    guard var current = w.catalog.activeGroup(record.id),
      currentTitle != baseline.name || currentDetails != (baseline.habit?.details ?? "") else { return }
    guard current.name == baseline.name, current.habit?.details == baseline.habit?.details,
      current.habit?.detailRuns == baseline.habit?.detailRuns else {
      w.error = String(localized: "This habit changed on another device. Review your edits before leaving.")
      return
    }
    let trimmed = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { current.name = trimmed }
    current.habit?.details = currentDetails
    if currentDetails != (baseline.habit?.details ?? "") { current.habit?.detailRuns = nil }
    if current.name == baseline.name && current.habit == baseline.habit { return }
    if w.saveGroup(current) {
      baseline = current
      record = current
    }
  }
}

private final class HabitHistoryGridView: NSStackView, NSPopoverDelegate {
  private let heading = NSTextField(labelWithString: String(localized: "History"))
  private var controls: HabitWeekControlsView?
  private let headerRow = NSStackView()
  private let weeklySummary = NSTextField(labelWithString: "")
  private let grid = CalendarButtons.Grid()
  private var gridHeight: NSLayoutConstraint?
  private var popover: NSPopover?

  init() {
    super.init(frame: .zero)
    orientation = .vertical
    alignment = .leading
    spacing = 8
    heading.font = HaruTypography.inlineTitle
    heading.textColor = HaruColors.textPrimary
    headerRow.orientation = .horizontal
    headerRow.alignment = .centerY
    headerRow.spacing = 8
    weeklySummary.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    weeklySummary.textColor = HaruColors.textSecondary
    addArrangedSubview(headerRow)
    addArrangedSubview(weeklySummary)
    addArrangedSubview(grid)
    headerRow.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    grid.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    gridHeight = grid.heightAnchor.constraint(equalToConstant: 214)
    gridHeight?.isActive = true
  }
  required init?(coder: NSCoder) { nil }

  func update(w: TaskList, record: CollectionRecord, index: HabitIndex, anchor: Date, onAnchor: @escaping (Date) -> Void) {
    if let controls {
      controls.update(anchor: anchor)
    } else {
      let ctrl = HabitWeekControlsView(anchor: anchor, weeks: 4, onChange: { [weak self] next in
        self?.popover?.close()
        onAnchor(next)
      })
      controls = ctrl
      headerRow.addArrangedSubview(heading)
      headerRow.addArrangedSubview(NSView())
      headerRow.addArrangedSubview(ctrl)
    }

    if let current = index.progress(record, on: anchor), current.goal.schedule == .weekly {
      weeklySummary.stringValue = current.summary
      weeklySummary.isHidden = false
    } else {
      weeklySummary.isHidden = true
    }

    let dates = HabitWeekControlsView.dates(anchor: anchor, count: 7)
    let days = (-3...0).flatMap { week in
      dates.map { Calendar.current.date(byAdding: .weekOfYear, value: week, to: $0) ?? $0 }
    }
    let items: [CalendarButtons.Item] = days.enumerated().map { position, date in
      let progress = index.progress(record, on: date)
      let future = Calendar.current.compare(date, to: .now, toGranularity: .day) == .orderedDescending
      let mark: CalendarButtons.HistoryMark
      if let progress {
        if progress.amount > 0 {
          mark = progress.binary ? .checked : .amount(progress.amount.formatted())
        } else { mark = future ? .future : .open }
      } else { mark = .missing }
      return CalendarButtons.Item(
        title: date.formatted(.dateTime.day()),
        label: record.name + ", " + date.formatted(date: .complete, time: .omitted),
        value: progress.map { "\($0.amount), \($0.summary)" } ?? "–",
        selected: (progress?.amount ?? 0) > 0,
        current: Calendar.current.isDateInToday(date),
        disabled: progress == nil || future || record.habit?.paused == true,
        history: mark
      ) { [weak self] in
        guard let progress else { return }
        if progress.binary {
          w.checkIn(progress, amount: progress.amount == 0 ? 1 : 0)
        } else {
          self?.presentAmount(w: w, progress: progress, position: position)
        }
      }
    }
    let model = CalendarButtons(columns: 7, height: 46, gap: 2,
      weekdays: dates.map { $0.formatted(.dateTime.weekday(.abbreviated)) },
      names: dates.map { $0.formatted(.dateTime.weekday(.wide)) },
      items: items)
    gridHeight?.constant = model.total
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    grid.apply(model, accent: HaruColors.nativeAccent, fill: HaruColors.nativeAccent,
      enabled: record.habit?.stopped != true, rightToLeft: rtl)
  }

  private func presentAmount(w: TaskList, progress: HabitProgress, position: Int) {
    popover?.close()
    let popup = NSPopover()
    popup.behavior = .transient
    popup.delegate = self
    let editor = HabitAmountController(progress: progress) { [weak popup] amount in
      if w.checkIn(progress, amount: amount) { popup?.close() }
    }
    popup.contentViewController = editor
    popup.contentSize = editor.view.frame.size
    popover = popup
    let rtl = userInterfaceLayoutDirection == .rightToLeft
    let col = rtl ? 6 - position % 7 : position % 7
    let row = position / 7
    let step = (grid.bounds.width + 2) / 7
    let rect = CGRect(x: CGFloat(col) * step, y: 24 + CGFloat(row) * 48, width: max(1, step - 2), height: 46)
    popup.show(relativeTo: rect, of: grid, preferredEdge: .maxY)
  }

  func popoverDidClose(_ notification: Notification) {
    if notification.object as? NSPopover === popover { popover = nil }
  }
}
#else
final class HabitPhonePage: UIViewController {
  private let w: TaskList
  private var record: CollectionRecord
  private let detail: HabitDetail
  private var subscription: AnyCancellable?
  private weak var propertiesSheet: UIViewController?

  init(w: TaskList, record: CollectionRecord) {
    self.w = w
    self.record = record
    self.detail = HabitDetail(w: w, record: record)
    super.init(nibName: nil, bundle: nil)
  }
  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfaceBase
    navigationItem.title = record.name
    navigationItem.largeTitleDisplayMode = .never
    configureToolbar()

    detail.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(detail)
    NSLayoutConstraint.activate([
      detail.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      detail.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      detail.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      detail.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])

    subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
      self?.sync()
    }
  }

  private func configureToolbar() {
    let props = UIBarButtonItem(title: String(localized: "Properties"),
      image: UIImage(systemName: "slider.horizontal.3"), primaryAction: UIAction { [weak w] _ in
        w?.habitPropertiesPresented = true
      })
    let more = UIBarButtonItem(title: String(localized: "More habit actions"),
      image: UIImage(systemName: "ellipsis"), menu: buildMenu())
    navigationItem.rightBarButtonItems = [more, props]
  }

  private func buildMenu() -> UIMenu {
    let w = self.w
    let record = self.record
    var items: [UIAction] = []
    if w.selectedHabitID != record.id {
      items.append(UIAction(title: String(localized: "Open habit"), image: UIImage(systemName: "repeat.circle")) { _ in
        w.openHabit(record)
      })
    }
    items.append(UIAction(title: String(localized: "Properties"), image: UIImage(systemName: "sidebar.right")) { _ in
      if w.selectedHabitID != record.id { w.openHabit(record) }
      w.habitPropertiesPresented = true
    })
    if let url = URL(string: "haru-tasks://habits/" + record.id) {
      items.append(UIAction(title: String(localized: "Share habit link"), image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
        guard let self else { return }
        let share = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        share.popoverPresentationController?.barButtonItem = self.navigationItem.rightBarButtonItems?.first
        self.present(share, animated: true)
      })
    }
    if record.habit?.stopped != true {
      let paused = record.habit?.paused == true
      items.append(UIAction(title: paused ? String(localized: "Resume") : String(localized: "Pause"),
        image: UIImage(systemName: paused ? "play" : "pause")) { _ in
        w.editHabit(record.id) { $0.paused.toggle() }
      })
      if let goal = record.habit?.goals.last, goal.unit == .count && goal.target == 1 {
        items.append(UIAction(title: String(localized: "Add routine step"), image: UIImage(systemName: "checklist")) { _ in
          if w.selectedHabitID != record.id { w.openHabit(record) }
          w.addingHabitStep = record.id
        })
      }
      items.append(UIAction(title: String(localized: "Switch to recurring task"), image: UIImage(systemName: "repeat")) { _ in
        if let current = w.catalog.activeGroup(record.id) { w.stopTracking(current) }
      })
    }
    items.append(UIAction(title: String(localized: "Move to Trash"), image: UIImage(systemName: "trash"),
      attributes: .destructive) { _ in
      if let latest = w.catalog.activeGroup(record.id), w.trashCollection(latest) { w.selectedHabitID = nil }
    })
    return UIMenu(children: items)
  }

  private func sync() {
    if let latest = w.catalog.activeGroup(record.id) ?? w.catalog.groups(.habit).first(where: { $0.id == record.id }) {
      record = latest
      navigationItem.title = latest.name
      configureToolbar()
    }
    if w.habitPropertiesPresented && propertiesSheet == nil && presentedViewController == nil {
      let inspector = HabitInspector(w: w, record: record)
      inspector.navigationItem.title = String(localized: "Properties")
      inspector.navigationItem.largeTitleDisplayMode = .never
      inspector.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak w] _ in
        w?.habitPropertiesPresented = false
      })
      let nav = UINavigationController(rootViewController: inspector)
      nav.sheetPresentationController?.detents = [.medium(), .large()]
      nav.presentationController?.delegate = self
      propertiesSheet = nav
      present(nav, animated: true)
    } else if !w.habitPropertiesPresented, let sheet = propertiesSheet {
      sheet.dismiss(animated: true)
      propertiesSheet = nil
    }
  }
}

extension HabitPhonePage: UIAdaptivePresentationControllerDelegate {
  func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
    propertiesSheet = nil
    if w.habitPropertiesPresented { w.habitPropertiesPresented = false }
  }
}

final class HabitDetail: UIView {
  private let w: TaskList
  private var record: CollectionRecord
  private var baseline: CollectionRecord
  private var titleText: String
  private var detailsText: String
  private var anchor = Date()
  private var activityLimit = 12
  private var saveTask: Task<Void, Never>?
  private var subscription: AnyCancellable?

  private let scroll = UIScrollView()
  private let checkCellHost = UIView()
  private var checkCell: HabitCellView?
  private let titleField: TaskTitleField
  private let detailsField: TaskTitleField
  private let routineView = HabitRoutineView()
  private let historyView = HabitHistoryGridView()
  private let activityHeading = UILabel()
  private let activityRows = HabitActivityRowsView()
  private let showMoreButton = UIButton(type: .system)
  private let sourceTaskButton = UIButton(type: .system)
  private var sourceTask: Todo?
  private let createdLabel = UILabel()

  init(w: TaskList, record: CollectionRecord) {
    self.w = w
    self.record = record
    self.baseline = record
    self.titleText = record.name
    self.detailsText = record.habit?.details ?? ""
    self.titleField = TaskTitleField(value: record.name, placeholder: String(localized: "Habit name"),
      label: String(localized: "Habit name"))
    self.detailsField = TaskTitleField(value: record.habit?.details ?? "", placeholder: String(localized: "Add details…"),
      size: HaruTypography.body.pointSize, bold: false, multiline: true, label: String(localized: "Add details…"))
    super.init(frame: .zero)
    backgroundColor = HaruColors.surfaceBase

    scroll.keyboardDismissMode = .interactive
    scroll.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scroll)

    titleField.onEditingEnded = { [weak self] in self?.save() }
    detailsField.onEditingEnded = { [weak self] in self?.save() }

    activityHeading.text = String(localized: "Activity")
    activityHeading.font = HaruTypography.inlineTitle
    activityHeading.adjustsFontForContentSizeCategory = true
    activityHeading.textColor = HaruColors.textPrimary

    showMoreButton.setTitle(String(localized: "Show more"), for: .normal)
    showMoreButton.contentHorizontalAlignment = .leading
    showMoreButton.addAction(UIAction { [weak self] _ in
      self?.activityLimit += 12
      self?.refresh()
    }, for: .touchUpInside)

    sourceTaskButton.contentHorizontalAlignment = .leading
    sourceTaskButton.addAction(UIAction { [weak self] _ in
      if let self, let task = self.sourceTask { self.w.jump(task) }
    }, for: .touchUpInside)

    createdLabel.font = HaruTypography.supporting
    createdLabel.adjustsFontForContentSizeCategory = true
    createdLabel.textColor = HaruColors.textTertiary
    createdLabel.text = String(localized: "Created \(record.created?.formatted(date: .abbreviated, time: .shortened) ?? "")")

    let contentStack = UIStackView(arrangedSubviews: [
      titleField,
      detailsField,
      routineView,
      historyView,
      activityHeading,
      activityRows,
      showMoreButton,
      sourceTaskButton,
      createdLabel,
    ])
    contentStack.axis = .vertical
    contentStack.alignment = .fill
    contentStack.spacing = HaruMetrics.sectionGap
    contentStack.translatesAutoresizingMaskIntoConstraints = false

    checkCellHost.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(checkCellHost)
    scroll.addSubview(contentStack)

    NSLayoutConstraint.activate([
      scroll.topAnchor.constraint(equalTo: topAnchor),
      scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
      scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
      scroll.bottomAnchor.constraint(equalTo: bottomAnchor),

      checkCellHost.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
      checkCellHost.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 18),
      checkCellHost.widthAnchor.constraint(equalToConstant: 28),
      checkCellHost.heightAnchor.constraint(equalToConstant: 30),

      contentStack.leadingAnchor.constraint(equalTo: checkCellHost.trailingAnchor, constant: 12),
      contentStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
      contentStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
      contentStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -26),
      contentStack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -72),
    ])

    refresh()
    subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
      self?.syncFromModel()
    }
  }
  required init?(coder: NSCoder) { nil }

  override func willMove(toWindow newWindow: UIWindow?) {
    if newWindow == nil {
      saveTask?.cancel()
      save()
    }
    super.willMove(toWindow: newWindow)
  }

  private func scheduleSave() {
    saveTask?.cancel()
    saveTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(350))
      if !Task.isCancelled { self?.save() }
    }
  }

  private func syncFromModel() {
    if let latest = w.catalog.activeGroup(record.id) ?? w.catalog.groups(.habit).first(where: { $0.id == record.id }) {
      if titleField.value == baseline.name && detailsField.value == (baseline.habit?.details ?? "") {
        baseline = latest
        titleText = latest.name
        detailsText = latest.habit?.details ?? ""
        if !titleField.editing { titleField.field.text = titleText; titleField.value = titleText }
        if !detailsField.editing { detailsField.field.text = detailsText; detailsField.value = detailsText }
      }
      record = latest
    }
    if titleField.value != titleText || detailsField.value != detailsText {
      titleText = titleField.value
      detailsText = detailsField.value
      scheduleSave()
    }
    refresh()
  }

  private func refresh() {
    let index = HabitIndex(w.catalog, activityFor: record.id)
    if let today = index.progress(record, on: .now) {
      if let cell = checkCell {
        cell.update(w: w, progress: today)
      } else {
        let cell = HabitCellView(w: w, progress: today, size: 22)
        cell.translatesAutoresizingMaskIntoConstraints = false
        checkCellHost.addSubview(cell)
        NSLayoutConstraint.activate([
          cell.leadingAnchor.constraint(equalTo: checkCellHost.leadingAnchor),
          cell.trailingAnchor.constraint(equalTo: checkCellHost.trailingAnchor),
          cell.topAnchor.constraint(equalTo: checkCellHost.topAnchor),
          cell.bottomAnchor.constraint(equalTo: checkCellHost.bottomAnchor),
        ])
        checkCell = cell
      }
      checkCellHost.isHidden = false
    } else {
      checkCellHost.isHidden = true
    }

    let showRoutine = w.addingHabitStep == record.id || record.habit?.steps?.isEmpty == false
    routineView.isHidden = !showRoutine
    if showRoutine { routineView.update(w: w, record: record, index: index) }

    historyView.update(w: w, record: record, index: index, anchor: anchor) { [weak self] next in
      self?.anchor = next
      self?.refresh()
    }

    let logs = index.activity
    activityRows.isHidden = logs.isEmpty
    if !logs.isEmpty {
      activityRows.update(entries: logs.prefix(activityLimit), habit: record.habit)
    }
    showMoreButton.isHidden = logs.count <= activityLimit

    sourceTask = record.habit?.sourceTask.flatMap { w.item($0) }
    if let task = sourceTask {
      sourceTaskButton.isHidden = false
      sourceTaskButton.setTitle(task.name, for: .normal)
    } else {
      sourceTaskButton.isHidden = true
    }
  }

  private func save() {
    let currentTitle = titleField.value
    let currentDetails = detailsField.value
    guard var current = w.catalog.activeGroup(record.id),
      currentTitle != baseline.name || currentDetails != (baseline.habit?.details ?? "") else { return }
    guard current.name == baseline.name, current.habit?.details == baseline.habit?.details,
      current.habit?.detailRuns == baseline.habit?.detailRuns else {
      w.error = String(localized: "This habit changed on another device. Review your edits before leaving.")
      return
    }
    let trimmed = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty { current.name = trimmed }
    current.habit?.details = currentDetails
    if currentDetails != (baseline.habit?.details ?? "") { current.habit?.detailRuns = nil }
    if current.name == baseline.name && current.habit == baseline.habit { return }
    if w.saveGroup(current) {
      baseline = current
      record = current
    }
  }
}

private final class HabitHistoryGridView: UIStackView {
  private let heading = UILabel()
  private var controls: HabitWeekControlsView?
  private let headerStack = UIStackView()
  private let weeklySummary = UILabel()
  private let grid = CalendarButtons.Grid()
  private var gridHeight: NSLayoutConstraint?

  init() {
    super.init(frame: .zero)
    axis = .vertical
    alignment = .fill
    spacing = 8
    heading.text = String(localized: "History")
    heading.font = HaruTypography.inlineTitle
    heading.adjustsFontForContentSizeCategory = true
    heading.textColor = HaruColors.textPrimary
    headerStack.axis = .vertical
    headerStack.alignment = .fill
    headerStack.spacing = 4
    headerStack.addArrangedSubview(heading)
    weeklySummary.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
    weeklySummary.textColor = HaruColors.textSecondary
    addArrangedSubview(headerStack)
    addArrangedSubview(weeklySummary)
    addArrangedSubview(grid)
    gridHeight = grid.heightAnchor.constraint(equalToConstant: 214)
    gridHeight?.isActive = true
  }
  required init(coder: NSCoder) { super.init(coder: coder) }

  func update(w: TaskList, record: CollectionRecord, index: HabitIndex, anchor: Date, onAnchor: @escaping (Date) -> Void) {
    if let controls {
      controls.update(anchor: anchor)
    } else {
      let ctrl = HabitWeekControlsView(anchor: anchor, weeks: 4, onChange: onAnchor)
      controls = ctrl
      headerStack.addArrangedSubview(ctrl)
    }

    if let current = index.progress(record, on: anchor), current.goal.schedule == .weekly {
      weeklySummary.text = current.summary
      weeklySummary.isHidden = false
    } else {
      weeklySummary.isHidden = true
    }

    let dates = HabitWeekControlsView.dates(anchor: anchor, count: 7)
    let days = (-3...0).flatMap { week in
      dates.map { Calendar.current.date(byAdding: .weekOfYear, value: week, to: $0) ?? $0 }
    }
    let items: [CalendarButtons.Item] = days.enumerated().map { position, date in
      let progress = index.progress(record, on: date)
      let future = Calendar.current.compare(date, to: .now, toGranularity: .day) == .orderedDescending
      let mark: CalendarButtons.HistoryMark
      if let progress {
        if progress.amount > 0 {
          mark = progress.binary ? .checked : .amount(progress.amount.formatted())
        } else { mark = future ? .future : .open }
      } else { mark = .missing }
      return CalendarButtons.Item(
        title: date.formatted(.dateTime.day()),
        label: record.name + ", " + date.formatted(date: .complete, time: .omitted),
        value: progress.map { "\($0.amount), \($0.summary)" } ?? "–",
        selected: (progress?.amount ?? 0) > 0,
        current: Calendar.current.isDateInToday(date),
        disabled: progress == nil || future || record.habit?.paused == true,
        history: mark
      ) { [weak self] in
        guard let progress else { return }
        if progress.binary {
          w.checkIn(progress, amount: progress.amount == 0 ? 1 : 0)
        } else {
          self?.presentAmount(w: w, progress: progress, position: position)
        }
      }
    }
    let model = CalendarButtons(columns: 7, height: 46, gap: 2,
      weekdays: dates.map { $0.formatted(.dateTime.weekday(.abbreviated)) },
      names: dates.map { $0.formatted(.dateTime.weekday(.wide)) },
      items: items)
    gridHeight?.constant = model.total
    let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    grid.apply(model, accent: Kind.tasks.tint, fill: Kind.tasks.tint,
      enabled: record.habit?.stopped != true, rightToLeft: rtl)
  }

  private func presentAmount(w: TaskList, progress: HabitProgress, position: Int) {
    var next: UIResponder? = self
    while let responder = next, !(responder is UIViewController) { next = responder.next }
    guard let parent = next as? UIViewController, parent.presentedViewController == nil else { return }
    let editor = HabitAmountEditorController(w: w, progress: progress)
    let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    let col = rtl ? 6 - position % 7 : position % 7
    let row = position / 7
    let step = (grid.bounds.width + 2) / 7
    let rect = CGRect(x: CGFloat(col) * step, y: 24 + CGFloat(row) * 48, width: max(1, step - 2), height: 46)
    editor.popoverPresentationController?.sourceView = grid
    editor.popoverPresentationController?.sourceRect = rect
    parent.present(editor, animated: true)
  }
}
#endif
#endif
