import Combine
import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

// MARK: - SearchActions (Filter Popover)

#if os(macOS)
  private final class FlippedSearchActionsContainer: NSView {
    override var isFlipped: Bool { true }
  }

  @MainActor
  final class SearchActions<Record: Entity>: NSViewController {
    private let w: Library<Record>
    private let onDismiss: () -> Void
    private let stack = NSStackView()
    private var subscription: AnyCancellable?

    init(w: Library<Record>, onDismiss: @escaping () -> Void) {
      self.w = w
      self.onDismiss = onDismiss
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func loadView() {
      let height = min(480, 190 + CGFloat(w.catalog.groups(.search).count) * 48)
      preferredContentSize = CGSize(width: 280, height: height)
      let root = DesktopSurface(HaruColors.surfacePopover)
      root.frame = CGRect(origin: .zero, size: preferredContentSize)
      view = root

      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(scroll)

      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 8
      stack.edgeInsets = NSEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
      stack.translatesAutoresizingMaskIntoConstraints = false
      let container = FlippedSearchActionsContainer()
      container.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(stack)
      scroll.documentView = container

      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: root.topAnchor),
        scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        container.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
        container.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        container.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
        stack.topAnchor.constraint(equalTo: container.topAnchor),
        stack.bottomAnchor.constraint(equalTo: container.bottomAnchor)
      ])

      rebuild()
      subscription = w.objectWillChange
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.rebuild() }
    }

    private func rebuild() {
      stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

      let tags = w.catalog.groups(.tag)
      if !tags.isEmpty {
        let popup = NSPopUpButton(frame: .zero, pullsDown: false)
        popup.addItem(withTitle: "Any \(w.kind.tagSingular)")
        var selectedIndex = 0
        for (i, tag) in tags.enumerated() {
          popup.addItem(withTitle: w.catalog.label(tag.id))
          if w.filter.tag == tag.id { selectedIndex = i + 1 }
        }
        popup.selectItem(at: selectedIndex)
        popup.target = self
        popup.action = #selector(tagSelected(_:))
        addFullWidth(popup)
        addSeparator()
      }

      let starTitle = w.kind == .journal ? "Favorites only" : "Pinned only"
      let starCheck = NSButton(checkboxWithTitle: starTitle, target: self, action: #selector(toggleStarred(_:)))
      starCheck.state = w.filter.starred ? .on : .off
      stack.addArrangedSubview(starCheck)

      let filesCheck = NSButton(checkboxWithTitle: "With attachments", target: self, action: #selector(toggleFiles(_:)))
      filesCheck.state = w.filter.filesOnly ? .on : .off
      stack.addArrangedSubview(filesCheck)

      addSeparator()

      if w.filter.advanced || w.filter.tag != nil || w.filter.rule != nil || w.filter.grouping != nil {
        addActionButton("Save as view…", action: #selector(saveAsView))
      }
      addActionButton("All filters…", action: #selector(allFilters))

      let searches = w.catalog.groups(.search)
      if !searches.isEmpty {
        addSeparator()
        let heading = NSTextField(labelWithString: "Saved views")
        heading.font = HaruTypography.sectionCaption
        heading.textColor = HaruColors.textSecondary
        stack.addArrangedSubview(heading)

        for (index, record) in searches.enumerated() {
          let symbol = record.filter?.favorite == true ? "star.fill" : "line.3.horizontal.decrease.circle"
          let btn = NSButton(title: record.name, image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage(), target: self, action: #selector(openSavedSearch(_:)))
          btn.tag = index
          btn.isBordered = false
          btn.alignment = .left
          btn.imagePosition = .imageLeading
          btn.font = HaruTypography.compactControl
          addFullWidth(btn, height: HaruMetrics.compactControlHeight)
        }

        let editPopup = NSPopUpButton(frame: .zero, pullsDown: true)
        editPopup.addItem(withTitle: "Edit saved views")
        for record in searches { editPopup.addItem(withTitle: record.name) }
        editPopup.target = self
        editPopup.action = #selector(editSavedSearch(_:))
        addFullWidth(editPopup)
      }

      if w.filter != SearchFilter() {
        addSeparator()
        addActionButton("Clear filters", action: #selector(clearFilters))
      }
    }

    private func addFullWidth(_ subview: NSView, height: CGFloat? = nil) {
      stack.addArrangedSubview(subview)
      subview.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
      if let height { subview.heightAnchor.constraint(equalToConstant: height).isActive = true }
    }

    private func addSeparator() {
      let sep = NSBox()
      sep.boxType = .separator
      addFullWidth(sep)
    }

    private func addActionButton(_ title: String, action: Selector) {
      let button = NSButton(title: title, target: self, action: action)
      button.isBordered = false
      button.alignment = .left
      button.font = HaruTypography.compactControl
      addFullWidth(button, height: HaruMetrics.compactControlHeight)
    }

    @objc private func tagSelected(_ sender: NSPopUpButton) {
      let tags = w.catalog.groups(.tag)
      let idx = sender.indexOfSelectedItem
      w.filter.tag = idx > 0 && idx - 1 < tags.count ? tags[idx - 1].id : nil
    }

    @objc private func toggleStarred(_ sender: NSButton) {
      w.filter.starred = sender.state == .on
    }

    @objc private func toggleFiles(_ sender: NSButton) {
      w.filter.filesOnly = sender.state == .on
    }

    @objc private func saveAsView() {
      let suggestedName = w.filter.tag.map { w.catalog.label($0) } ?? "Filtered view"
      onDismiss()
      w.editingSearch = CollectionRecord(kind: .search, filter: w.filter, name: suggestedName)
    }

    @objc private func allFilters() {
      onDismiss()
      w.editingSearch = CollectionRecord(kind: .search, filter: w.filter, name: "")
    }

    @objc private func openSavedSearch(_ sender: NSButton) {
      let searches = w.catalog.groups(.search)
      guard searches.indices.contains(sender.tag), let filter = searches[sender.tag].filter else { return }
      w.openNamedView("search." + searches[sender.tag].id, criteria: filter)
      onDismiss()
    }

    @objc private func editSavedSearch(_ sender: NSPopUpButton) {
      let searches = w.catalog.groups(.search)
      let idx = sender.indexOfSelectedItem - 1
      guard searches.indices.contains(idx) else { return }
      let record = searches[idx]
      onDismiss()
      w.editingSearch = record
    }

    @objc private func clearFilters() {
      w.clearViewFilters()
    }
  }

#elseif os(iOS)
  @MainActor
  final class SearchActions<Record: Entity>: UIViewController {
    private let w: Library<Record>
    private let onDismiss: () -> Void
    private let stack = UIStackView()
    private var subscription: AnyCancellable?

    init(w: Library<Record>, onDismiss: @escaping () -> Void) {
      self.w = w
      self.onDismiss = onDismiss
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfacePopover
      let height = min(480, 220 + CGFloat(w.catalog.groups(.search).count) * 48)
      preferredContentSize = CGSize(width: 280, height: height)

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(scroll)

      stack.axis = .vertical
      stack.spacing = 10
      stack.alignment = .fill
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)

      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

        stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 12),
        stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 12),
        stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -12),
        stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -12),
        stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -24)
      ])

      rebuild()
      subscription = w.objectWillChange
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.rebuild() }
    }

    private func rebuild() {
      stack.arrangedSubviews.forEach { $0.removeFromSuperview() }

      let tags = w.catalog.groups(.tag)
      if !tags.isEmpty {
        let button = UIButton(type: .system)
        var config = UIButton.Configuration.gray()
        config.title = w.filter.tag.map { w.catalog.label($0) } ?? "Any \(w.kind.tagSingular)"
        config.indicator = .popup
        button.configuration = config
        button.contentHorizontalAlignment = .leading
        button.showsMenuAsPrimaryAction = true
        var actions = [
          UIAction(title: "Any \(w.kind.tagSingular)", state: w.filter.tag == nil ? .on : .off) { [weak self] _ in
            self?.w.filter.tag = nil
          }
        ]
        for tag in tags {
          let id = tag.id
          actions.append(
            UIAction(title: w.catalog.label(id), state: w.filter.tag == id ? .on : .off) { [weak self] _ in
              self?.w.filter.tag = id
            }
          )
        }
        button.menu = UIMenu(title: w.kind.tagTitle, children: actions)
        stack.addArrangedSubview(button)
        addSeparator()
      }

      let starTitle = w.kind == .journal ? "Favorites only" : "Pinned only"
      stack.addArrangedSubview(switchRow(starTitle, isOn: w.filter.starred) { [weak self] on in
        self?.w.filter.starred = on
      })
      stack.addArrangedSubview(switchRow("With attachments", isOn: w.filter.filesOnly) { [weak self] on in
        self?.w.filter.filesOnly = on
      })

      addSeparator()

      if w.filter.advanced || w.filter.tag != nil || w.filter.rule != nil || w.filter.grouping != nil {
        stack.addArrangedSubview(actionButton("Save as view…", symbol: "bookmark") { [weak self] in
          guard let self else { return }
          let suggestedName = self.w.filter.tag.map { self.w.catalog.label($0) } ?? "Filtered view"
          self.onDismiss()
          self.w.editingSearch = CollectionRecord(kind: .search, filter: self.w.filter, name: suggestedName)
        })
      }

      stack.addArrangedSubview(actionButton("All filters…", symbol: "line.3.horizontal.decrease") { [weak self] in
        guard let self else { return }
        self.onDismiss()
        self.w.editingSearch = CollectionRecord(kind: .search, filter: self.w.filter, name: "")
      })

      let searches = w.catalog.groups(.search)
      if !searches.isEmpty {
        addSeparator()
        let heading = UILabel()
        heading.text = "Saved views"
        heading.font = HaruTypography.sectionCaption
        heading.adjustsFontForContentSizeCategory = true
        heading.textColor = HaruColors.textSecondary
        stack.addArrangedSubview(heading)

        for record in searches {
          let symbol = record.filter?.favorite == true ? "star.fill" : "line.3.horizontal.decrease.circle"
          stack.addArrangedSubview(actionButton(record.name, symbol: symbol) { [weak self] in
            guard let self, let filter = record.filter else { return }
            self.w.openNamedView("search." + record.id, criteria: filter)
            self.onDismiss()
          })
        }

        let editButton = UIButton(type: .system)
        var editConfig = UIButton.Configuration.plain()
        editConfig.title = "Edit saved views"
        editConfig.indicator = .popup
        editConfig.baseForegroundColor = HaruColors.textSecondary
        editButton.configuration = editConfig
        editButton.contentHorizontalAlignment = .leading
        editButton.showsMenuAsPrimaryAction = true
        editButton.menu = UIMenu(children: searches.map { record in
          UIAction(title: record.name) { [weak self] _ in
            guard let self else { return }
            self.onDismiss()
            self.w.editingSearch = record
          }
        })
        stack.addArrangedSubview(editButton)
      }

      if w.filter != SearchFilter() {
        addSeparator()
        stack.addArrangedSubview(actionButton("Clear filters", symbol: "xmark.circle") { [weak self] in
          self?.w.clearViewFilters()
        })
      }
    }

    private func addSeparator() {
      let sep = UIView()
      sep.backgroundColor = .separator
      sep.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale).isActive = true
      stack.addArrangedSubview(sep)
    }

    private func switchRow(_ title: String, isOn: Bool, changed: @escaping (Bool) -> Void) -> UIView {
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = 8
      let label = UILabel()
      label.text = title
      label.font = HaruTypography.compactControl
      label.adjustsFontForContentSizeCategory = true
      label.textColor = HaruColors.textPrimary
      let toggle = UISwitch()
      toggle.isOn = isOn
      toggle.addAction(UIAction { [weak toggle] _ in
        if let toggle { changed(toggle.isOn) }
      }, for: .valueChanged)
      row.addArrangedSubview(label)
      row.addArrangedSubview(toggle)
      return row
    }

    private func actionButton(_ title: String, symbol: String? = nil, run: @escaping () -> Void) -> UIButton {
      var config = UIButton.Configuration.plain()
      config.title = title
      config.image = symbol.flatMap { UIImage(systemName: $0) }
      config.imagePadding = 8
      config.baseForegroundColor = HaruColors.textPrimary
      let button = UIButton(configuration: config, primaryAction: UIAction { _ in run() })
      button.contentHorizontalAlignment = .leading
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.compactControlHeight).isActive = true
      return button
    }
  }
#endif

// MARK: - Tasks Filter Options, Popover & View Strip

#if TASKS
  @MainActor struct TaskFilterOptions {
    let w: TaskList
    struct Option: Identifiable {
      let id: String
      let title: String
      var rule: TaskRule?
    }

    var categories: [Option] {
      [
        Option(id: "status", title: "Status"), Option(id: "priority", title: "Priority"),
        Option(id: "tag", title: "Label"), Option(id: "collectionID", title: "List"),
        Option(id: "date", title: "Due date"),
        Option(id: "recurring", title: "Recurrence"), Option(id: "dependencies", title: "Dependencies"),
        Option(id: "starred", title: "Pinned"), Option(id: "filesOnly", title: "With attachments")
      ]
    }

    func values(_ field: String) -> [Option] {
      func choice(_ title: String, _ value: String = "", op: String = "is", exclude: Bool = false) -> Option {
        Option(id: "\(op):\(value):\(exclude)", title: title,
               rule: TaskRule(field: field, op: op, value: value, exclude: exclude))
      }
      switch field {
      case "status":
        var seen = Set<String>()
        return (Stage.standard + w.catalog.groups(.project).flatMap { $0.planning?.stages ?? [] })
          .filter { seen.insert($0.id).inserted }.map { choice($0.name, $0.id) }
      case "priority":
        return [choice("High", "3"), choice("Medium", "2"), choice("Low", "1"), choice("None", op: "empty")]
      case "date":
        return [choice("Overdue", "0", op: "before"), choice("Today", "0"), choice("Tomorrow", "1"),
                choice("This week", "6", op: "through"), choice("No due date", op: "empty")]
      case "recurring":
        return [choice("Recurring"), choice("Non-recurring", exclude: true)]
      case "dependencies":
        return ["blocked", "blocking", "waiting", "available"].map {
          let rule = TaskRule(field: $0)
          return Option(id: $0, title: w.ruleConditionLabel(rule), rule: rule)
        }
      default:
        return w.catalog.groups(field == "tag" ? .tag : .project).map { choice(w.catalog.label($0.id), $0.id) }
      }
    }

    func isSelected(_ option: Option, _ conditions: [TaskList.FilterCondition]) -> Bool {
      if let rule = option.rule {
        return conditions.contains { $0.values.contains { $0.semanticallyEquals(rule) } }
      }
      return conditions.contains { $0.id == option.id }
    }
  }

  enum TaskHeaderMetrics {
    static let navigation: CGFloat = 44
    static let strip: CGFloat = 32
  }

  #if os(iOS)
    @MainActor
    final class TaskFilterPopover: UIViewController, UITextFieldDelegate {
      private let w: TaskList
      private let onDismiss: (() -> Void)?
      private var category: String?
      private var search = ""
      private var revision = 0
      private var selection = PaletteSelectionState()
      private var subscription: AnyCancellable?

      private let backButton = UIButton(type: .system)
      private let titleLabel = UILabel()
      private let clearButton = UIButton(type: .system)
      private let conditionsStack = UIStackView()
      private let conditionsDivider = UIView()
      private let searchField = UITextField()
      private let table = PaletteTable()
      private let emptyLabel = UILabel()
      private let footerDivider = UIView()
      private let footerStack = UIStackView()
      private let advancedButton = UIButton(type: .system)
      private let summaryLabel = UILabel()

      private typealias Option = TaskFilterOptions.Option
      private var choices: TaskFilterOptions { TaskFilterOptions(w: w) }

      init(w: TaskList, onDismiss: (() -> Void)? = nil) {
        self.w = w
        self.onDismiss = onDismiss
        super.init(nibName: nil, bundle: nil)
      }

      required init?(coder: NSCoder) { nil }

      override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = HaruColors.surfacePopover
        preferredContentSize = CGSize(width: 320, height: 420)

        let root = UIStackView()
        root.axis = .vertical
        root.spacing = 6
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)

        let header = UIStackView()
        header.axis = .horizontal
        header.alignment = .center
        header.spacing = 8

        backButton.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        backButton.accessibilityLabel = String(localized: "Back")
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)

        titleLabel.font = HaruTypography.controlMedium
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.textColor = HaruColors.textPrimary

        clearButton.setTitle("Clear all", for: .normal)
        clearButton.titleLabel?.font = HaruTypography.compactControl
        clearButton.addTarget(self, action: #selector(clearAllTapped), for: .touchUpInside)

        let spacer = UIView()
        header.addArrangedSubview(backButton)
        header.addArrangedSubview(titleLabel)
        header.addArrangedSubview(spacer)
        header.addArrangedSubview(clearButton)
        header.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        root.addArrangedSubview(header)

        conditionsStack.axis = .vertical
        conditionsStack.spacing = 2
        root.addArrangedSubview(conditionsStack)

        conditionsDivider.backgroundColor = .separator
        conditionsDivider.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale).isActive = true
        root.addArrangedSubview(conditionsDivider)

        searchField.borderStyle = .roundedRect
        searchField.font = HaruTypography.input
        searchField.adjustsFontForContentSizeCategory = true
        searchField.clearButtonMode = .whileEditing
        searchField.delegate = self
        searchField.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
        searchField.heightAnchor.constraint(greaterThanOrEqualToConstant: 38).isActive = true
        root.addArrangedSubview(searchField)

        emptyLabel.text = "No results"
        emptyLabel.font = HaruTypography.supporting
        emptyLabel.textColor = HaruColors.textTertiary
        emptyLabel.textAlignment = .center
        root.addArrangedSubview(emptyLabel)

        table.activate = { [weak self] item in self?.selectByID(item.id) }
        root.addArrangedSubview(table)

        footerDivider.backgroundColor = .separator
        footerDivider.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale).isActive = true
        root.addArrangedSubview(footerDivider)

        footerStack.axis = .horizontal
        footerStack.alignment = .center
        advancedButton.setTitle("Advanced…", for: .normal)
        advancedButton.titleLabel?.font = HaruTypography.compactControl
        advancedButton.addTarget(self, action: #selector(advancedTapped), for: .touchUpInside)
        summaryLabel.font = HaruTypography.supporting
        summaryLabel.textColor = HaruColors.textSecondary
        summaryLabel.textAlignment = .right
        footerStack.addArrangedSubview(advancedButton)
        footerStack.addArrangedSubview(UIView())
        footerStack.addArrangedSubview(summaryLabel)
        footerStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 36).isActive = true
        root.addArrangedSubview(footerStack)

        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
          root.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
          root.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12),
          root.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -12),
          root.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -10)
        ])

        reload()
        subscription = w.$filter
          .dropFirst()
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in self?.reload() }
      }

      private func close() {
        if let onDismiss { onDismiss() } else { dismiss(animated: true) }
      }

      @objc private func backTapped() {
        if category == nil { close() }
        else {
          category = nil
          search = ""
          searchField.text = ""
          reload()
        }
      }

      @objc private func clearAllTapped() {
        w.clearFilterCriteria()
        category = nil
        search = ""
        searchField.text = ""
        reload()
      }

      @objc private func advancedTapped() {
        close()
        w.editingSearch = CollectionRecord(kind: .search, filter: w.filter.criteriaOnly, name: "")
      }

      @objc private func searchChanged() {
        guard searchField.markedTextRange == nil else { return }
        search = searchField.text ?? ""
        reload()
      }

      private var currentOptions: [Option] {
        (category.map(choices.values) ?? choices.categories).filter {
          search.isEmpty || $0.title.localizedStandardContains(search)
        }
      }

      private func selectByID(_ id: String) {
        guard let option = currentOptions.first(where: { $0.id == id }) else { return }
        if let rule = option.rule {
          w.toggleFilterValue(rule)
        } else if ["starred", "filesOnly"].contains(option.id) {
          w.replaceCondition(option.id)
        } else {
          category = option.id
          search = ""
          searchField.text = ""
        }
        reload()
      }

      private func editCondition(_ id: String) {
        if ["blocked", "blocking", "waiting", "available"].contains(id) { category = "dependencies" }
        else if choices.categories.contains(where: { $0.id == id }) { category = id }
        else { advancedTapped(); return }
        search = ""
        searchField.text = ""
        reload()
      }

      private func reload() {
        revision &+= 1
        let conditions = w.filterConditions
        backButton.isHidden = category == nil
        titleLabel.text = choices.categories.first { $0.id == category }?.title ?? "Filters"
        clearButton.isEnabled = w.hasActiveFilter
        searchField.placeholder = category == nil ? "Add filter" : "Search values"

        conditionsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let showConditions = category == nil && !conditions.isEmpty
        conditionsStack.isHidden = !showConditions
        conditionsDivider.isHidden = !showConditions
        if showConditions {
          for condition in conditions.prefix(3) {
            let row = UIStackView()
            row.axis = .horizontal
            row.alignment = .center
            row.spacing = 6
            let labelBtn = UIButton(type: .system)
            labelBtn.setTitle(condition.label, for: .normal)
            labelBtn.titleLabel?.font = HaruTypography.compactControl
            labelBtn.contentHorizontalAlignment = .leading
            labelBtn.addAction(UIAction { [weak self] _ in self?.editCondition(condition.id) }, for: .touchUpInside)
            let removeBtn = UIButton(type: .system)
            removeBtn.setImage(UIImage(systemName: "xmark"), for: .normal)
            removeBtn.accessibilityLabel = "Remove \(condition.label)"
            removeBtn.widthAnchor.constraint(equalToConstant: 32).isActive = true
            removeBtn.addAction(UIAction { [weak self] _ in self?.w.replaceCondition(condition.id) }, for: .touchUpInside)
            row.addArrangedSubview(labelBtn)
            row.addArrangedSubview(removeBtn)
            conditionsStack.addArrangedSubview(row)
          }
        }

        let options = currentOptions
        let items = options.map { option in
          PaletteItem(
            id: option.id,
            title: option.title,
            icon: choices.isSelected(option, conditions) ? "checkmark" : (category == nil ? "chevron.right" : nil),
            taskPriorityGlyph: category == "priority" ? TaskPriorityGlyph(priority: Int(option.rule?.value ?? "")) : nil,
            action: .execute { [weak self] in self?.selectByID(option.id) }
          )
        }
        emptyLabel.isHidden = !items.isEmpty
        table.isHidden = items.isEmpty
        if !items.isEmpty {
          table.update(sections: [PaletteSection(id: "options", title: "", items: items)], revision: revision)
        }

        footerDivider.isHidden = category != nil
        footerStack.isHidden = category != nil
        summaryLabel.text = conditions.count > 1 ? "\(conditions.count) conditions · Match all" : ""
      }
    }
  #endif

  // MARK: - TaskViewStrip (macOS NSView & iOS UIView)

  @MainActor
  private enum SavedViewDrop {
    static func handler(
      session: SavedMove,
      id: String,
      move: @escaping (String) -> Bool
    ) -> SpatialStringDropDelegate {
      SpatialStringDropDelegate(
        onEntered: { _ in session.hover(id, over: true) },
        onUpdated: { _ in .move },
        onExited: { session.hover(id, over: false) },
        onPerform: { [weak session] ids, _ in
          guard let session, let source = session.source, ids == [source], session.target == id
          else { return false }
          session.end()
          return source != id && move(source)
        }
      )
    }
  }

  #if os(macOS)
    @MainActor
    final class TaskViewStrip: NSView {
      override var isFlipped: Bool { true }
      private let w: TaskList
      private let scroll = NSScrollView()
      private let pillsStack = NSStackView()
      private let actionsStack = NSStackView()
      private let dragSurface = CalendarDragSurface(frame: .zero)
      private let savedMove = SavedMove()
      private var savedSlots = [String: SavedPillSlot]()
      private var savedOrder = [String]()
      private struct StripSnapshot: Equatable {
        struct SavedEntry: Equatable {
          let id: String
          let name: String
          let modified: Bool
        }
        let hasProjectOverview: Bool
        let showingOverview: Bool
        let activeView: TaskList.ViewIdentity
        let defaultModified: Bool
        let saved: [SavedEntry]
        let temporary: [TaskList.ViewIdentity]
        let viewModified: Bool
        let viewConflict: Bool
        let hasActiveFilter: Bool
      }
      private var lastSnapshot: StripSnapshot?
      private var pendingReload = false
      private var subscription: AnyCancellable?
      private var savedSubscription: AnyCancellable?
      private var landingSubscription: AnyCancellable?

      private final class ViewPillButton: NSButton {
        var onTap: (() -> Void)?
        var contextMenuBuilder: (() -> NSMenu?)?
        var dragEntry: MacDragController.Entry?
        var isSelectedPill = false { didSet { needsDisplay = true } }
        var isModifiedPill = false { didSet { needsDisplay = true } }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
          if window != nil && window !== newWindow {
            MacDragController.shared.unregister(for: self)
          }
          super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
          super.viewDidMoveToWindow()
          if window != nil, let dragEntry {
            MacDragController.shared.register(dragEntry, for: self)
          }
        }

        override init(frame frameRect: NSRect) {
          super.init(frame: frameRect)
          isBordered = false
          focusRingType = .none
          font = HaruTypography.compactControl
          target = self
          action = #selector(handleClick)
          wantsLayer = true
          layer?.cornerRadius = 13.5
        }
        required init?(coder: NSCoder) { nil }

        @objc private func handleClick() { onTap?() }

        override func menu(for event: NSEvent) -> NSMenu? {
          contextMenuBuilder?()
        }

        override func draw(_ dirtyRect: NSRect) {
          if isSelectedPill {
            HaruColors.primaryTone(opacity: 0.1).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
          }
          super.draw(dirtyRect)
          if isModifiedPill {
            HaruColors.textSecondary.setFill()
            let dot = CGRect(x: bounds.width - 10, y: (bounds.height - 5) / 2, width: 5, height: 5)
            NSBezierPath(ovalIn: dot).fill()
          }
        }
      }

      init(w: TaskList) {
        self.w = w
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: TaskHeaderMetrics.strip))

        addSubview(dragSurface)

        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = false
        scroll.documentView = pillsStack
        dragSurface.addSubview(scroll)

        pillsStack.orientation = .horizontal
        pillsStack.alignment = .centerY
        pillsStack.spacing = 4

        actionsStack.orientation = .horizontal
        actionsStack.alignment = .centerY
        actionsStack.spacing = 6
        dragSurface.addSubview(actionsStack)

        reload()
        subscription = w.objectWillChange
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in self?.reload() }
        savedSubscription = savedMove.$source
          .merge(with: savedMove.$target)
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in self?.updateSavedMoveLayout() }
        landingSubscription = LandingVisibility.shared.$ids
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in self?.updateSavedMoveLayout() }
      }

      required init?(coder: NSCoder) { nil }

      override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { savedMove.end() }
        super.viewWillMove(toWindow: newWindow)
      }

      override func layout() {
        super.layout()
        dragSurface.frame = bounds
        let actionsSize = actionsStack.fittingSize
        let actionsW = actionsStack.arrangedSubviews.isEmpty ? 0 : actionsSize.width
        actionsStack.frame = CGRect(x: bounds.width - actionsW, y: 0, width: actionsW, height: bounds.height)
        let scrollW = max(0, bounds.width - actionsW - (actionsW > 0 ? 6 : 0))
        scroll.frame = CGRect(x: 0, y: 0, width: scrollW, height: bounds.height)
        let pillsW = max(scrollW, pillsStack.fittingSize.width)
        pillsStack.frame = CGRect(x: 0, y: 0, width: pillsW, height: bounds.height)
        updateSavedMoveLayout(animated: false)
      }

        override var isHidden: Bool {
          didSet {
            if !isHidden && pendingReload { reload() }
          }
        }

        override func viewDidUnhide() {
          super.viewDidUnhide()
          guard pendingReload, !isHiddenOrHasHiddenAncestor else { return }
          DispatchQueue.main.async { [weak self] in
            guard let self, self.pendingReload, !self.isHiddenOrHasHiddenAncestor else { return }
            self.reload()
          }
        }

        private func reload() {
          if isHidden || isHiddenOrHasHiddenAncestor {
            pendingReload = true
            return
          }
          pendingReload = false
          let records = w.savedViews
          let snapshot = StripSnapshot(
            hasProjectOverview: w.hasProjectOverview,
            showingOverview: w.showingOverview,
            activeView: w.activeView,
            defaultModified: w.modified(.defaultView),
            saved: records.map {
              .init(id: $0.id, name: $0.name, modified: w.modified(.saved($0.id)))
            },
            temporary: w.temporaryViews,
            viewModified: w.viewModified,
            viewConflict: w.viewConflict,
            hasActiveFilter: w.hasActiveFilter
          )
          if snapshot == lastSnapshot { return }
          lastSnapshot = snapshot
          let order = records.map(\.id)
        if order != savedOrder {
          savedMove.end()
          savedOrder = order
        }
        savedSlots.removeAll()
        pillsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        actionsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        if w.hasProjectOverview {
          addPill(
            title: String(localized: "Overview"),
            selected: w.showingOverview,
            modified: false,
            temporary: false,
            tap: { [weak self] in self?.w.openProjectOverview() },
            menu: { [weak self] in self?.makeBesideMenu(.overview) }
          )
        }

        let defaultSelected = !w.showingOverview && w.activeView == .defaultView
        addPill(
          title: w.hasProjectOverview ? String(localized: "Tasks") : String(localized: "Default"),
          selected: defaultSelected,
          modified: w.modified(.defaultView),
          temporary: false,
          tap: { [weak self] in self?.w.activateView(.defaultView) },
          menu: { [weak self] in self?.makeDefaultMenu(selected: defaultSelected) }
        )

        for record in records {
          let identity = TaskList.ViewIdentity.saved(record.id)
          let selected = !w.showingOverview && w.activeView == identity
          addSavedPill(
            record: record,
            identity: identity,
            selected: selected,
            modified: w.modified(identity)
          )
        }

        for identity in w.temporaryViews {
          let selected = !w.showingOverview && w.activeView == identity
          addPill(
            title: String(localized: "Untitled"),
            selected: selected,
            modified: w.modified(identity),
            temporary: true,
            tap: { [weak self] in self?.w.activateView(identity) },
            menu: { [weak self] in self?.makeBesideMenu(.view(identity)) }
          )
        }

        let plus = HaruTooltipNSButton(frame: CGRect(x: 0, y: 0, width: 26, height: 26))
        plus.isBordered = false
        plus.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "New view")
        plus.target = self
        plus.action = #selector(createTemporaryView)
        plus.setAccessibilityLabel("New view")
        plus.widthAnchor.constraint(equalToConstant: 26).isActive = true
        plus.heightAnchor.constraint(equalToConstant: 26).isActive = true
        pillsStack.addArrangedSubview(plus)

        if !w.showingOverview {
          if case .temporary = w.activeView {
            addConfigButton("Discard", action: #selector(discardTemporary))
            addConfigButton("Save view…", action: #selector(saveNewView))
          } else if w.viewModified || w.viewConflict {
            addConfigButton("Revert", action: #selector(revertView))
            let saveTitle = w.activeView == .defaultView && w.hasActiveFilter ? "Save as…" : "Save"
            addConfigButton(saveTitle, action: #selector(saveCurrentView))
          }
        }
        updateSavedMoveLayout(animated: false)
        needsLayout = true
      }

      private func makePillButton(
        title: String,
        selected: Bool,
        modified: Bool,
        temporary: Bool,
        tap: @escaping () -> Void,
        menu: @escaping () -> NSMenu?
      ) -> (ViewPillButton, CGFloat) {
        let btn = ViewPillButton()
        if temporary {
          let italic = NSFontManager.shared.convert(HaruTypography.compactControl, toHaveTrait: .italicFontMask)
          btn.attributedTitle = NSAttributedString(
            string: title,
            attributes: [.font: italic, .foregroundColor: HaruColors.textPrimary]
          )
        } else {
          btn.title = title
          btn.contentTintColor = HaruColors.textPrimary
        }
        btn.isSelectedPill = selected
        btn.isModifiedPill = modified
        btn.onTap = tap
        btn.contextMenuBuilder = menu
        btn.setAccessibilitySelected(selected)
        let extra = modified ? 28.0 : 20.0
        let width = ceil((title as NSString).size(withAttributes: [.font: HaruTypography.compactControl]).width) + extra
        return (btn, width)
      }

      private func addPill(
        title: String,
        selected: Bool,
        modified: Bool,
        temporary: Bool,
        tap: @escaping () -> Void,
        menu: @escaping () -> NSMenu?
      ) {
        let (btn, width) = makePillButton(
          title: title, selected: selected, modified: modified, temporary: temporary, tap: tap, menu: menu
        )
        btn.widthAnchor.constraint(equalToConstant: width).isActive = true
        btn.heightAnchor.constraint(equalToConstant: 27).isActive = true
        pillsStack.addArrangedSubview(btn)
      }

      private func addSavedPill(
        record: CollectionRecord,
        identity: TaskList.ViewIdentity,
        selected: Bool,
        modified: Bool
      ) {
        let (btn, width) = makePillButton(
          title: record.name,
          selected: selected,
          modified: modified,
          temporary: false,
          tap: { [weak self] in self?.w.activateView(identity) },
          menu: { [weak self] in self?.makeSavedMenu(record, selected: selected) }
        )
        savedMove.widths[record.id] = width
        let dropHandler = SavedViewDrop.handler(session: savedMove, id: record.id) { [weak self] source in
          self?.w.moveView(source, to: record.id) ?? false
        }
        let slot = SavedPillSlot(id: record.id, button: btn, move: savedMove, handler: dropHandler)
        slot.translatesAutoresizingMaskIntoConstraints = false
        slot.widthAnchor.constraint(equalToConstant: width).isActive = true
        slot.heightAnchor.constraint(equalToConstant: 27).isActive = true
        btn.dragEntry = MacDragController.Entry(
          view: btn,
          direct: true,
          isEnabled: { [weak self] in self?.w.savedViews.contains { $0.id == record.id } ?? false },
          payload: { record.id },
          nativePreview: { [weak btn] in
            guard let btn else { return nil }
            return NativeDragPreview.snapshot(of: btn, padding: 0, cornerRadius: 13.5, shadow: false)
          },
          sourceView: { [weak btn] in btn },
          onBegin: { [weak self, weak btn] in
            guard let self, let btn, btn.window != nil else { return }
            self.savedMove.begin(record.id, order: self.w.savedViews.map(\.id))
            DragCard.shared.begin(source: btn, canvas: self.dragSurface)
          },
          onEnd: { [weak self] _ in self?.savedMove.end() }
        )
        pillsStack.addArrangedSubview(slot)
        savedSlots[record.id] = slot
      }

      private func updateSavedMoveLayout(animated: Bool = true) {
        for slot in savedSlots.values { slot.update(animated: animated) }
      }

      private final class SavedPillSlot: NSView {
        override var isFlipped: Bool { true }
        let id: String
        let button: ViewPillButton
        let marker: Region.Marker
        let landing: NSView
        private let move: SavedMove
        private let highlight = NSView()

        init(id: String, button: ViewPillButton, move: SavedMove, handler: SpatialStringDropDelegate) {
          self.id = id
          self.button = button
          self.move = move
          self.marker = Region(handler: handler, savedMove: move).make()
          self.landing = Landing.make()
          super.init(frame: .zero)
          highlight.wantsLayer = true
          highlight.layer?.cornerRadius = DragDropTuning.previewCornerRadius
          highlight.layer?.cornerCurve = .continuous
          highlight.isHidden = true
          highlight.setAccessibilityElement(false)
          addSubview(highlight)
          addSubview(button)
          addSubview(landing)
          addSubview(marker)
        }
        required init?(coder: NSCoder) { nil }

        override func viewDidChangeEffectiveAppearance() {
          super.viewDidChangeEffectiveAppearance()
          updateHighlight()
        }

        override func layout() {
          super.layout()
          highlight.frame = bounds
          marker.frame = bounds
          landing.frame = bounds
          if bounds.width > 0 { move.widths[id] = bounds.width }
          button.frame = bounds.offsetBy(dx: move.displacement(id), dy: 0)
          button.alphaValue = dragHidden ? 0 : 1
          highlight.isHidden = move.target != id
          updateHighlight()
        }

        func update(animated: Bool) {
          guard bounds.width > 0 else { return }
          move.widths[id] = bounds.width
          let target = bounds.offsetBy(dx: move.displacement(id), dy: 0)
          let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
          if animated && !reduceMotion && move.source != nil {
            button.moveWithSpring(to: target, reduceMotion: false)
          } else if button.frame != target {
            button.frame = target
          }
          button.alphaValue = dragHidden ? 0 : 1
          highlight.isHidden = move.target != id
          updateHighlight()
        }

        private var dragHidden: Bool {
          move.source == id || LandingVisibility.shared.ids.contains(id)
        }

        private func updateHighlight() {
          effectiveAppearance.performAsCurrentDrawingAppearance {
            highlight.layer?.backgroundColor = Kind.tasks.tint.withAlphaComponent(0.075).cgColor
          }
        }
      }

      private func addConfigButton(_ title: String, action: Selector) {
        let btn = NSButton(title: title, target: self, action: action)
        btn.isBordered = false
        btn.font = HaruTypography.compactControl
        btn.contentTintColor = HaruColors.textSecondary
        actionsStack.addArrangedSubview(btn)
      }

      private func makeBesideMenu(_ destination: TaskList.Beside) -> NSMenu? {
        guard w.canOpenBeside else { return nil }
        let menu = NSMenu()
        let item = NSMenuItem(title: "Open beside", action: #selector(openBesideMenuItem(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = destination
        menu.addItem(item)
        return menu
      }

      private func makeDefaultMenu(selected: Bool) -> NSMenu? {
        let menu = NSMenu()
        if w.canOpenBeside {
          let item = NSMenuItem(title: "Open beside", action: #selector(openBesideMenuItem(_:)), keyEquivalent: "")
          item.target = self
          item.representedObject = TaskList.Beside.view(.defaultView)
          menu.addItem(item)
        }
        if selected {
          let save = NSMenuItem(title: "Save as new view…", action: #selector(saveNewView), keyEquivalent: "")
          save.target = self
          menu.addItem(save)
          let useDefault = NSMenuItem(title: "Use as default for similar views", action: #selector(useAsDefault), keyEquivalent: "")
          useDefault.target = self
          menu.addItem(useDefault)
          let reset = NSMenuItem(title: "Reset to default", action: #selector(resetToDefault), keyEquivalent: "")
          reset.target = self
          menu.addItem(reset)
        }
        return menu.items.isEmpty ? nil : menu
      }

      private func makeSavedMenu(_ record: CollectionRecord, selected: Bool) -> NSMenu {
        let menu = NSMenu()
        if w.canOpenBeside {
          let item = NSMenuItem(title: "Open beside", action: #selector(openBesideMenuItem(_:)), keyEquivalent: "")
          item.target = self
          item.representedObject = TaskList.Beside.view(.saved(record.id))
          menu.addItem(item)
        }
        let rename = NSMenuItem(title: "Rename…", action: #selector(renameMenuItem(_:)), keyEquivalent: "")
        rename.target = self
        rename.representedObject = record
        menu.addItem(rename)

        let dup = NSMenuItem(title: "Duplicate", action: #selector(duplicateMenuItem(_:)), keyEquivalent: "")
        dup.target = self
        dup.representedObject = record
        menu.addItem(dup)

        if selected {
          let saveNew = NSMenuItem(title: "Save as new view…", action: #selector(saveNewView), keyEquivalent: "")
          saveNew.target = self
          menu.addItem(saveNew)
          if w.viewModified {
            let revert = NSMenuItem(title: "Revert changes", action: #selector(revertView), keyEquivalent: "")
            revert.target = self
            menu.addItem(revert)
          }
        }
        menu.addItem(.separator())
        let del = NSMenuItem(title: "Delete view", action: #selector(deleteMenuItem(_:)), keyEquivalent: "")
        del.target = self
        del.representedObject = record
        menu.addItem(del)
        return menu
      }

      @objc private func createTemporaryView() { w.createTemporaryView() }
      @objc private func discardTemporary() { w.discardTemporaryView() }
      @objc private func revertView() { w.revertView() }
      @objc private func useAsDefault() { w.useViewAsDefault() }
      @objc private func resetToDefault() { w.resetView() }
      @objc private func saveNewView() { promptViewName(editing: nil) }

      @objc private func saveCurrentView() {
        if let record = w.selectedView {
          if w.viewConflict { presentConflict(record) }
          else { _ = w.saveView(named: record.name, updating: record) }
        } else if w.hasActiveFilter {
          promptViewName(editing: nil)
        } else {
          w.saveDefaultView()
        }
      }

      @objc private func openBesideMenuItem(_ sender: NSMenuItem) {
        if let dest = sender.representedObject as? TaskList.Beside { w.openBeside(dest) }
      }
      @objc private func renameMenuItem(_ sender: NSMenuItem) {
        if let record = sender.representedObject as? CollectionRecord { promptViewName(editing: record) }
      }
      @objc private func duplicateMenuItem(_ sender: NSMenuItem) {
        if let record = sender.representedObject as? CollectionRecord { w.duplicateView(record) }
      }
      @objc private func deleteMenuItem(_ sender: NSMenuItem) {
        if let record = sender.representedObject as? CollectionRecord { confirmDelete(record) }
      }

      private func promptViewName(editing: CollectionRecord?) {
        let alert = NSAlert()
        alert.messageText = editing == nil ? "Save view" : "Rename view"
        if editing == nil {
          alert.informativeText = "Save the current configuration in \(w.viewDestination)."
        }
        let field = NSTextField(frame: CGRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "View name"
        field.stringValue = editing?.name ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: editing == nil ? "Save view" : "Rename")
        alert.addButton(withTitle: "Cancel")
        if let window {
          alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let trimmed = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if let editing { _ = self.w.renameView(editing, to: trimmed) }
            else { _ = self.w.saveView(named: trimmed) }
          }
        }
      }

      private func presentConflict(_ record: CollectionRecord) {
        let alert = NSAlert()
        alert.messageText = "This view changed on another device"
        alert.addButton(withTitle: "Save as new view…")
        alert.addButton(withTitle: "Use incoming version")
        alert.addButton(withTitle: "Replace incoming version")
        alert.addButton(withTitle: "Cancel")
        if let window {
          alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn: self.promptViewName(editing: nil)
            case .alertSecondButtonReturn: self.w.revertView()
            case .alertThirdButtonReturn: _ = self.w.saveView(named: record.name, updating: record, overwrite: true)
            default: break
            }
          }
        }
      }

      private func confirmDelete(_ record: CollectionRecord) {
        let alert = NSAlert()
        alert.messageText = "Delete view and discard its changes?"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete view")
        alert.addButton(withTitle: "Cancel")
        if let window {
          alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.w.deleteView(record)
          }
        }
      }
    }

  #elseif os(iOS)
    @MainActor
    final class TaskViewStrip: UIView {
      private let w: TaskList
      private let scroll = UIScrollView()
      private let pillsStack = UIStackView()
      private let actionsStack = UIStackView()
      private let dragSurface = CalendarDragSurface(frame: .zero)
      private let savedMove = SavedMove()
      private var savedSlots = [String: SavedPillSlot]()
      private var savedOrder = [String]()
      private struct StripSnapshot: Equatable {
        struct SavedEntry: Equatable {
          let id: String
          let name: String
          let modified: Bool
        }
        let hasProjectOverview: Bool
        let showingOverview: Bool
        let activeView: TaskList.ViewIdentity
        let defaultModified: Bool
        let saved: [SavedEntry]
        let temporary: [TaskList.ViewIdentity]
        let viewModified: Bool
        let viewConflict: Bool
        let hasActiveFilter: Bool
      }
      private var lastSnapshot: StripSnapshot?
      private var pendingReload = false
      private var subscription: AnyCancellable?
      private var savedSubscription: AnyCancellable?
      private var landingSubscription: AnyCancellable?

      init(w: TaskList) {
        self.w = w
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: TaskHeaderMetrics.strip).isActive = true

        dragSurface.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dragSurface)

        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        dragSurface.addSubview(row)

        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        pillsStack.axis = .horizontal
        pillsStack.alignment = .center
        pillsStack.spacing = 4
        pillsStack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(pillsStack)

        actionsStack.axis = .horizontal
        actionsStack.alignment = .center
        actionsStack.spacing = 6
        actionsStack.setContentHuggingPriority(.required, for: .horizontal)

        row.addArrangedSubview(scroll)
        row.addArrangedSubview(actionsStack)

        NSLayoutConstraint.activate([
          dragSurface.topAnchor.constraint(equalTo: topAnchor),
          dragSurface.leadingAnchor.constraint(equalTo: leadingAnchor),
          dragSurface.trailingAnchor.constraint(equalTo: trailingAnchor),
          dragSurface.bottomAnchor.constraint(equalTo: bottomAnchor),

          row.topAnchor.constraint(equalTo: dragSurface.topAnchor),
          row.leadingAnchor.constraint(equalTo: dragSurface.leadingAnchor),
          row.trailingAnchor.constraint(equalTo: dragSurface.trailingAnchor),
          row.bottomAnchor.constraint(equalTo: dragSurface.bottomAnchor),

          pillsStack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
          pillsStack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
          pillsStack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
          pillsStack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
          pillsStack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)
        ])

        reload()
        subscription = w.objectWillChange
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in self?.reload() }
        savedSubscription = savedMove.$source
          .merge(with: savedMove.$target)
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in self?.updateSavedMoveLayout() }
        landingSubscription = LandingVisibility.shared.$ids
          .receive(on: RunLoop.main)
          .sink { [weak self] _ in self?.updateSavedMoveLayout() }
      }

      required init?(coder: NSCoder) { nil }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { savedMove.end() }
      }

      private var presenter: UIViewController? {
        var next: UIResponder? = self
        while let current = next {
          if let vc = current as? UIViewController { return vc }
          next = current.next
        }
        return nil
      }

        override var isHidden: Bool {
          didSet {
            if !isHidden && pendingReload { reload() }
          }
        }

        private func reload() {
          if isHidden {
            pendingReload = true
            return
          }
          pendingReload = false
          let records = w.savedViews
          let snapshot = StripSnapshot(
            hasProjectOverview: w.hasProjectOverview,
            showingOverview: w.showingOverview,
            activeView: w.activeView,
            defaultModified: w.modified(.defaultView),
            saved: records.map {
              .init(id: $0.id, name: $0.name, modified: w.modified(.saved($0.id)))
            },
            temporary: w.temporaryViews,
            viewModified: w.viewModified,
            viewConflict: w.viewConflict,
            hasActiveFilter: w.hasActiveFilter
          )
          if snapshot == lastSnapshot { return }
          lastSnapshot = snapshot
          let order = records.map(\.id)
        if order != savedOrder {
          savedMove.end()
          savedOrder = order
        }
        savedSlots.removeAll()
        pillsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        actionsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        if w.hasProjectOverview {
          addPill(
            title: String(localized: "Overview"),
            selected: w.showingOverview,
            modified: false,
            temporary: false,
            tap: { [weak self] in self?.w.openProjectOverview() },
            menu: nil
          )
        }

        let defaultSelected = !w.showingOverview && w.activeView == .defaultView
        addPill(
          title: w.hasProjectOverview ? String(localized: "Tasks") : String(localized: "Default"),
          selected: defaultSelected,
          modified: w.modified(.defaultView),
          temporary: false,
          tap: { [weak self] in self?.w.activateView(.defaultView) },
          menu: defaultSelected ? UIMenu(children: [
            UIAction(title: "Save as new view…") { [weak self] _ in self?.promptViewName(editing: nil) },
            UIAction(title: "Use as default for similar views") { [weak self] _ in self?.w.useViewAsDefault() },
            UIAction(title: "Reset to default") { [weak self] _ in self?.w.resetView() }
          ]) : nil
        )

        for record in records {
          let identity = TaskList.ViewIdentity.saved(record.id)
          let selected = !w.showingOverview && w.activeView == identity
          var items: [UIAction] = [
            UIAction(title: "Rename…") { [weak self] _ in self?.promptViewName(editing: record) },
            UIAction(title: "Duplicate") { [weak self] _ in self?.w.duplicateView(record) }
          ]
          if selected {
            items.append(UIAction(title: "Save as new view…") { [weak self] _ in self?.promptViewName(editing: nil) })
            if w.viewModified {
              items.append(UIAction(title: "Revert changes") { [weak self] _ in self?.w.revertView() })
            }
          }
          items.append(UIAction(title: "Delete view", attributes: .destructive) { [weak self] _ in
            self?.confirmDelete(record)
          })
          addSavedPill(
            record: record,
            identity: identity,
            selected: selected,
            modified: w.modified(identity),
            menu: UIMenu(children: items)
          )
        }

        for identity in w.temporaryViews {
          let selected = !w.showingOverview && w.activeView == identity
          addPill(
            title: String(localized: "Untitled"),
            selected: selected,
            modified: w.modified(identity),
            temporary: true,
            tap: { [weak self] in self?.w.activateView(identity) },
            menu: nil
          )
        }

        let plus = UIButton(type: .system)
        plus.setImage(UIImage(systemName: "plus"), for: .normal)
        plus.tintColor = HaruColors.textSecondary
        plus.accessibilityLabel = "New view"
        plus.widthAnchor.constraint(equalToConstant: 28).isActive = true
        plus.heightAnchor.constraint(equalToConstant: 28).isActive = true
        plus.addAction(UIAction { [weak self] _ in self?.w.createTemporaryView() }, for: .touchUpInside)
        pillsStack.addArrangedSubview(plus)

        if !w.showingOverview {
          if case .temporary = w.activeView {
            addAction("Discard") { [weak self] in self?.w.discardTemporaryView() }
            addAction("Save view…") { [weak self] in self?.promptViewName(editing: nil) }
          } else if w.viewModified || w.viewConflict {
            addAction("Revert") { [weak self] in self?.w.revertView() }
            let title = w.activeView == .defaultView && w.hasActiveFilter ? "Save as…" : "Save"
            addAction(title) { [weak self] in self?.saveCurrentView() }
          }
        }
        updateSavedMoveLayout(animated: false)
      }

      private func makePillButton(
        title: String,
        selected: Bool,
        modified: Bool,
        temporary: Bool,
        tap: @escaping () -> Void
      ) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 10, bottom: 4, trailing: 10)
        config.title = modified ? "\(title) •" : title
        config.baseForegroundColor = HaruColors.textPrimary
        config.background.backgroundColor = selected ? HaruColors.primaryTone(opacity: 0.1) : .clear
        config.background.cornerRadius = 13.5
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
          var out = incoming
          let base = HaruTypography.compactControl
          if temporary, let italicDesc = base.fontDescriptor.withSymbolicTraits(.traitItalic) {
            out.font = UIFont(descriptor: italicDesc, size: base.pointSize)
          } else {
            out.font = base
          }
          return out
        }
        let button = UIButton(configuration: config, primaryAction: UIAction { _ in tap() })
        button.accessibilityTraits = selected ? [.button, .selected] : [.button]
        button.accessibilityValue = modified ? String(localized: "Unsaved changes") : nil
        return button
      }

      private func addPill(
        title: String,
        selected: Bool,
        modified: Bool,
        temporary: Bool,
        tap: @escaping () -> Void,
        menu: UIMenu?
      ) {
        let button = makePillButton(
          title: title, selected: selected, modified: modified, temporary: temporary, tap: tap
        )
        button.menu = menu
        pillsStack.addArrangedSubview(button)
      }

      private func addSavedPill(
        record: CollectionRecord,
        identity: TaskList.ViewIdentity,
        selected: Bool,
        modified: Bool,
        menu: UIMenu
      ) {
        let button = makePillButton(
          title: record.name,
          selected: selected,
          modified: modified,
          temporary: false,
          tap: { [weak self] in self?.w.activateView(identity) }
        )
        button.menu = menu
        let dropHandler = SavedViewDrop.handler(session: savedMove, id: record.id) { [weak self] source in
          self?.w.moveView(source, to: record.id) ?? false
        }
        let slot = SavedPillSlot(
          id: record.id,
          button: button,
          move: savedMove,
          handler: dropHandler,
          onBegin: { [weak self, weak button] in
            guard let self else { return }
            self.savedMove.begin(record.id, order: self.w.savedViews.map(\.id))
            if let button, let root = button.window {
              DragCard.shared.begin(source: button, canvas: root)
            }
          },
          onEnd: { [weak self] _ in self?.savedMove.end() }
        )
        savedMove.widths[record.id] = slot.intrinsicContentSize.width
        pillsStack.addArrangedSubview(slot)
        savedSlots[record.id] = slot
      }

      private func updateSavedMoveLayout(animated: Bool = true) {
        for slot in savedSlots.values { slot.update(animated: animated) }
      }

      private final class SavedPillSlot: UIView {
        let id: String
        let button: UIButton
        let marker: Region.Marker
        let landing: UIView
        let dragSource: NativeDragSource
        private let move: SavedMove
        private let highlight = UIView()

        init(
          id: String,
          button: UIButton,
          move: SavedMove,
          handler: SpatialStringDropDelegate,
          onBegin: @escaping () -> Void,
          onEnd: @escaping (Bool) -> Void
        ) {
          self.id = id
          self.button = button
          self.move = move
          self.marker = Region(handler: handler, savedMove: move).make()
          self.landing = Landing.make()
          self.dragSource = NativeDragSource(
            view: button, payload: { id }, onBegin: onBegin, onEnd: onEnd
          )
          super.init(frame: .zero)
          clipsToBounds = false
          backgroundColor = .clear
          highlight.isUserInteractionEnabled = false
          highlight.layer.cornerRadius = DragDropTuning.previewCornerRadius
          highlight.isHidden = true
          addSubview(highlight)
          addSubview(button)
          addSubview(landing)
          addSubview(marker)
        }
        required init?(coder: NSCoder) { nil }

        override var intrinsicContentSize: CGSize {
          let size = button.intrinsicContentSize
          if size.width > 1, size.height > 1 { return size }
          return button.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude))
        }

        override func layoutSubviews() {
          super.layoutSubviews()
          highlight.frame = bounds
          marker.frame = bounds
          landing.frame = bounds
          button.bounds = CGRect(origin: .zero, size: bounds.size)
          button.center = CGPoint(x: bounds.midX, y: bounds.midY)
          if bounds.width > 0 { move.widths[id] = bounds.width }
          highlight.backgroundColor = Kind.tasks.tint.withAlphaComponent(0.075)
          applyMove(animated: false)
        }

        func update(animated: Bool) {
          guard bounds.width > 0 else { return }
          move.widths[id] = bounds.width
          applyMove(animated: animated)
        }

        private func applyMove(animated: Bool) {
          let target = CGAffineTransform(translationX: move.displacement(id), y: 0)
          let hidden = move.source == id || LandingVisibility.shared.ids.contains(id)
          highlight.isHidden = move.target != id
          if animated && move.source != nil && !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
              withDuration: DragDropTuning.displacementSpringResponse,
              delay: 0,
              usingSpringWithDamping: DragDropTuning.displacementSpringDamping,
              initialSpringVelocity: 0,
              options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
              self.button.transform = target
              self.button.alpha = hidden ? 0 : 1
            }
          } else {
            button.transform = target
            button.alpha = hidden ? 0 : 1
          }
        }
      }

      private func addAction(_ title: String, run: @escaping () -> Void) {
        let btn = UIButton(type: .system)
        btn.setTitle(title, for: .normal)
        btn.titleLabel?.font = HaruTypography.compactControl
        btn.addAction(UIAction { _ in run() }, for: .touchUpInside)
        actionsStack.addArrangedSubview(btn)
      }

      private func saveCurrentView() {
        if let record = w.selectedView {
          if w.viewConflict { presentConflict(record) }
          else { _ = w.saveView(named: record.name, updating: record) }
        } else if w.hasActiveFilter {
          promptViewName(editing: nil)
        } else {
          w.saveDefaultView()
        }
      }

      private func promptViewName(editing: CollectionRecord?) {
        guard let presenter else { return }
        let alert = UIAlertController(
          title: editing == nil ? "Save view" : "Rename view",
          message: editing == nil ? "Save the current configuration in \(w.viewDestination)." : nil,
          preferredStyle: .alert
        )
        alert.addTextField { field in
          field.placeholder = "View name"
          field.text = editing?.name ?? ""
        }
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: editing == nil ? "Save view" : "Rename", style: .default) { [weak self, weak alert] _ in
          guard let self, let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
          else { return }
          if let editing { _ = self.w.renameView(editing, to: text) }
          else { _ = self.w.saveView(named: text) }
        })
        presenter.present(alert, animated: true)
      }

      private func presentConflict(_ record: CollectionRecord) {
        guard let presenter else { return }
        let alert = UIAlertController(
          title: "This view changed on another device",
          message: nil,
          preferredStyle: .actionSheet
        )
        alert.addAction(UIAlertAction(title: "Save as new view…", style: .default) { [weak self] _ in
          self?.promptViewName(editing: nil)
        })
        alert.addAction(UIAlertAction(title: "Use incoming version", style: .default) { [weak self] _ in
          self?.w.revertView()
        })
        alert.addAction(UIAlertAction(title: "Replace incoming version", style: .destructive) { [weak self] _ in
          _ = self?.w.saveView(named: record.name, updating: record, overwrite: true)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.popoverPresentationController?.sourceView = self
        presenter.present(alert, animated: true)
      }

      private func confirmDelete(_ record: CollectionRecord) {
        guard let presenter else { return }
        let alert = UIAlertController(
          title: "Delete view and discard its changes?",
          message: nil,
          preferredStyle: .actionSheet
        )
        alert.addAction(UIAlertAction(title: "Delete view", style: .destructive) { [weak self] _ in
          self?.w.deleteView(record)
        })
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.popoverPresentationController?.sourceView = self
        presenter.present(alert, animated: true)
      }
    }
  #endif
#endif

// MARK: - Active Filter Labels

extension Library {
  var activeFilterLabels: [String] {
    let w = self
    let f = w.filter
    var result: [String] = []
    if !f.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      result.append("Search: “\(f.text)”")
    }
    if let id = f.collection { result.append(w.catalog.label(id)) }
    if let id = f.tag { result.append("\(w.kind.tagTitle): " + w.catalog.label(id)) }
    if f.filesOnly { result.append("Attachments") }
    if f.starred { result.append(w.kind == .journal ? "Favorites" : "Pinned") }
    if f.titleOnly { result.append("Title only") }
    if let start = f.start {
      result.append("From " + start.formatted(date: .abbreviated, time: .omitted))
    }
    if let end = f.end {
      result.append("Before " + end.formatted(date: .abbreviated, time: .omitted))
    }
    if f.rule != nil { result.append("Conditions") }
    if let sort = f.sort { result.append("By " + sort) }
    if let grouping = f.grouping { result.append(w.kind.groupingDisplayName(grouping)) }
    return result
  }
}
