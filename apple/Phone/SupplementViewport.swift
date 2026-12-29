import SwiftUI
import UIKit

#if TASKS
  // Indirect so that the payload of a habit does not increase the size of
  // every task in the ordered list.
  indirect enum PhoneTaskGroup {
    case section(TaskSection)
    case habit(HabitProgress)
    case habits([HabitProgress])
  }
#endif

/// Repeating group dividers, check-ins and the paging action are list cells.
final class PhoneSupplementCell: UICollectionViewListCell {
  private let line = UIStackView()
  private let action = UIControl()
  private let label = UIStackView()
  private let title = UILabel()
  private let spinner = UIActivityIndicatorView(style: .medium)
  private var activate: (() -> Void)?
  private var minimum: NSLayoutConstraint!
  #if TASKS
    private let habit = PhoneHabitRow.Row()
    private let add = UIButton(type: .system)
    private let disclosure = UIImageView()
    private let icon = UIImageView()
    private let count = UILabel()
    private weak var model: TaskList?
    private var group: PhoneTaskGroup?
    private var environment = EnvironmentValues()
    private var tooltip: UUID?
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundConfiguration = .clear()
    line.axis = .horizontal
    line.alignment = .center
    line.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(line)
    label.axis = .horizontal
    label.alignment = .center
    label.isUserInteractionEnabled = false
    label.translatesAutoresizingMaskIntoConstraints = false
    action.addSubview(label)
    action.isAccessibilityElement = true
    action.addTarget(self, action: #selector(pressed), for: .touchUpInside)
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    title.setContentHuggingPriority(.defaultLow, for: .horizontal)
    spinner.hidesWhenStopped = true
    line.addArrangedSubview(spinner)
    #if TASKS
      line.addArrangedSubview(habit)
      habit.heightAnchor.constraint(equalToConstant: 34).isActive = true
      label.addArrangedSubview(disclosure)
      label.addArrangedSubview(icon)
      add.addTarget(self, action: #selector(newTask), for: .touchUpInside)
      add.setImage(UIImage(systemName: "plus", withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline)), for: .normal)
      add.tintColor = .secondaryLabel
      add.accessibilityLabel = String(localized: "Add task")
      // Let the stack collapse hidden controls to zero width.
      for constraint in [
        add.widthAnchor.constraint(equalToConstant: 28),
        add.heightAnchor.constraint(equalToConstant: 28),
        disclosure.widthAnchor.constraint(equalToConstant: 12)
      ] {
        constraint.priority = .defaultHigh
        constraint.isActive = true
      }
      disclosure.contentMode = .center
      disclosure.tintColor = .secondaryLabel
      action.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover(_:))))
    #endif
    label.addArrangedSubview(title)
    line.addArrangedSubview(action)
    #if TASKS
      count.textColor = .secondaryLabel
      label.addArrangedSubview(count)
      label.addArrangedSubview(UIView())
      line.addArrangedSubview(add)
    #endif
    minimum = action.heightAnchor.constraint(greaterThanOrEqualToConstant: 34)
    let spacing: CGFloat
    if #available(iOS 26, *) { spacing = 15 } else { spacing = 8 }
    NSLayoutConstraint.activate([
      line.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
      line.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
      line.topAnchor.constraint(equalTo: contentView.topAnchor, constant: spacing),
      line.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -spacing),
      label.leadingAnchor.constraint(equalTo: action.leadingAnchor),
      label.trailingAnchor.constraint(equalTo: action.trailingAnchor),
      label.centerYAnchor.constraint(equalTo: action.centerYAnchor),
      action.heightAnchor.constraint(greaterThanOrEqualTo: label.heightAnchor),
      minimum,
    ])
  }

  required init?(coder: NSCoder) { nil }
  @objc private func pressed() { activate?() }

  func continuation(_ w: AppModel) {
    action.isHidden = w.searchLoading
    if w.searchLoading { spinner.startAnimating() } else { spinner.stopAnimating() }
    title.text = String(localized: "Show more results")
    title.font = .preferredFont(forTextStyle: .body)
    title.textAlignment = .center
    title.textColor = UIColor(w.kind.tint)
    action.accessibilityTraits = .button
    action.accessibilityLabel = title.text
    activate = { [weak w] in w?.loadMoreSearch() }
    #if TASKS
      resetGroup()
      title.setContentHuggingPriority(.defaultLow, for: .horizontal)
      label.arrangedSubviews.last?.isHidden = true
    #endif
  }

  #if TASKS
    override func prepareForReuse() {
      super.prepareForReuse()
      habit.detach()
      if let tooltip { environment.haruTooltipCoordinator?.invalidateTrigger(id: tooltip) }
      tooltip = nil
      activate = nil
      group = nil
    }

    private func resetGroup() {
      for view in [habit, disclosure, icon, count, add] as [UIView] { view.isHidden = true }
      action.accessibilityCustomActions = nil
      action.accessibilityHint = nil
      action.accessibilityValue = nil
      action.backgroundColor = .clear
    }

    func bind(_ group: PhoneTaskGroup, _ w: TaskList, _ environment: EnvironmentValues) {
      self.group = group
      model = w
      self.environment = environment
      resetGroup()
      spinner.stopAnimating()
      action.isHidden = false
      action.accessibilityTraits = [.button, .header]
      line.spacing = 6
      label.spacing = 6
      label.arrangedSubviews.last?.isHidden = false
      minimum.constant = 28
      title.font = .preferredFont(forTextStyle: .headline)
      title.textAlignment = .natural
      title.textColor = .label
      title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
      count.isHidden = false
      disclosure.isHidden = false
      switch group {
      case .section(let section):
        let folded = w.isSectionFolded(section)
        disclosure.image = UIImage(systemName: folded ? "arrowtriangle.forward.fill" : "arrowtriangle.down.fill",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 8))
        title.text = section.label ?? section.day?.formatted(.dateTime.weekday(.wide).month().day())
        if let stage = section.stage {
          icon.isHidden = false
          icon.image = UIImage(systemName: stage.symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .subheadline))
          icon.tintColor = UIColor(stage.tint)
        }
        count.text = String(section.rows.count)
        count.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .regular)
        add.isHidden = !w.canCapture
        action.accessibilityHint = folded ? String(localized: "Expand section") : String(localized: "Collapse section")
        activate = { [weak w] in
          withAnimation(.snappy(duration: 0.18)) { w?.toggleSectionFold(section) }
        }
      case .habits(let rows):
        minimum.constant = 36
        disclosure.image = UIImage(systemName: w.habitsCollapsed ? "arrowtriangle.forward.fill" : "arrowtriangle.down.fill",
          withConfiguration: UIImage.SymbolConfiguration(pointSize: 8))
        title.text = String(localized: "Habits")
        count.isHidden = !w.showCompletedInList
        count.text = "\(rows.filter(\.complete).count)/\(rows.count)"
        count.font = .preferredFont(forTextStyle: .body)
        activate = { [weak w] in
          withAnimation(.snappy(duration: 0.18)) { w?.habitsCollapsed.toggle() }
        }
      case .habit(let progress):
        action.isHidden = true
        habit.isHidden = false
        habit.bind(PhoneHabitRow(w: w, progress: progress), environment: environment)
        return
      }
      action.accessibilityLabel = title.text
      if !count.isHidden { action.accessibilityValue = count.text }
    }

    @objc private func newTask() {
      guard let model, case .section(let section) = group else { return }
      model.openComposer(model.creationContext(for: section))
    }

    @objc private func hover(_ gesture: UIHoverGestureRecognizer) {
      if gesture.state == .began {
        if let hint = action.accessibilityHint {
          let id = UUID()
          tooltip = id
          environment.haruTooltipCoordinator?.request(id: id, content: .init(title: hint), anchorRect: action.convert(action.bounds, to: window))
        }
      } else if gesture.state == .ended || gesture.state == .cancelled {
        action.backgroundColor = .clear
        if let tooltip { environment.haruTooltipCoordinator?.pointerExited(id: tooltip) }
        tooltip = nil
      }
    }
  #endif
}
