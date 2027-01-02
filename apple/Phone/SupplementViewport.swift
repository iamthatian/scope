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
    private weak var coordinator: TooltipCoordinator?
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
    title.textColor = w.kind.tint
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
      if let tooltip { coordinator?.invalidateTrigger(id: tooltip) }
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

    func bind(_ group: PhoneTaskGroup, _ w: TaskList, enabled: Bool, tooltip: TooltipCoordinator?) {
      self.group = group
      model = w
      coordinator = tooltip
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
          icon.tintColor = stage.tint
        }
        count.text = String(section.rows.count)
        count.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .regular)
        add.isHidden = !w.canCapture
        action.accessibilityHint = folded ? String(localized: "Expand section") : String(localized: "Collapse section")
        activate = { [weak w] in
          w?.toggleSectionFold(section)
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
          w?.habitsCollapsed.toggle()
        }
      case .habit(let progress):
        action.isHidden = true
        habit.isHidden = false
        habit.bind(PhoneHabitRow(w: w, progress: progress), enabled: enabled)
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
          coordinator?.request(id: id, content: .init(title: hint), anchorRect: action.convert(action.bounds, to: window))
        }
      } else if gesture.state == .ended || gesture.state == .cancelled {
        action.backgroundColor = .clear
        if let tooltip { coordinator?.pointerExited(id: tooltip) }
        tooltip = nil
      }
    }
  #endif
}

/// Only non-record rows carry header data. A rename cell keeps its draft across model updates.
enum PhoneListHeader {
  case heading(String)
  case empty(String, String, Bool)
  #if TASKS
    enum ProjectAction { case rename, newTask, sublist, appearance, move, settings, delete }
    case rename(CollectionRecord, () -> Void)
    case project(CollectionRecord, (ProjectAction) -> Void)
  #else
    case filters(String)
  #endif

  var id: PhoneListViewport.ID {
    switch self {
    case .heading: return .heading
    case .empty: return .empty
    #if TASKS
      case .rename: return .titleEditor
      case .project: return .controls
    #else
      case .filters: return .filters
    #endif
    }
  }

  @MainActor func configure(_ cell: UICollectionViewCell, _ w: AppModel) {
    cell.backgroundConfiguration = .clear()
    cell.tintColor = w.kind.tint
    switch self {
    case .heading(let title):
      (cell as? PhoneHeadingCell)?.bind(w, title: title)
    case .empty(let title, let symbol, let clear):
      var content = UIContentUnavailableConfiguration.empty()
      content.text = title
      content.image = UIImage(systemName: symbol)
      #if TASKS
        if w.hasActiveFilter { content.secondaryText = String(localized: "No tasks match the current filters.") }
      #endif
      if clear {
        content.button.title = String(localized: "Clear filters")
        content.buttonProperties.primaryAction = UIAction { [weak w] _ in w?.clearViewFilters() }
      } else if w.scope == .trash {
        content.button.title = "Back to " + (w.kind == .journal ? "entries" : w.kind.rawValue.lowercased())
        content.buttonProperties.primaryAction = UIAction { [weak w] _ in w?.browse() }
      }
      cell.contentConfiguration = content
    #if TASKS
      case .rename(let list, let done):
        (cell as? PhoneRenameCell)?.bind(w, list: list, done: done)
      case .project(let list, let perform):
        (cell as? PhoneProjectCell)?.bind(w, list: list, perform: perform)
    #else
      case .filters(let names):
        (cell as? PhoneFilterCell)?.bind(w, names: names)
    #endif
    }
  }
}

private extension UICollectionViewListCell {
  func install(_ row: UIView, extra: CGFloat = 0) {
    row.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(row)
    let inset: CGFloat
    if #available(iOS 26, *) { inset = 15 + extra } else { inset = 8 + extra }
    NSLayoutConstraint.activate([
      row.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
      row.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
      row.topAnchor.constraint(equalTo: contentView.topAnchor, constant: inset),
      row.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -inset),
    ])
  }

  var headingFont: UIFont {
    let base = UIFont.preferredFont(forTextStyle: .largeTitle)
    return .systemFont(ofSize: base.pointSize, weight: .bold)
  }
}

final class PhoneHeadingCell: UICollectionViewListCell {
  private let title = UILabel()
  private let detail = UILabel()
  private let line = UIStackView()
  private let stack = UIStackView()
  #if TASKS
    private let summary = UILabel()
    private let progress = UIProgressView()
  #elseif JOURNAL
    private weak var model: AppModel?
    private let day = UIButton(type: .system)
    private let calendar = UIStackView()
    private let input = UITextField()
    private let preview = UIButton(type: .system)
    private let picker = UIDatePicker()
  #endif

  override init(frame: CGRect) {
    super.init(frame: frame)
    stack.axis = .vertical
    stack.spacing = 6
    install(stack, extra: 6)
    stack.addArrangedSubview(line)
    title.numberOfLines = 0
    title.accessibilityTraits = .header
    detail.numberOfLines = 0
    detail.textColor = .secondaryLabel
    detail.font = .preferredFont(forTextStyle: .subheadline)
    detail.adjustsFontForContentSizeCategory = true
    detail.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
    line.spacing = 6
    line.addArrangedSubview(title)
    line.addArrangedSubview(detail)
    updateType()
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) {
      (cell: PhoneHeadingCell, _: UITraitCollection) in cell.updateType()
    }
    #if TASKS
      summary.font = .preferredFont(forTextStyle: .caption1)
      summary.adjustsFontForContentSizeCategory = true
      stack.addArrangedSubview(summary)
      stack.addArrangedSubview(progress)
    #elseif JOURNAL
      day.accessibilityLabel = String(localized: "Day")
      day.setContentCompressionResistancePriority(.required, for: .horizontal)
      day.addAction(UIAction { [weak self] _ in self?.calendar.isHidden.toggle() }, for: .touchUpInside)
      line.addArrangedSubview(day)
      calendar.axis = .vertical
      calendar.spacing = 8
      calendar.isHidden = true
      stack.addArrangedSubview(calendar)
      input.borderStyle = .roundedRect
      input.placeholder = String(localized: "Enter a date")
      input.returnKeyType = .go
      input.addTarget(self, action: #selector(typed), for: .editingChanged)
      input.addTarget(self, action: #selector(commitDate), for: .editingDidEndOnExit)
      preview.addTarget(self, action: #selector(commitDate), for: .touchUpInside)
      preview.isHidden = true
      calendar.addArrangedSubview(input)
      calendar.addArrangedSubview(preview)
      let shortcuts = UIStackView()
      shortcuts.distribution = .fillEqually
      for (index, name) in [String(localized: "Today"), String(localized: "Yesterday")].enumerated() {
        let button = UIButton(type: .system)
        button.setTitle(name, for: .normal)
        button.addAction(UIAction { [weak self] _ in
          if let date = Calendar.current.date(byAdding: .day, value: -index, to: Date()) { self?.jump(date) }
        }, for: .touchUpInside)
        shortcuts.addArrangedSubview(button)
      }
      calendar.addArrangedSubview(shortcuts)
      picker.datePickerMode = .date
      picker.preferredDatePickerStyle = .inline
      picker.addAction(UIAction { [weak self] _ in
        if let self { jump(picker.date) }
      }, for: .valueChanged)
      calendar.addArrangedSubview(picker)
    #endif
  }

  required init?(coder: NSCoder) { nil }

  private func updateType() {
    let large = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
    title.font = headingFont
    line.axis = large ? .vertical : .horizontal
    line.alignment = large ? .leading : .firstBaseline
  }

  func bind(_ w: AppModel, title: String) {
    self.title.text = title
    #if TASKS
      detail.text = w.scope == .today ? Date().formatted(.dateTime.weekday().month().day()) : nil
      detail.isHidden = detail.text == nil
      if let counts = w.plan.progress[w.group], counts.count == 2 {
        summary.text = String(localized: "\(counts[0]) of \(counts[1]) done")
        progress.progress = Float(counts[0]) / Float(max(1, counts[1]))
        summary.isHidden = false
        progress.isHidden = false
      } else {
        summary.isHidden = true
        progress.isHidden = true
      }
    #elseif JOURNAL
      model = w
      day.isHidden = w.history || w.scope != .all
      if day.isHidden { closeCalendar() }
      detail.isHidden = !day.isHidden
      detail.text = w.visible.count == 1 ? "1 entry" : "\(w.visible.count) entries"
      day.setTitle(w.day.formatted(date: .abbreviated, time: .omitted), for: .normal)
      day.accessibilityValue = day.currentTitle
      if !Calendar.current.isDate(picker.date, inSameDayAs: w.day) { picker.date = w.day }
    #else
      detail.text = w.visible.count == 1 ? "1 note" : "\(w.visible.count) notes"
    #endif
  }

  #if JOURNAL
    private func closeCalendar() {
      input.resignFirstResponder()
      input.text = nil
      preview.isHidden = true
      calendar.isHidden = true
    }

    override func prepareForReuse() {
      super.prepareForReuse()
      closeCalendar()
    }

    private func jump(_ date: Date) {
      closeCalendar()
      model?.jump(Calendar.current.startOfDay(for: date))
    }

    @objc private func typed() {
      let date = HaruDateInputParser.parseDetailed(input.text ?? "")?.date
      preview.setTitle(date?.formatted(date: .long, time: .omitted), for: .normal)
      preview.isHidden = date == nil
    }

    @objc private func commitDate() {
      if let parsed = HaruDateInputParser.parseDetailed(input.text ?? "") { jump(parsed.date) }
      else {
        preview.setTitle(String(localized: "Could not interpret date."), for: .normal)
        preview.isHidden = false
      }
    }
  #endif
}

#if TASKS
  final class PhoneProjectCell: UICollectionViewListCell {
    private let button = UIButton(type: .system)

    override init(frame: CGRect) {
      super.init(frame: frame)
      button.setImage(UIImage(systemName: "ellipsis"), for: .normal)
      button.tintColor = .secondaryLabel
      button.accessibilityLabel = String(localized: "List actions")
      button.showsMenuAsPrimaryAction = true
      button.widthAnchor.constraint(equalToConstant: 44).isActive = true
      button.heightAnchor.constraint(equalToConstant: 44).isActive = true
      install(UIStackView(arrangedSubviews: [UIView(), button]))
    }

    required init?(coder: NSCoder) { nil }

    func bind(_ w: AppModel, list: CollectionRecord, perform: @escaping (PhoneListHeader.ProjectAction) -> Void) {
      button.isEnabled = list.revision != 0
      button.menu = Self.menu(w, list: list, perform: perform)
    }

    static func menu(_ w: AppModel, list: CollectionRecord, perform: @escaping (PhoneListHeader.ProjectAction) -> Void) -> UIMenu {
      func action(_ title: String, _ symbol: String, _ kind: PhoneListHeader.ProjectAction,
                  _ attributes: UIMenuElement.Attributes = []) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: symbol), attributes: attributes) { _ in perform(kind) }
      }
      return UIMenu(children: [
        UIMenu(options: .displayInline, children: [
          action(String(localized: "Rename"), "pencil", .rename),
          action(String(localized: "New task"), "plus.circle", .newTask),
          action(String(localized: "Create sublist"), "folder.badge.plus", .sublist,
                 w.catalog.canCreateChildList(under: list.id) ? [] : .disabled),
        ]),
        UIMenu(options: .displayInline, children: [
          action(String(localized: "Icon & color"), "paintpalette", .appearance),
          action(String(localized: "Move to…"), "arrow.right.circle", .move),
          action(String(localized: "List settings"), "gearshape", .settings),
        ]),
        action(String(localized: "Move to Trash"), "trash", .delete, .destructive),
      ])
    }
  }

  final class PhoneRenameCell: UICollectionViewListCell, UITextFieldDelegate {
    private let field = UITextField()
    private let line = UIStackView()
    private var list: CollectionRecord?
    private weak var model: AppModel?
    private var done: (() -> Void)?

    override init(frame: CGRect) {
      super.init(frame: frame)
      field.delegate = self
      field.returnKeyType = .done
      field.placeholder = String(localized: "List name")
      let button = UIButton(type: .system)
      button.setImage(UIImage(systemName: "checkmark.circle.fill"), for: .normal)
      button.accessibilityLabel = String(localized: "Confirm rename")
      button.addAction(UIAction { [weak self] _ in
        guard self?.field.markedTextRange == nil else { return }
        self?.finish()
      }, for: .touchUpInside)
      button.widthAnchor.constraint(equalToConstant: 44).isActive = true
      line.addArrangedSubview(field)
      line.addArrangedSubview(button)
      line.isLayoutMarginsRelativeArrangement = true
      line.directionalLayoutMargins = .init(top: 0, leading: 4, bottom: 0, trailing: 0)
      line.layer.cornerRadius = 6
      line.layer.borderWidth = 1
      install(line)
    }

    required init?(coder: NSCoder) { nil }

    func bind(_ w: AppModel, list: CollectionRecord, done: @escaping () -> Void) {
      if self.list?.id != list.id {
        field.text = list.name
        self.list = list
      }
      model = w
      self.done = done
      field.font = headingFont
      line.backgroundColor = tintColor.withAlphaComponent(0.08)
      line.layer.borderColor = tintColor.withAlphaComponent(0.8).cgColor
    }

    func focus() {
      DispatchQueue.main.async { [weak self] in
        guard let self, window != nil, done != nil else { return }
        field.becomeFirstResponder()
      }
    }

    override var keyCommands: [UIKeyCommand]? {
      [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(cancel))]
    }

    @objc private func cancel() {
      if field.markedTextRange == nil { finish(cancelled: true) }
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
      if field.markedTextRange == nil { finish() }
      return false
    }

    func textFieldDidEndEditing(_ textField: UITextField) { finish() }

    func finish(cancelled: Bool = false) {
      guard let done, let list else { return }
      self.done = nil
      self.list = nil
      field.resignFirstResponder()
      done()
      guard !cancelled, let draft = field.text, draft != list.name, let model,
            let current = model.catalog.activeGroup(list.id) else { return }
      model.renameProject(current, to: draft)
    }
  }
#else
  final class PhoneFilterCell: UICollectionViewListCell {
    private let edit = UIButton(type: .system)
    private let line = UIStackView()
    private weak var model: AppModel?

    override init(frame: CGRect) {
      super.init(frame: frame)
      var config = UIButton.Configuration.plain()
      config.image = UIImage(systemName: "line.3.horizontal.decrease")
      config.imagePadding = 6
      config.titleAlignment = .leading
      edit.configuration = config
      edit.contentHorizontalAlignment = .leading
      edit.titleLabel?.numberOfLines = 2
      edit.titleLabel?.font = .preferredFont(forTextStyle: .callout)
      edit.accessibilityHint = String(localized: "Edit filters")
      edit.addAction(UIAction { [weak self] _ in
        guard let w = self?.model else { return }
        w.editingSearch = CollectionRecord(kind: .search, filter: w.filter, name: "")
      }, for: .touchUpInside)
      let clear = UIButton(type: .system)
      clear.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
      clear.accessibilityLabel = String(localized: "Clear filters")
      clear.addAction(UIAction { [weak self] _ in self?.model?.clearViewFilters() }, for: .touchUpInside)
      clear.widthAnchor.constraint(equalToConstant: 44).isActive = true
      clear.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
      line.addArrangedSubview(edit)
      line.addArrangedSubview(clear)
      line.spacing = 2
      line.layer.cornerRadius = 9
      install(line)
    }

    required init?(coder: NSCoder) { nil }

    func bind(_ w: AppModel, names: String) {
      model = w
      edit.configuration?.title = names
      line.backgroundColor = tintColor.withAlphaComponent(0.08)
    }
  }
#endif
