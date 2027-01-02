#if TASKS
#if os(macOS)
import AppKit

/// Explicit layout intent for views arranged in a `TaskForm`.
/// Intrinsic controls (buttons, chips, menu triggers) hug their content;
/// flexible fields, editors, labels and property rows fill the form width.
enum TaskFormSizing {
  case intrinsic
  case flexible
}

class TaskForm: NSStackView {
  init() {
    super.init(frame: .zero)
    orientation = .vertical
    alignment = .leading
    spacing = 8
  }
  required init?(coder: NSCoder) { nil }
  func append(_ view: NSView, height: CGFloat? = nil, sizing: TaskFormSizing? = nil) {
    addArrangedSubview(view)
    view.translatesAutoresizingMaskIntoConstraints = false
    switch sizing ?? defaultSizing(for: view) {
    case .intrinsic:
      view.setContentHuggingPriority(.required, for: .horizontal)
    case .flexible:
      view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
    if let height { view.heightAnchor.constraint(equalToConstant: height).isActive = true }
  }
  private func defaultSizing(for view: NSView) -> TaskFormSizing {
    if view is NSButton || view is HaruSelectionTrigger { return .intrinsic }
    return .flexible
  }
  func label(_ text: String, heading: Bool = false) {
    let field = NSTextField(wrappingLabelWithString: text)
    field.font = heading ? HaruTypography.inlineTitle : HaruTypography.input
    field.textColor = heading ? HaruColors.textPrimary : HaruColors.textSecondary
    append(field, sizing: .flexible)
  }
  func button(_ title: String, _ icon: String? = nil, primary: Bool = false, run: @escaping () -> Void) {
    let displayTitle = (icon != nil && !title.isEmpty) ? " " + title : title
    let button = BoardButton(displayTitle, symbol: icon, click: run)
    button.focusRingType = .none
    button.font = HaruTypography.controlMedium
    button.contentTintColor = primary ? HaruColors.onPrimaryAction : HaruColors.textPrimary
    if primary {
      button.alignment = .center
      button.bezelStyle = .rounded
      button.isBordered = true
      button.bezelColor = HaruColors.primaryAction
      button.keyEquivalent = "\r"
    }
    append(button, height: HaruMetrics.compactControlHeight, sizing: .intrinsic)
  }
  func text(_ hint: String, value: String = "", changed: @escaping (String) -> Void) {
    let field = TaskInput(string: value)
    field.placeholderString = hint
    field.changed = changed
    field.font = HaruTypography.input
    field.bezelStyle = .roundedBezel
    field.setAccessibilityLabel(hint)
    append(field, height: HaruMetrics.controlHeight, sizing: .flexible)
  }
  func date(_ value: Date, label: String = String(localized: "Date"), change: @escaping (Date) -> Void) {
    let field = TaskDateInput()
    field.datePickerElements = [.yearMonthDay, .hourMinute]
    field.dateValue = value
    field.setAccessibilityLabel(label)
    field.change = change
    field.target = field
    field.action = #selector(TaskDateInput.selected)
    append(field, sizing: .flexible)
  }
  func choice(_ title: String, _ options: [String], index: Int, change: @escaping (Int) -> Void) {
    let field = TaskChoice(frame: .zero, pullsDown: false)
    field.addItems(withTitles: options)
    field.setAccessibilityLabel(title)
    if options.indices.contains(index) { field.selectItem(at: index) }
    field.target = field
    field.action = #selector(TaskChoice.selected)
    field.change = change
    append(field, sizing: .intrinsic)
  }
  func clear() { arrangedSubviews.forEach { $0.removeFromSuperview() } }
}

private final class TaskInput: NSTextField {
  var changed: ((String) -> Void)?
  override func textDidChange(_ note: Notification) {
    super.textDidChange(note)
    if (currentEditor() as? NSTextView)?.hasMarkedText() != true { changed?(stringValue) }
  }
}
private final class TaskDateInput: NSDatePicker {
  var change: ((Date) -> Void)?
  @objc func selected() { change?(dateValue) }
}
private final class TaskChoice: NSPopUpButton {
  var change: ((Int) -> Void)?
  @objc func selected() { change?(indexOfSelectedItem) }
}

/// Native labeled hour/minute control used by task scheduling and calendar editors.
final class TaskClockControl: NSView {
  var label: String {
    didSet {
      labelField.stringValue = label
      picker.setAccessibilityLabel(label)
    }
  }
  var time: Date {
    didSet { if picker.dateValue != time { picker.dateValue = time } }
  }
  var onChange: ((Date) -> Void)?

  private let labelField = NSTextField(labelWithString: "")
  private let picker = NSDatePicker()
  private let calendar: Calendar

  init(label: String, time: Date, calendar: Calendar = .current, onChange: ((Date) -> Void)? = nil) {
    self.label = label
    self.time = time
    self.onChange = onChange
    self.calendar = calendar
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    labelField.stringValue = label
    labelField.font = HaruTypography.compactControl
    labelField.textColor = HaruColors.textSecondary
    labelField.setAccessibilityElement(false)
    labelField.setContentHuggingPriority(.defaultLow, for: .horizontal)
    picker.datePickerElements = .hourMinute
    picker.datePickerStyle = .textFieldAndStepper
    picker.calendar = calendar
    picker.dateValue = time
    picker.setAccessibilityLabel(label)
    picker.target = self
    picker.action = #selector(changed(_:))
    picker.setContentHuggingPriority(.required, for: .horizontal)
    let row = NSStackView(views: [labelField, picker])
    row.orientation = .horizontal
    row.alignment = .centerY
    row.spacing = HaruMetrics.iconTextSpacing
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor),
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruControlScale.compact.minHeight),
    ])
  }

  required init?(coder: NSCoder) { nil }

  @objc private func changed(_ sender: NSDatePicker) {
    let next = combined(sender.dateValue)
    time = next
    onChange?(next)
  }

  private func combined(_ picked: Date) -> Date {
    let parts = calendar.dateComponents([.hour, .minute], from: picked)
    return calendar.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: 0, of: time) ?? picked
  }
}

private final class FlippedFormContainer: NSView {
  override var isFlipped: Bool { true }
}

class TaskFormController: NSViewController {
  let form = TaskForm()
  var closeAction: (() -> Void)?
  override func loadView() {
    let root = DesktopSurface(HaruColors.surfaceBase)
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    let container = FlippedFormContainer()
    container.translatesAutoresizingMaskIntoConstraints = false
    form.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(form)
    scroll.documentView = container
    scroll.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
      scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
      scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
      container.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
      container.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
      container.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
      form.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      form.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      form.topAnchor.constraint(equalTo: container.topAnchor),
      form.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    preferredContentSize = CGSize(width: 420, height: 480)
    root.frame.size = preferredContentSize
    view = root
  }
  func close() {
    if let closeAction { closeAction() }
    else if let sheet = view.window, let parent = sheet.sheetParent { parent.endSheet(sheet) }
    else { dismiss(nil) }
  }
  override func cancelOperation(_ sender: Any?) { close() }
}
#else
import UIKit

/// Explicit layout intent for views arranged in a `TaskForm`.
/// Intrinsic controls (buttons, chips, menu triggers) hug their content;
/// flexible fields, editors, labels and property rows fill the form width.
enum TaskFormSizing {
  case intrinsic
  case flexible
}

class TaskForm: UIStackView {
  init() {
    super.init(frame: .zero)
    axis = .vertical
    alignment = .leading
    spacing = 8
  }
  required init(coder: NSCoder) { fatalError("Programmatic task form") }
  func append(_ view: UIView, height: CGFloat? = nil, sizing: TaskFormSizing? = nil) {
    addArrangedSubview(view)
    view.translatesAutoresizingMaskIntoConstraints = false
    switch sizing ?? defaultSizing(for: view) {
    case .intrinsic:
      view.setContentHuggingPriority(.required, for: .horizontal)
    case .flexible:
      view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
    if let height { view.heightAnchor.constraint(equalToConstant: height).isActive = true }
  }
  private func defaultSizing(for view: UIView) -> TaskFormSizing {
    if view is UIButton || view is HaruSelectionTrigger { return .intrinsic }
    return .flexible
  }
  func label(_ text: String, heading: Bool = false) {
    let field = UILabel()
    field.numberOfLines = 0
    field.text = text
    field.font = heading ? HaruTypography.inlineTitle : HaruTypography.input
    field.adjustsFontForContentSizeCategory = true
    field.textColor = heading ? HaruColors.textPrimary : HaruColors.textSecondary
    append(field, sizing: .flexible)
  }
  func button(_ title: String, _ icon: String? = nil, primary: Bool = false, run: @escaping () -> Void) {
    var config = primary ? UIButton.Configuration.filled() : .plain()
    config.title = title
    config.image = icon.flatMap { UIImage(systemName: $0) }
    config.imagePadding = 8
    config.baseBackgroundColor = HaruColors.primaryAction
    config.baseForegroundColor = primary ? HaruColors.onPrimaryAction : HaruColors.textPrimary
    let control = UIButton(configuration: config, primaryAction: UIAction { _ in run() })
    control.contentHorizontalAlignment = primary ? .center : .leading
    control.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget).isActive = true
    append(control, sizing: .intrinsic)
  }
  func text(_ hint: String, value: String = "", changed: @escaping (String) -> Void) {
    let input = UITextField()
    input.placeholder = hint
    input.text = value
    input.borderStyle = .roundedRect
    input.font = HaruTypography.input
    input.adjustsFontForContentSizeCategory = true
    input.accessibilityLabel = hint
    input.addAction(UIAction { [weak input] _ in
      if let input, input.markedTextRange == nil { changed(input.text ?? "") }
    }, for: .editingChanged)
    append(input, height: HaruMetrics.controlHeight, sizing: .flexible)
  }
  func date(_ value: Date, label: String = String(localized: "Date"), change: @escaping (Date) -> Void) {
    let field = UIDatePicker()
    field.date = value
    field.datePickerMode = .dateAndTime
    field.accessibilityLabel = label
    field.addAction(UIAction { [weak field] _ in if let field { change(field.date) } }, for: .valueChanged)
    append(field, sizing: .flexible)
  }
  func choice(_ title: String, _ options: [String], index: Int, change: @escaping (Int) -> Void) {
    let button = UIButton(type: .system)
    button.accessibilityLabel = title
    button.showsMenuAsPrimaryAction = true
    button.changesSelectionAsPrimaryAction = true
    button.menu = UIMenu(children: options.enumerated().map { i, option in
      UIAction(title: option, state: i == index ? .on : .off) { _ in change(i) }
    })
    append(button, height: HaruMetrics.controlHeight, sizing: .intrinsic)
  }
  func clear() { arrangedSubviews.forEach { $0.removeFromSuperview() } }
}

/// Native labeled hour/minute control used by task scheduling and calendar editors.
final class TaskClockControl: UIView {
  var label: String {
    didSet {
      labelField.text = label
      picker.accessibilityLabel = label
    }
  }
  var time: Date {
    didSet { if picker.date != time { picker.date = time } }
  }
  var onChange: ((Date) -> Void)?

  private let labelField = UILabel()
  private let picker = UIDatePicker()
  private let calendar: Calendar

  init(label: String, time: Date, calendar: Calendar = .current, onChange: ((Date) -> Void)? = nil) {
    self.label = label
    self.time = time
    self.onChange = onChange
    self.calendar = calendar
    super.init(frame: .zero)
    translatesAutoresizingMaskIntoConstraints = false
    labelField.text = label
    labelField.font = HaruTypography.compactControl
    labelField.textColor = HaruColors.textSecondary
    labelField.isAccessibilityElement = false
    labelField.setContentHuggingPriority(.defaultLow, for: .horizontal)
    picker.datePickerMode = .time
    picker.preferredDatePickerStyle = .compact
    picker.calendar = calendar
    picker.date = time
    picker.accessibilityLabel = label
    picker.addTarget(self, action: #selector(changed), for: .valueChanged)
    picker.setContentHuggingPriority(.required, for: .horizontal)
    let row = UIStackView(arrangedSubviews: [labelField, picker])
    row.axis = .horizontal
    row.alignment = .center
    row.spacing = HaruMetrics.iconTextSpacing
    row.translatesAutoresizingMaskIntoConstraints = false
    addSubview(row)
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: leadingAnchor),
      row.trailingAnchor.constraint(equalTo: trailingAnchor),
      row.topAnchor.constraint(equalTo: topAnchor),
      row.bottomAnchor.constraint(equalTo: bottomAnchor),
      heightAnchor.constraint(greaterThanOrEqualToConstant: HaruControlScale.compact.minHeight),
    ])
  }

  required init?(coder: NSCoder) { nil }

  @objc private func changed() {
    let parts = calendar.dateComponents([.hour, .minute], from: picker.date)
    let next = calendar.date(bySettingHour: parts.hour ?? 0, minute: parts.minute ?? 0, second: 0, of: time) ?? picker.date
    time = next
    onChange?(next)
  }
}

class TaskFormController: UIViewController {
  let form = TaskForm()
  var closeAction: (() -> Void)?
  override func loadView() {
    let root = UIScrollView()
    root.backgroundColor = HaruColors.surfaceBase
    root.keyboardDismissMode = .interactive
    form.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(form)
    NSLayoutConstraint.activate([
      form.leadingAnchor.constraint(equalTo: root.contentLayoutGuide.leadingAnchor, constant: 18),
      form.trailingAnchor.constraint(equalTo: root.contentLayoutGuide.trailingAnchor, constant: -18),
      form.topAnchor.constraint(equalTo: root.contentLayoutGuide.topAnchor, constant: 18),
      form.bottomAnchor.constraint(equalTo: root.contentLayoutGuide.bottomAnchor, constant: -18),
      form.widthAnchor.constraint(equalTo: root.frameLayoutGuide.widthAnchor, constant: -36)
    ])
    view = root
  }
  func close() {
    if let closeAction { closeAction() }
    else if navigationController?.topViewController === self, navigationController?.viewControllers.first !== self {
      navigationController?.popViewController(animated: true)
    } else { dismiss(animated: true) }
  }
}
#endif
#endif
