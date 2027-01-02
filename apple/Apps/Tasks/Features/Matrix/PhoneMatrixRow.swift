#if TASKS && os(iOS)
import UIKit

final class PhoneMatrixRow: PhoneTaskSurface {
  private let detail = Detail()
  private let state = UIButton(type: .system)
  private let options = UIButton(type: .system)
  private var compact = false
  private var toggle: (() -> Void)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [state, detail, options] { addSubview(view) }
    state.addAction(UIAction { [weak self] _ in self?.toggle?() }, for: .touchUpInside)
    options.setImage(UIImage(systemName: "ellipsis"), for: .normal)
    options.showsMenuAsPrimaryAction = true
  }
  required init?(coder: NSCoder) { nil }

  final class Detail: UIControl {
    let name = UILabel(), summary = UILabel(), project = UILabel()
    var action: (() -> Void)?
    override init(frame: CGRect) {
      super.init(frame: frame)
      for label in [name, summary, project] {
        label.numberOfLines = 0
        label.adjustsFontForContentSizeCategory = true
        addSubview(label)
      }
      project.textColor = .secondaryLabel
      isAccessibilityElement = true
      accessibilityTraits = .button
      addTarget(self, action: #selector(activate), for: .touchUpInside)
    }
    required init?(coder: NSCoder) { nil }
    @objc private func activate() { action?() }
    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }
    func arrange(_ width: CGFloat, place: Bool) -> CGSize {
      var y: CGFloat = 0
      for label in [name, summary, project] where !label.isHidden {
        let h = ceil(label.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)
        if y > 0 { y += 4 }
        if place { label.frame = CGRect(x: 0, y: y, width: width, height: h) }
        y += h
      }
      return CGSize(width: width, height: y)
    }
    override func layoutSubviews() {
      super.layoutSubviews()
      _ = arrange(bounds.width, place: true)
    }
  }

  func update(w: TaskList, task: Todo, compact: Bool, open: @escaping (Todo) -> Void) {
    self.compact = compact
    let presentation = w.statePresentation(for: task)
    state.setImage(UIImage(systemName: presentation.symbol), for: .normal)
    state.tintColor = presentation.nativeTint
    state.accessibilityLabel = presentation.accessibilityLabel
    state.accessibilityHint = presentation.tooltip
    state.isEnabled = !Privacy.shared.locked && !task.trashed
    switch presentation.interaction {
    case .toggleCompletion:
      state.menu = nil
      state.showsMenuAsPrimaryAction = false
      toggle = { w.toggle(task) }
    case .selectWorkflowStatus:
      toggle = nil
      state.showsMenuAsPrimaryAction = true
      state.menu = UIMenu(children: w.availableStages(for: task).map { stage in
        UIAction(title: stage.name, image: UIImage(systemName: stage.symbol),
          state: presentation.stage?.id == stage.id ? .on : .off) { _ in
          if presentation.stage?.id != stage.id { w.change([task], "stage", .stage(stage)) }
        }
      })
    }
    options.isHidden = compact
    options.accessibilityLabel = "Move or edit " + task.name
    options.menu = compact ? nil : menu?()
    let view = detail
    view.isEnabled = !Privacy.shared.locked
    view.action = { open(task) }
    view.name.font = .preferredFont(forTextStyle: compact ? .subheadline : .body, compatibleWith: view.traitCollection)
    view.name.text = task.name
    let dates = TaskDates(row: task, scope: w.scope)
    view.summary.font = .preferredFont(forTextStyle: .callout, compatibleWith: view.traitCollection)
    view.summary.text = compact ? nil : dates.summary
    view.summary.isHidden = view.summary.text?.isEmpty != false
    view.summary.textColor = dates.overdue ? HaruColors.nativeOverdue : .secondaryLabel
    view.project.font = .preferredFont(forTextStyle: .caption1, compatibleWith: view.traitCollection)
    view.project.text = task.collectionID.flatMap { w.group == $0 ? nil : w.catalog.label($0) }
    view.project.isHidden = view.project.text == nil
    view.accessibilityLabel = [task.name, view.summary.text, view.project.text].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    view.setNeedsLayout()
  }
  private func widthForDetail(_ width: CGFloat) -> CGFloat { max(1, width - (compact ? 31 : 70)) }

  override func sizeThatFits(_ size: CGSize) -> CGSize {
    let height = detail.arrange(widthForDetail(size.width), place: false).height
    return CGSize(width: size.width, height: suppressed ? 1 : max(32, height) + 8)
  }
  override func layoutSubviews() {
    super.layoutSubviews()
    let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
    let width = bounds.width
    state.frame = CGRect(x: rtl ? width - 26 : 0, y: 0, width: 26, height: 32)
    detail.frame = CGRect(x: rtl ? (compact ? 0 : 36) : (compact ? 31 : 34), y: 4,
      width: widthForDetail(width), height: max(0, bounds.height - 8))
    options.frame = CGRect(x: rtl ? 0 : width - 28, y: 0, width: 28, height: 32)
  }
}
#endif
