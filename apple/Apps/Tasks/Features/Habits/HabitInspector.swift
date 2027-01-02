#if TASKS
import Combine
import Foundation
#if os(macOS)
import AppKit

final class HabitTimeControlView: NSView, NSPopoverDelegate {
  private let labelTitle: String
  private var minute: Int?
  private let onChange: (Int?) -> Void
  private let button: BoardButton
  private var popover: NSPopover?

  init(title: String, minute: Int?, onChange: @escaping (Int?) -> Void) {
    self.labelTitle = title
    self.minute = minute
    self.onChange = onChange
    self.button = BoardButton("", symbol: nil) {}
    super.init(frame: .zero)
    button.font = HaruTypography.compactControl
    button.setAccessibilityLabel(title)
    button.click = { [weak self] in self?.openPopover() }
    button.translatesAutoresizingMaskIntoConstraints = false
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight),
    ])
    update(minute: minute)
  }
  required init?(coder: NSCoder) { nil }

  func update(minute: Int?) {
    self.minute = minute
    let time = minute.flatMap { Calendar.current.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: .now) }
    button.title = time?.formatted(date: .omitted, time: .shortened) ?? String(localized: "None")
    button.contentTintColor = time == nil ? HaruColors.textTertiary : HaruColors.textPrimary
  }

  private func openPopover() {
    if let popover, popover.isShown { popover.close(); return }
    let controller = HabitTimePopoverController(minute: minute ?? 540, onClear: { [weak self] in
      self?.popover?.close()
      self?.onChange(nil)
    }, onDone: { [weak self] value in
      self?.popover?.close()
      self?.onChange(value)
    })
    let popup = NSPopover()
    popup.behavior = .transient
    popup.delegate = self
    popup.contentViewController = controller
    popup.contentSize = controller.preferredContentSize
    popover = popup
    popup.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
  }

  func popoverDidClose(_ notification: Notification) {
    if notification.object as? NSPopover === popover { popover = nil }
  }
}

private final class HabitTimePopoverController: NSViewController {
  private let initialMinute: Int
  private let onClear: () -> Void
  private let onDone: (Int) -> Void
  private let picker = NSDatePicker()

  init(minute: Int, onClear: @escaping () -> Void, onDone: @escaping (Int) -> Void) {
    self.initialMinute = minute
    self.onClear = onClear
    self.onDone = onDone
    super.init(nibName: nil, bundle: nil)
    preferredContentSize = CGSize(width: 200, height: 100)
  }
  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let root = DesktopSurface(HaruColors.surfacePopover)
    root.frame = CGRect(origin: .zero, size: preferredContentSize)
    picker.datePickerElements = .hourMinute
    picker.datePickerStyle = .textFieldAndStepper
    picker.dateValue = Calendar.current.date(bySettingHour: initialMinute / 60, minute: initialMinute % 60, second: 0, of: .now) ?? Date()

    let clear = NSButton(title: String(localized: "Clear"), target: self, action: #selector(clearTapped))
    clear.bezelStyle = .rounded
    let done = NSButton(title: String(localized: "Done"), target: self, action: #selector(doneTapped))
    done.bezelStyle = .rounded
    done.keyEquivalent = "\r"
    let buttons = NSStackView(views: [clear, NSView(), done])
    buttons.orientation = .horizontal

    let stack = NSStackView(views: [picker, buttons])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
      stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
      stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
      buttons.widthAnchor.constraint(equalTo: stack.widthAnchor),
    ])
    view = root
  }

  @objc private func clearTapped() { onClear() }
  @objc private func doneTapped() {
    let comps = Calendar.current.dateComponents([.hour, .minute], from: picker.dateValue)
    onDone((comps.hour ?? 0) * 60 + (comps.minute ?? 0))
  }
}

final class HabitInspector: TaskFormController, RetainedSurface {
  private let w: TaskList
  private let recordID: String
  private var subscription: AnyCancellable?
  private var panel: BoardPanel?
  private var lastRevision: Int = -1
  private var active = true
  private var refreshWhenActive = false
  private var pendingForce = false

  init(w: TaskList, record: CollectionRecord) {
    self.w = w
    self.recordID = record.id
    super.init(nibName: nil, bundle: nil)
    refresh(force: true)
    installSubscription()
  }
  required init?(coder: NSCoder) { nil }

  func activate() {
    guard !active else { return }
    active = true
    installSubscription()
    guard refreshWhenActive else { return }
    let force = pendingForce
    refreshWhenActive = false
    pendingForce = false
    refresh(force: force)
  }

  func deactivate() {
    guard active else { return }
    active = false
    refreshWhenActive = true
    subscription?.cancel()
    subscription = nil
    panel?.close()
    panel = nil
  }

  private func installSubscription() {
    subscription?.cancel()
    subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
      guard let self else { return }
      self.refresh(force: false)
    }
  }

  private func refresh(force: Bool) {
    guard active else {
      refreshWhenActive = true
      pendingForce = pendingForce || force
      return
    }
    guard let record = w.catalog.activeGroup(recordID) ?? w.catalog.groups(.habit).first(where: { $0.id == recordID }),
      let habit = record.habit else { return }
    guard force || record.revision != lastRevision else { return }
    lastRevision = record.revision
    form.clear()
    let disabled = habit.stopped == true

    func row(_ title: String, icon: String, control: NSView) {
      let line = NSStackView()
      line.orientation = .horizontal
      line.alignment = .centerY
      line.spacing = 8
      let glyph = NSImageView(image: NSImage(systemSymbolName: icon, accessibilityDescription: nil) ?? NSImage())
      glyph.contentTintColor = HaruColors.textSecondary
      glyph.widthAnchor.constraint(equalToConstant: 16).isActive = true
      let name = NSTextField(labelWithString: title)
      name.font = HaruTypography.propertyLabel
      name.textColor = HaruColors.textSecondary
      name.widthAnchor.constraint(equalToConstant: HaruMetrics.propertyLabelWidth).isActive = true
      line.addArrangedSubview(glyph)
      line.addArrangedSubview(name)
      line.addArrangedSubview(control)
      if disabled { line.alphaValue = 0.5 }
      form.append(line)
    }

    let goalControl = HabitGoalControl(goal: habit.goals.last ?? HabitGoal()) { [weak w] updated in
      w?.changeGoal(record.id, to: updated)
    }
    row(String(localized: "Schedule"), icon: "repeat", control: goalControl)

    if habit.goals.last?.schedule != .weekly {
      let timeControl = HabitTimeControlView(title: String(localized: "Planned time"), minute: habit.plannedMinute) { [weak w] value in
        w?.editHabit(record.id) { $0.plannedMinute = value }
      }
      row(String(localized: "Time"), icon: "clock", control: timeControl)
    } else {
      let picker = NSDatePicker()
      picker.datePickerElements = [.yearMonthDay, .hourMinute]
      picker.datePickerStyle = .textFieldAndStepper
      picker.dateValue = Date()
      let planButton = BoardButton(String(localized: "Plan"), symbol: "calendar.badge.plus") { [weak w, weak picker] in
        guard let picker else { return }
        _ = w?.planHabit(record.id, on: picker.dateValue, timed: true)
      }
      let planRow = NSStackView(views: [picker, planButton])
      planRow.orientation = .horizontal
      planRow.spacing = 6
      row(String(localized: "Plan"), icon: "calendar.badge.plus", control: planRow)
    }

    let durations = [0, 5, 10, 15, 20, 25, 30, 45, 60, 90, 120]
    let durationPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    durationPopup.font = HaruTypography.compactControl
    durationPopup.addItems(withTitles: durations.map { $0 == 0 ? String(localized: "None") : "\($0) min" })
    if let current = habit.duration, let idx = durations.firstIndex(of: current) {
      durationPopup.selectItem(at: idx)
    } else {
      durationPopup.selectItem(at: 0)
    }
    durationPopup.target = self
    durationPopup.action = #selector(durationChanged(_:))
    row(String(localized: "Duration"), icon: "timer", control: durationPopup)

    let reminderControl = HabitTimeControlView(title: String(localized: "Reminder"), minute: habit.reminderMinute) { [weak w] value in
      w?.editHabit(record.id) { $0.reminderMinute = value }
    }
    row(String(localized: "Reminder"), icon: "bell", control: reminderControl)

    let startPicker = NSDatePicker()
    startPicker.datePickerElements = .yearMonthDay
    startPicker.datePickerStyle = .textFieldAndStepper
    startPicker.dateValue = habit.goals.first.flatMap { HabitGoal.localDate($0.from) } ?? Date()
    startPicker.target = self
    startPicker.action = #selector(startDateChanged(_:))
    row(String(localized: "Start"), icon: "calendar", control: startPicker)

    let endContainer = NSStackView()
    endContainer.orientation = .horizontal
    endContainer.spacing = 6
    let endPicker = NSDatePicker()
    endPicker.datePickerElements = .yearMonthDay
    endPicker.datePickerStyle = .textFieldAndStepper
    endPicker.dateValue = habit.endDay.flatMap(HabitGoal.localDate) ?? Date()
    endPicker.target = self
    endPicker.action = #selector(endDateChanged(_:))
    endContainer.addArrangedSubview(endPicker)
    if habit.endDay != nil {
      let clearEnd = BoardButton(String(localized: "Clear"), symbol: "xmark.circle") { [weak w] in
        w?.editHabit(record.id) { $0.endDay = nil }
      }
      endContainer.addArrangedSubview(clearEnd)
    }
    row(String(localized: "End"), icon: "calendar", control: endContainer)

    let listControl = HabitListControl(catalog: w.catalog, selection: habit.listID) { [weak w] id in
      w?.editHabit(record.id) { $0.listID = id }
    }
    row(String(localized: "List"), icon: "folder", control: listControl)

    let tags = w.catalog.groups(.tag)
    let selectedTags = Set(habit.labels ?? [])
    let tagNames = tags.filter { selectedTags.contains($0.id) }.map(\.name)
    let labelsButton = BoardButton(tagNames.isEmpty ? String(localized: "Add label") : tagNames.joined(separator: ", "), symbol: "tag") {}
    labelsButton.font = HaruTypography.compactControl
    labelsButton.contentTintColor = tagNames.isEmpty ? HaruColors.textTertiary : HaruColors.textPrimary
    labelsButton.click = { [weak self, weak labelsButton] in
      guard let self, let labelsButton else { return }
      let items = tags.map { tag in
        BoardAction(tag.name, selectedTags.contains(tag.id) ? "checkmark.circle.fill" : "circle") { [weak w = self.w] in
          w?.editHabit(record.id) { $0.labels = Set($0.labels ?? []).symmetricDifference([tag.id]).sorted() }
        }
      }
      let menu = BoardPanel(actions: items, width: 240)
      self.panel = menu
      menu.show(from: labelsButton, rect: labelsButton.bounds)
    }
    row(String(localized: "Labels"), icon: "tag", control: labelsButton)

    if let goal = habit.goals.last, goal.unit == .count,
      goal.target == 1 || (goal.schedule == .weekly && goal.target <= 7) {
      row(String(localized: "Check in"), icon: "bolt", control: HabitActivityPicker(w: w, id: record.id))
    }

    row(String(localized: "Widget"), icon: "rectangle.grid.2x2", control: HabitWidgetPreference(w: w, id: record.id))

    let connectButton = BoardButton(String(localized: "Connect task"), symbol: "link") {}
    connectButton.font = HaruTypography.compactControl
    connectButton.click = { [weak self, weak connectButton] in
      guard let self, let connectButton else { return }
      let selected = Set(habit.connections ?? [])
      let items = self.w.items.filter { !$0.trashed }.map { task in
        BoardAction(task.name, selected.contains(task.id) ? "checkmark.circle.fill" : "circle") { [weak w = self.w] in
          w?.editHabit(record.id) { $0.connections = Array(Set($0.connections ?? []).symmetricDifference([task.id])) }
        }
      }
      let menu = BoardPanel(actions: items, width: 260)
      self.panel = menu
      menu.show(from: connectButton, rect: connectButton.bounds)
    }
    row(String(localized: "Related"), icon: "link", control: connectButton)

    for task in (habit.connections ?? []).compactMap({ w.item($0) }) {
      form.button(task.name, "circle") { [weak w] in w?.jump(task) }
    }
  }

  @objc private func durationChanged(_ sender: NSPopUpButton) {
    let durations = [0, 5, 10, 15, 20, 25, 30, 45, 60, 90, 120]
    let idx = sender.indexOfSelectedItem
    guard durations.indices.contains(idx) else { return }
    let value = durations[idx]
    w.editHabit(recordID) { $0.duration = value == 0 ? nil : value }
  }

  @objc private func startDateChanged(_ sender: NSDatePicker) {
    guard let record = w.catalog.activeGroup(recordID) else { return }
    w.setHabitBoundary(record, date: sender.dateValue, start: true)
  }

  @objc private func endDateChanged(_ sender: NSDatePicker) {
    guard let record = w.catalog.activeGroup(recordID) else { return }
    w.setHabitBoundary(record, date: sender.dateValue, start: false)
  }
}
#else
import UIKit

final class HabitTimeControlView: UIView {
  private let labelTitle: String
  private var minute: Int?
  private let onChange: (Int?) -> Void
  private let button = UIButton(type: .system)

  init(title: String, minute: Int?, onChange: @escaping (Int?) -> Void) {
    self.labelTitle = title
    self.minute = minute
    self.onChange = onChange
    super.init(frame: .zero)
    button.accessibilityLabel = title
    button.contentHorizontalAlignment = .leading
    button.addTarget(self, action: #selector(openPopover), for: .touchUpInside)
    button.translatesAutoresizingMaskIntoConstraints = false
    addSubview(button)
    NSLayoutConstraint.activate([
      button.leadingAnchor.constraint(equalTo: leadingAnchor),
      button.trailingAnchor.constraint(equalTo: trailingAnchor),
      button.topAnchor.constraint(equalTo: topAnchor),
      button.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget),
    ])
    update(minute: minute)
  }
  required init?(coder: NSCoder) { nil }

  func update(minute: Int?) {
    self.minute = minute
    let time = minute.flatMap { Calendar.current.date(bySettingHour: $0 / 60, minute: $0 % 60, second: 0, of: .now) }
    button.setTitle(time?.formatted(date: .omitted, time: .shortened) ?? String(localized: "None"), for: .normal)
    button.setTitleColor(time == nil ? HaruColors.textTertiary : HaruColors.textPrimary, for: .normal)
  }

  @objc private func openPopover() {
    var next: UIResponder? = self
    while let responder = next, !(responder is UIViewController) { next = responder.next }
    guard let parent = next as? UIViewController, parent.presentedViewController == nil else { return }
    let editor = HabitTimePopoverController(minute: minute ?? 540, onClear: { [weak self] in
      self?.onChange(nil)
    }, onDone: { [weak self] value in
      self?.onChange(value)
    })
    editor.popoverPresentationController?.sourceView = button
    editor.popoverPresentationController?.sourceRect = button.bounds
    parent.present(editor, animated: true)
  }
}

private final class HabitTimePopoverController: UIViewController, UIPopoverPresentationControllerDelegate {
  private let initialMinute: Int
  private let onClear: () -> Void
  private let onDone: (Int) -> Void
  private let picker = UIDatePicker()

  init(minute: Int, onClear: @escaping () -> Void, onDone: @escaping (Int) -> Void) {
    self.initialMinute = minute
    self.onClear = onClear
    self.onDone = onDone
    super.init(nibName: nil, bundle: nil)
    modalPresentationStyle = .popover
    popoverPresentationController?.delegate = self
  }
  required init?(coder: NSCoder) { nil }

  func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = HaruColors.surfacePopover
    picker.datePickerMode = .time
    picker.preferredDatePickerStyle = .wheels
    picker.date = Calendar.current.date(bySettingHour: initialMinute / 60, minute: initialMinute % 60, second: 0, of: .now) ?? Date()

    let clear = UIButton(type: .system)
    clear.setTitle(String(localized: "Clear"), for: .normal)
    clear.addAction(UIAction { [weak self] _ in self?.dismiss(animated: true); self?.onClear() }, for: .touchUpInside)
    let done = UIButton(type: .system)
    done.setTitle(String(localized: "Done"), for: .normal)
    done.addAction(UIAction { [weak self] _ in
      guard let self else { return }
      let comps = Calendar.current.dateComponents([.hour, .minute], from: self.picker.date)
      let value = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
      self.dismiss(animated: true)
      self.onDone(value)
    }, for: .touchUpInside)
    let buttons = UIStackView(arrangedSubviews: [clear, UIView(), done])
    buttons.axis = .horizontal

    let stack = UIStackView(arrangedSubviews: [picker, buttons])
    stack.axis = .vertical
    stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
      stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
    ])
    preferredContentSize = CGSize(width: 280, height: 260)
  }
}

final class HabitInspector: TaskFormController, RetainedSurface {
  private let w: TaskList
  private let recordID: String
  private var subscription: AnyCancellable?
  private var lastRevision: Int = -1
  private var active = true
  private var refreshWhenActive = false
  private var pendingForce = false

  init(w: TaskList, record: CollectionRecord) {
    self.w = w
    self.recordID = record.id
    super.init(nibName: nil, bundle: nil)
    title = String(localized: "Properties")
  }
  required init?(coder: NSCoder) { nil }

  func activate() {
    guard !active else { return }
    active = true
    installSubscription()
    guard refreshWhenActive else { return }
    let force = pendingForce
    refreshWhenActive = false
    pendingForce = false
    refresh(force: force)
  }

  func deactivate() {
    guard active else { return }
    active = false
    refreshWhenActive = true
    subscription?.cancel()
    subscription = nil
  }

  private func installSubscription() {
    guard active else { return }
    subscription?.cancel()
    subscription = w.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
      guard let self else { return }
      self.refresh(force: false)
    }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    refresh(force: true)
    installSubscription()
  }

  private func refresh(force: Bool) {
    guard active else {
      refreshWhenActive = true
      pendingForce = pendingForce || force
      return
    }
    guard let record = w.catalog.activeGroup(recordID) ?? w.catalog.groups(.habit).first(where: { $0.id == recordID }),
      let habit = record.habit else { return }
    guard force || record.revision != lastRevision else { return }
    lastRevision = record.revision
    form.clear()
    let disabled = habit.stopped == true

    func row(_ title: String, icon: String, control: UIView) {
      let glyph = UIImageView(image: UIImage(systemName: icon))
      glyph.tintColor = HaruColors.textSecondary
      glyph.contentMode = .scaleAspectFit
      glyph.widthAnchor.constraint(equalToConstant: 20).isActive = true
      let name = UILabel()
      name.text = title
      name.font = HaruTypography.propertyLabel
      name.adjustsFontForContentSizeCategory = true
      name.textColor = HaruColors.textSecondary
      name.widthAnchor.constraint(equalToConstant: HaruMetrics.propertyLabelWidth).isActive = true
      let line = UIStackView(arrangedSubviews: [glyph, name, control])
      line.axis = .horizontal
      line.alignment = .center
      line.spacing = 8
      line.isUserInteractionEnabled = !disabled
      line.alpha = disabled ? 0.5 : 1
      form.append(line)
    }

    let goalControl = HabitGoalControl(goal: habit.goals.last ?? HabitGoal()) { [weak w] updated in
      w?.changeGoal(record.id, to: updated)
    }
    row(String(localized: "Schedule"), icon: "repeat", control: goalControl)

    if habit.goals.last?.schedule != .weekly {
      let timeControl = HabitTimeControlView(title: String(localized: "Planned time"), minute: habit.plannedMinute) { [weak w] value in
        w?.editHabit(record.id) { $0.plannedMinute = value }
      }
      row(String(localized: "Time"), icon: "clock", control: timeControl)
    } else {
      let picker = UIDatePicker()
      picker.datePickerMode = .dateAndTime
      picker.addAction(UIAction { [weak w, weak picker] _ in
        guard let picker else { return }
        _ = w?.planHabit(record.id, on: picker.date, timed: true)
      }, for: .valueChanged)
      row(String(localized: "Plan"), icon: "calendar.badge.plus", control: picker)
    }

    let durations = [0, 5, 10, 15, 20, 25, 30, 45, 60, 90, 120]
    let durationButton = UIButton(type: .system)
    durationButton.showsMenuAsPrimaryAction = true
    durationButton.changesSelectionAsPrimaryAction = true
    durationButton.contentHorizontalAlignment = .leading
    durationButton.menu = UIMenu(children: durations.map { mins in
      UIAction(title: mins == 0 ? String(localized: "None") : "\(mins) min", state: (habit.duration ?? 0) == mins ? .on : .off) { [weak w] _ in
        w?.editHabit(record.id) { $0.duration = mins == 0 ? nil : mins }
      }
    })
    row(String(localized: "Duration"), icon: "timer", control: durationButton)

    let reminderControl = HabitTimeControlView(title: String(localized: "Reminder"), minute: habit.reminderMinute) { [weak w] value in
      w?.editHabit(record.id) { $0.reminderMinute = value }
    }
    row(String(localized: "Reminder"), icon: "bell", control: reminderControl)

    let startPicker = UIDatePicker()
    startPicker.datePickerMode = .date
    startPicker.date = habit.goals.first.flatMap { HabitGoal.localDate($0.from) } ?? Date()
    startPicker.addAction(UIAction { [weak w, weak startPicker] _ in
      guard let startPicker else { return }
      w?.setHabitBoundary(record, date: startPicker.date, start: true)
    }, for: .valueChanged)
    row(String(localized: "Start"), icon: "calendar", control: startPicker)

    let endPicker = UIDatePicker()
    endPicker.datePickerMode = .date
    endPicker.date = habit.endDay.flatMap(HabitGoal.localDate) ?? Date()
    endPicker.addAction(UIAction { [weak w, weak endPicker] _ in
      guard let endPicker else { return }
      w?.setHabitBoundary(record, date: endPicker.date, start: false)
    }, for: .valueChanged)
    let endRow = UIStackView(arrangedSubviews: [endPicker])
    endRow.axis = .horizontal
    endRow.spacing = 6
    if habit.endDay != nil {
      let clear = UIButton(type: .system)
      clear.setImage(UIImage(systemName: "xmark.circle"), for: .normal)
      clear.addAction(UIAction { [weak w] _ in w?.editHabit(record.id) { $0.endDay = nil } }, for: .touchUpInside)
      endRow.addArrangedSubview(clear)
    }
    row(String(localized: "End"), icon: "calendar", control: endRow)

    let listControl = HabitListControl(catalog: w.catalog, selection: habit.listID) { [weak w] id in
      w?.editHabit(record.id) { $0.listID = id }
    }
    row(String(localized: "List"), icon: "folder", control: listControl)

    let tags = w.catalog.groups(.tag)
    let selectedTags = Set(habit.labels ?? [])
    let tagNames = tags.filter { selectedTags.contains($0.id) }.map(\.name)
    let labelsButton = UIButton(type: .system)
    labelsButton.setTitle(tagNames.isEmpty ? String(localized: "Add label") : tagNames.joined(separator: ", "), for: .normal)
    labelsButton.setTitleColor(tagNames.isEmpty ? HaruColors.textTertiary : HaruColors.textPrimary, for: .normal)
    labelsButton.contentHorizontalAlignment = .leading
    labelsButton.showsMenuAsPrimaryAction = true
    labelsButton.menu = UIMenu(children: tags.map { tag in
      UIAction(title: tag.name, image: UIImage(systemName: "tag"), state: selectedTags.contains(tag.id) ? .on : .off) { [weak w] _ in
        w?.editHabit(record.id) { $0.labels = Set($0.labels ?? []).symmetricDifference([tag.id]).sorted() }
      }
    })
    row(String(localized: "Labels"), icon: "tag", control: labelsButton)

    if let goal = habit.goals.last, goal.unit == .count,
      goal.target == 1 || (goal.schedule == .weekly && goal.target <= 7) {
      row(String(localized: "Check in"), icon: "bolt", control: HabitActivityPicker(w: w, id: record.id))
    }

    row(String(localized: "Widget"), icon: "rectangle.grid.2x2", control: HabitWidgetPreference(w: w, id: record.id))

    let selectedTasks = Set(habit.connections ?? [])
    let connectButton = UIButton(type: .system)
    connectButton.setTitle(String(localized: "Connect task"), for: .normal)
    connectButton.contentHorizontalAlignment = .leading
    connectButton.showsMenuAsPrimaryAction = true
    connectButton.menu = UIMenu(children: w.items.filter { !$0.trashed }.map { task in
      UIAction(title: task.name, image: UIImage(systemName: "circle"), state: selectedTasks.contains(task.id) ? .on : .off) { [weak w] _ in
        w?.editHabit(record.id) { $0.connections = Array(Set($0.connections ?? []).symmetricDifference([task.id])) }
      }
    })
    row(String(localized: "Related"), icon: "link", control: connectButton)

    for task in (habit.connections ?? []).compactMap({ w.item($0) }) {
      form.button(task.name, "circle") { [weak self, weak w] in self?.close(); w?.jump(task) }
    }
  }
}
#endif
#endif
