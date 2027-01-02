#if TASKS
import Foundation
#if os(macOS)
import AppKit

final class HabitRoutineView: NSStackView, NSTextFieldDelegate {
  private weak var model: TaskList?
  private var recordID: String?
  private var draft = ""
  private var draftField: NSTextField?
  private var addButton: NSButton?

  init() {
    super.init(frame: .zero)
    orientation = .vertical
    alignment = .leading
    spacing = 8
  }
  required init?(coder: NSCoder) { nil }

  func update(w: TaskList, record: CollectionRecord, index: HabitIndex) {
    model = w
    recordID = record.id
    let stopped = record.habit?.stopped == true
    let steps = record.habit?.steps ?? []
    let today = index.progress(record, on: .now)
    let done = Set(today.flatMap { index.entries[$0.id]?.checkIn?.completedSteps } ?? [])
    let canToggle = !stopped && today != nil && record.habit?.paused != true
      && today?.goal.target == 1 && today?.goal.unit == .count

    arrangedSubviews.forEach { removeArrangedSubview($0); $0.removeFromSuperview() }
    draftField = nil
    addButton = nil

    let heading = NSTextField(labelWithString: String(localized: "Routine"))
    heading.font = HaruTypography.inlineTitle
    heading.textColor = HaruColors.textPrimary
    addArrangedSubview(heading)

    for step in steps {
      let checked = done.contains(step.id)
      let row = RoutineStepButton(step.title, symbol: checked ? "checkmark.circle.fill" : "circle", click: {
        guard let today else { return }
        let next = done.symmetricDifference([step.id])
        let complete = steps.allSatisfy { next.contains($0.id) }
        w.checkIn(today, amount: complete ? 1 : 0, steps: Array(next))
      }, onRemove: {
        w.editHabit(record.id) { $0.steps?.removeAll { $0.id == step.id } }
      })
      row.font = HaruTypography.body
      row.contentTintColor = checked ? HaruColors.nativeAccent : HaruColors.textPrimary
      row.isEnabled = canToggle
      row.setAccessibilityLabel(step.title)
      row.setAccessibilityValue(checked ? "Completed" : "Incomplete")
      addArrangedSubview(row)
      row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
      row.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight).isActive = true
    }

    if w.addingHabitStep == record.id && !stopped {
      let bar = NSStackView()
      bar.orientation = .horizontal
      bar.alignment = .centerY
      bar.spacing = 8
      let field = NSTextField(string: draft)
      field.placeholderString = String(localized: "Step name")
      field.font = HaruTypography.input
      field.bezelStyle = .roundedBezel
      field.delegate = self
      field.target = self
      field.action = #selector(addStep)
      draftField = field
      let add = NSButton(title: String(localized: "Add"), target: self, action: #selector(addStep))
      add.bezelStyle = .rounded
      add.isEnabled = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      addButton = add
      let cancel = NSButton(title: String(localized: "Cancel"), target: self, action: #selector(cancelAdd))
      cancel.bezelStyle = .rounded
      bar.addArrangedSubview(field)
      bar.addArrangedSubview(add)
      bar.addArrangedSubview(cancel)
      addArrangedSubview(bar)
      bar.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    } else {
      let add = BoardButton(String(localized: "Add step"), symbol: "plus") {
        w.addingHabitStep = record.id
      }
      add.font = HaruTypography.compactControl
      add.contentTintColor = HaruColors.textSecondary
      add.isEnabled = !stopped
      addArrangedSubview(add)
      add.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight).isActive = true
    }
  }

  func controlTextDidChange(_ notification: Notification) {
    draft = draftField?.stringValue ?? ""
    addButton?.isEnabled = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
      cancelAdd()
      return true
    }
    return false
  }

  @objc private func cancelAdd() {
    draft = ""
    model?.addingHabitStep = nil
  }

  @objc private func addStep() {
    guard let model, let recordID else { return }
    let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    if model.editHabit(recordID, { $0.steps = ($0.steps ?? []) + [HabitStep(title: title)] }) {
      draft = ""
      model.addingHabitStep = nil
    }
  }
}

private final class RoutineStepButton: NSButton {
  private let click: () -> Void
  private let onRemove: () -> Void

  init(_ title: String, symbol: String, click: @escaping () -> Void, onRemove: @escaping () -> Void) {
    self.click = click
    self.onRemove = onRemove
    super.init(frame: .zero)
    self.title = title
    image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    imagePosition = .imageLeading
    alignment = .left
    isBordered = false
    target = self
    action = #selector(pressed)
  }
  required init?(coder: NSCoder) { nil }

  @objc private func pressed() { click() }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = NSMenu()
    let item = NSMenuItem(title: String(localized: "Remove step"), action: #selector(removeStep), keyEquivalent: "")
    item.target = self
    item.image = NSImage(systemSymbolName: "minus.circle", accessibilityDescription: nil)
    menu.addItem(item)
    return menu
  }

  @objc private func removeStep() { onRemove() }
}
#else
import UIKit

final class HabitRoutineView: UIStackView {
  private weak var model: TaskList?
  private var recordID: String?
  private var draft = ""
  private weak var draftField: UITextField?
  private weak var addButton: UIButton?

  init() {
    super.init(frame: .zero)
    axis = .vertical
    alignment = .fill
    spacing = 8
  }
  required init(coder: NSCoder) { super.init(coder: coder) }

  func update(w: TaskList, record: CollectionRecord, index: HabitIndex) {
    model = w
    recordID = record.id
    let stopped = record.habit?.stopped == true
    let steps = record.habit?.steps ?? []
    let today = index.progress(record, on: .now)
    let done = Set(today.flatMap { index.entries[$0.id]?.checkIn?.completedSteps } ?? [])
    let canToggle = !stopped && today != nil && record.habit?.paused != true
      && today?.goal.target == 1 && today?.goal.unit == .count

    arrangedSubviews.forEach { removeArrangedSubview($0); $0.removeFromSuperview() }
    draftField = nil
    addButton = nil

    let heading = UILabel()
    heading.text = String(localized: "Routine")
    heading.font = HaruTypography.inlineTitle
    heading.adjustsFontForContentSizeCategory = true
    heading.textColor = HaruColors.textPrimary
    addArrangedSubview(heading)

    for step in steps {
      let checked = done.contains(step.id)
      var config = UIButton.Configuration.plain()
      config.title = step.title
      config.image = UIImage(systemName: checked ? "checkmark.circle.fill" : "circle")
      config.imagePadding = 8
      config.baseForegroundColor = checked ? HaruColors.accent : HaruColors.textPrimary
      let button = UIButton(configuration: config, primaryAction: UIAction { _ in
        guard let today else { return }
        let next = done.symmetricDifference([step.id])
        let complete = steps.allSatisfy { next.contains($0.id) }
        w.checkIn(today, amount: complete ? 1 : 0, steps: Array(next))
      })
      button.contentHorizontalAlignment = .leading
      button.isEnabled = canToggle
      button.accessibilityLabel = step.title
      button.accessibilityValue = checked ? "Completed" : "Incomplete"
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget).isActive = true

      let remove = UIButton(type: .system)
      remove.setImage(UIImage(systemName: "minus.circle"), for: .normal)
      remove.tintColor = HaruColors.textSecondary
      remove.accessibilityLabel = String(localized: "Remove step")
      remove.isEnabled = !stopped
      remove.addAction(UIAction { _ in
        w.editHabit(record.id) { $0.steps?.removeAll { $0.id == step.id } }
      }, for: .touchUpInside)
      remove.widthAnchor.constraint(equalToConstant: 36).isActive = true

      let row = UIStackView(arrangedSubviews: [button, remove])
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = 4
      addArrangedSubview(row)
    }

    if w.addingHabitStep == record.id && !stopped {
      let field = UITextField()
      field.text = draft
      field.placeholder = String(localized: "Step name")
      field.borderStyle = .roundedRect
      field.font = HaruTypography.input
      field.adjustsFontForContentSizeCategory = true
      field.addTarget(self, action: #selector(draftChanged), for: .editingChanged)
      field.addTarget(self, action: #selector(addStep), for: .editingDidEndOnExit)
      draftField = field
      let add = UIButton(type: .system)
      add.setTitle(String(localized: "Add"), for: .normal)
      add.isEnabled = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      add.addTarget(self, action: #selector(addStep), for: .touchUpInside)
      addButton = add
      let cancel = UIButton(type: .system)
      cancel.setTitle(String(localized: "Cancel"), for: .normal)
      cancel.addTarget(self, action: #selector(cancelAdd), for: .touchUpInside)
      let bar = UIStackView(arrangedSubviews: [field, add, cancel])
      bar.axis = .horizontal
      bar.alignment = .center
      bar.spacing = 8
      addArrangedSubview(bar)
    } else {
      var config = UIButton.Configuration.plain()
      config.title = String(localized: "Add step")
      config.image = UIImage(systemName: "plus")
      config.imagePadding = 6
      config.baseForegroundColor = HaruColors.textSecondary
      let add = UIButton(configuration: config, primaryAction: UIAction { _ in
        w.addingHabitStep = record.id
      })
      add.contentHorizontalAlignment = .leading
      add.isEnabled = !stopped
      add.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget).isActive = true
      addArrangedSubview(add)
    }
  }

  @objc private func draftChanged() {
    draft = draftField?.text ?? ""
    addButton?.isEnabled = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  @objc private func cancelAdd() {
    draft = ""
    model?.addingHabitStep = nil
  }

  @objc private func addStep() {
    guard let model, let recordID else { return }
    let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty else { return }
    if model.editHabit(recordID, { $0.steps = ($0.steps ?? []) + [HabitStep(title: title)] }) {
      draft = ""
      model.addingHabitStep = nil
    }
  }
}
#endif
#endif
