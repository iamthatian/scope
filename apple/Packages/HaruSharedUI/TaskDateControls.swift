#if TASKS
#if os(macOS)
import AppKit

class TaskForm: NSStackView {
  init() {
    super.init(frame: .zero)
    orientation = .vertical
    alignment = .leading
    spacing = 8
  }
  required init?(coder: NSCoder) { nil }
  func append(_ view: NSView, height: CGFloat? = nil) {
    addArrangedSubview(view)
    view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    if let height { view.heightAnchor.constraint(equalToConstant: height).isActive = true }
  }
  func label(_ text: String, heading: Bool = false) {
    let field = NSTextField(wrappingLabelWithString: text)
    field.font = heading ? HaruTypography.inlineTitle : HaruTypography.input
    field.textColor = heading ? HaruColors.textPrimary : HaruColors.textSecondary
    append(field)
  }
  func button(_ title: String, _ icon: String? = nil, primary: Bool = false, run: @escaping () -> Void) {
    let button = BoardButton(title, symbol: icon, click: run)
    button.font = HaruTypography.controlMedium
    button.contentTintColor = primary ? HaruColors.onPrimaryAction : HaruColors.textPrimary
    if primary {
      button.alignment = .center
      button.bezelStyle = .rounded
      button.isBordered = true
      button.bezelColor = HaruColors.primaryAction
      button.keyEquivalent = "\r"
    }
    append(button, height: HaruMetrics.compactControlHeight)
  }
  func text(_ hint: String, value: String = "", changed: @escaping (String) -> Void) {
    let field = TaskInput(string: value)
    field.placeholderString = hint
    field.changed = changed
    field.font = HaruTypography.input
    field.bezelStyle = .roundedBezel
    field.setAccessibilityLabel(hint)
    append(field, height: HaruMetrics.controlHeight)
  }
  func date(_ value: Date, change: @escaping (Date) -> Void) {
    let field = TaskDateInput()
    field.datePickerElements = [.yearMonthDay, .hourMinute]
    field.dateValue = value
    field.change = change
    field.target = field
    field.action = #selector(TaskDateInput.selected)
    append(field)
  }
  func choice(_ title: String, _ options: [String], index: Int, change: @escaping (Int) -> Void) {
    let field = TaskChoice(frame: .zero, pullsDown: false)
    field.addItems(withTitles: options)
    field.setAccessibilityLabel(title)
    if options.indices.contains(index) { field.selectItem(at: index) }
    field.target = field
    field.action = #selector(TaskChoice.selected)
    field.change = change
    append(field)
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

class TaskFormController: NSViewController {
  let form = TaskForm()
  var closeAction: (() -> Void)?
  override func loadView() {
    let root = DesktopSurface(HaruColors.surfaceBase)
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.documentView = form
    scroll.translatesAutoresizingMaskIntoConstraints = false
    form.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(scroll)
    NSLayoutConstraint.activate([
      scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 18),
      scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -18),
      scroll.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
      scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
      form.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
      form.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
      form.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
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

class TaskForm: UIStackView {
  init() {
    super.init(frame: .zero)
    axis = .vertical
    alignment = .fill
    spacing = 8
  }
  required init(coder: NSCoder) { fatalError("Programmatic task form") }
  func append(_ view: UIView, height: CGFloat? = nil) {
    addArrangedSubview(view)
    if let height { view.heightAnchor.constraint(equalToConstant: height).isActive = true }
  }
  func label(_ text: String, heading: Bool = false) {
    let field = UILabel()
    field.numberOfLines = 0
    field.text = text
    field.font = heading ? HaruTypography.inlineTitle : HaruTypography.input
    field.adjustsFontForContentSizeCategory = true
    field.textColor = heading ? HaruColors.textPrimary : HaruColors.textSecondary
    append(field)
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
    append(control)
  }
  func text(_ hint: String, value: String = "", changed: @escaping (String) -> Void) {
    let input = UITextField()
    input.placeholder = hint
    input.text = value
    input.borderStyle = .roundedRect
    input.font = HaruTypography.input
    input.adjustsFontForContentSizeCategory = true
    input.addAction(UIAction { [weak input] _ in
      if let input, input.markedTextRange == nil { changed(input.text ?? "") }
    }, for: .editingChanged)
    append(input, height: HaruMetrics.controlHeight)
  }
  func date(_ value: Date, change: @escaping (Date) -> Void) {
    let field = UIDatePicker()
    field.date = value
    field.datePickerMode = .dateAndTime
    field.addAction(UIAction { [weak field] _ in if let field { change(field.date) } }, for: .valueChanged)
    append(field)
  }
  func choice(_ title: String, _ options: [String], index: Int, change: @escaping (Int) -> Void) {
    let button = UIButton(type: .system)
    button.accessibilityLabel = title
    button.showsMenuAsPrimaryAction = true
    button.changesSelectionAsPrimaryAction = true
    button.menu = UIMenu(children: options.enumerated().map { i, option in
      UIAction(title: option, state: i == index ? .on : .off) { _ in change(i) }
    })
    append(button, height: HaruMetrics.controlHeight)
  }
  func clear() { arrangedSubviews.forEach { $0.removeFromSuperview() } }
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
