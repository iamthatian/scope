import Combine
import Foundation
#if os(macOS)
  import AppKit

  @MainActor
  final class SearchFilters<Record: Entity>: NSViewController {
    private let library: Library<Record>
    private var record: CollectionRecord
    private var criteria: SearchFilter
    private var saving: Bool
    private var subscription: AnyCancellable?

    private let stack = NSStackView()
    private let queryField = NSTextField()
    private let titleOnlyCheck = NSButton(checkboxWithTitle: "Title only", target: nil, action: nil)
    private let collectionPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let tagPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let descendantsCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let filesOnlyCheck = NSButton(checkboxWithTitle: "Has attachments", target: nil, action: nil)
    private let starredCheck = NSButton(checkboxWithTitle: "Pinned only", target: nil, action: nil)
    private let fromCheck = NSButton(checkboxWithTitle: "From", target: nil, action: nil)
    private let fromPicker = NSDatePicker()
    private let throughCheck = NSButton(checkboxWithTitle: "Through", target: nil, action: nil)
    private let throughPicker = NSDatePicker()
    #if !TASKS
      private let saveToggle = NSButton(checkboxWithTitle: "", target: nil, action: nil)
      private let nameField = NSTextField()
      private let deleteButton = NSButton(title: "", target: nil, action: nil)
    #endif
    private let validationLabel = NSTextField(wrappingLabelWithString: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let resetButton = NSButton(title: "Reset", target: nil, action: nil)
    private let applyButton = NSButton(title: "Apply", target: nil, action: nil)

    private var collectionIDs: [String?] = [nil]
    private var tagIDs: [String?] = [nil]

    init(library: Library<Record>, record: CollectionRecord) {
      self.library = library
      self.record = record
      self.criteria = record.filter ?? SearchFilter()
      #if TASKS
        self.saving = false
      #else
        self.saving = record.revision == 0 && !record.name.isEmpty
      #endif
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    private var isInvalid: Bool {
      #if TASKS
        if let rule = criteria.rule, !rule.valid { return true }
      #endif
      if let start = criteria.start, let end = criteria.end { return end <= start }
      return false
    }

    override func loadView() {
      let size = CGSize(width: library.kind == .tasks ? 520 : 400, height: library.kind == .tasks ? 630 : 520)
      preferredContentSize = size
      let root = DesktopSurface(HaruColors.surfaceBase)
      root.frame = CGRect(origin: .zero, size: size)
      view = root

      let scroll = NSScrollView()
      scroll.drawsBackground = false
      scroll.hasVerticalScroller = true
      scroll.autohidesScrollers = true
      scroll.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(scroll)

      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 12
      stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.documentView = stack

      let footer = NSView()
      footer.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(footer)

      let separator = NSBox()
      separator.boxType = .separator
      separator.translatesAutoresizingMaskIntoConstraints = false
      footer.addSubview(separator)

      let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelTapped))
      cancelButton.bezelStyle = .rounded
      cancelButton.keyEquivalent = "\u{1b}"
      cancelButton.translatesAutoresizingMaskIntoConstraints = false
      footer.addSubview(cancelButton)

      resetButton.bezelStyle = .rounded
      resetButton.target = self
      resetButton.action = #selector(resetTapped)
      resetButton.translatesAutoresizingMaskIntoConstraints = false
      footer.addSubview(resetButton)

      applyButton.bezelStyle = .rounded
      applyButton.keyEquivalent = "\r"
      applyButton.bezelColor = .controlAccentColor
      applyButton.contentTintColor = HaruColors.onPrimaryAction
      applyButton.target = self
      applyButton.action = #selector(applyTapped)
      applyButton.translatesAutoresizingMaskIntoConstraints = false
      footer.addSubview(applyButton)

      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: root.topAnchor),
        scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: footer.topAnchor),
        stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
        stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),

        footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        footer.heightAnchor.constraint(equalToConstant: 48),

        separator.topAnchor.constraint(equalTo: footer.topAnchor),
        separator.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
        separator.trailingAnchor.constraint(equalTo: footer.trailingAnchor),

        cancelButton.leadingAnchor.constraint(equalTo: footer.leadingAnchor, constant: 16),
        cancelButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

        applyButton.trailingAnchor.constraint(equalTo: footer.trailingAnchor, constant: -16),
        applyButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor),

        resetButton.trailingAnchor.constraint(equalTo: applyButton.leadingAnchor, constant: -8),
        resetButton.centerYAnchor.constraint(equalTo: footer.centerYAnchor)
      ])

      buildForm()
      syncControls()

      subscription = library.objectWillChange
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.syncValidation() }
    }

    override func cancelOperation(_ sender: Any?) {
      closeSheet()
    }

    private func buildForm() {
      let titleLabel = NSTextField(labelWithString: "Filters")
      titleLabel.font = HaruTypography.inlineTitle
      titleLabel.textColor = HaruColors.textPrimary
      stack.addArrangedSubview(titleLabel)

      queryField.placeholderString = "Contains…"
      queryField.font = HaruTypography.input
      queryField.bezelStyle = .roundedBezel
      queryField.target = self
      queryField.action = #selector(queryEdited)
      NotificationCenter.default.addObserver(
        self, selector: #selector(textDidChangeNotification(_:)),
        name: NSControl.textDidChangeNotification, object: queryField
      )
      addFullWidth(queryField, height: HaruMetrics.controlHeight)

      titleOnlyCheck.target = self
      titleOnlyCheck.action = #selector(toggleChanged)
      stack.addArrangedSubview(titleOnlyCheck)

      addPopupRow(
        label: library.kind.groupLabel(library.kind.primary),
        popup: collectionPopup,
        kind: library.kind.primary,
        ids: &collectionIDs,
        action: #selector(collectionChanged)
      )
      addPopupRow(
        label: library.kind.groupLabel(.tag),
        popup: tagPopup,
        kind: .tag,
        ids: &tagIDs,
        action: #selector(tagChanged)
      )

      descendantsCheck.title = "Include nested groups and \(library.kind.tagPlural)"
      descendantsCheck.target = self
      descendantsCheck.action = #selector(toggleChanged)
      stack.addArrangedSubview(descendantsCheck)

      filesOnlyCheck.target = self
      filesOnlyCheck.action = #selector(toggleChanged)
      stack.addArrangedSubview(filesOnlyCheck)

      if library.kind != .journal {
        starredCheck.target = self
        starredCheck.action = #selector(toggleChanged)
        stack.addArrangedSubview(starredCheck)
      }

      let hint = NSTextField(
        wrappingLabelWithString: "Use quotes for an exact phrase, ㅅㅇ for 서울, or a trailing ~ for a typo, like meetign~."
      )
      hint.font = HaruTypography.supporting
      hint.textColor = HaruColors.textSecondary
      addFullWidth(hint)

      let dateDivider = NSBox()
      dateDivider.boxType = .separator
      addFullWidth(dateDivider)

      let dateHeading = NSTextField(labelWithString: library.kind == .journal ? "Entry date" : "Last modified")
      dateHeading.font = HaruTypography.sectionCaption
      dateHeading.textColor = HaruColors.textPrimary
      stack.addArrangedSubview(dateHeading)

      addDateRow(check: fromCheck, picker: fromPicker, toggleAction: #selector(fromToggleChanged), dateAction: #selector(fromDateChanged))
      addDateRow(check: throughCheck, picker: throughPicker, toggleAction: #selector(throughToggleChanged), dateAction: #selector(throughDateChanged))

      #if TASKS
        let criteriaView = TaskCriteria(criteria: criteria, catalog: library.catalog) { [weak self] updated in
          self?.criteria.rule = updated.rule
          self?.syncValidation()
        }
        addFullWidth(criteriaView)
      #else
        if record.revision == 0 {
          saveToggle.title = library.kind == .tasks ? "Save as filter" : "Save as a view"
          saveToggle.target = self
          saveToggle.action = #selector(saveToggleChanged)
          stack.addArrangedSubview(saveToggle)
        }

        nameField.placeholderString = "View name"
        nameField.font = HaruTypography.input
        nameField.bezelStyle = .roundedBezel
        NotificationCenter.default.addObserver(
          self, selector: #selector(textDidChangeNotification(_:)),
          name: NSControl.textDidChangeNotification, object: nameField
        )
        addFullWidth(nameField, height: HaruMetrics.controlHeight)

        deleteButton.title = library.kind == .tasks ? "Delete filter" : "Delete saved search"
        deleteButton.bezelStyle = .rounded
        deleteButton.contentTintColor = HaruColors.destructive
        deleteButton.target = self
        deleteButton.action = #selector(deleteTapped)
        stack.addArrangedSubview(deleteButton)
      #endif

      validationLabel.font = HaruTypography.supporting
      validationLabel.textColor = HaruColors.validationError
      addFullWidth(validationLabel)

      errorLabel.font = HaruTypography.supporting
      errorLabel.textColor = HaruColors.validationError
      addFullWidth(errorLabel)
    }

    private func addFullWidth(_ subview: NSView, height: CGFloat? = nil) {
      stack.addArrangedSubview(subview)
      subview.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
      if let height { subview.heightAnchor.constraint(equalToConstant: height).isActive = true }
    }

    private func addPopupRow(
      label: String,
      popup: NSPopUpButton,
      kind: GroupKind,
      ids: inout [String?],
      action: Selector
    ) {
      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 8

      let fieldLabel = NSTextField(labelWithString: label)
      fieldLabel.font = HaruTypography.propertyLabel
      fieldLabel.textColor = HaruColors.textSecondary
      fieldLabel.widthAnchor.constraint(equalToConstant: 96).isActive = true

      popup.removeAllItems()
      ids = [nil]
      popup.addItem(withTitle: "Any")
      for group in library.catalog.groups(kind) {
        ids.append(group.id)
        popup.addItem(withTitle: library.catalog.label(group.id))
      }
      popup.target = self
      popup.action = action
      row.addArrangedSubview(fieldLabel)
      row.addArrangedSubview(popup)
      addFullWidth(row)
    }

    private func addDateRow(
      check: NSButton,
      picker: NSDatePicker,
      toggleAction: Selector,
      dateAction: Selector
    ) {
      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 8

      check.target = self
      check.action = toggleAction
      check.widthAnchor.constraint(equalToConstant: 96).isActive = true

      picker.datePickerStyle = .textFieldAndStepper
      picker.datePickerElements = [.yearMonthDay]
      picker.target = self
      picker.action = dateAction

      row.addArrangedSubview(check)
      row.addArrangedSubview(picker)
      addFullWidth(row)
    }

    private func syncControls() {
      queryField.stringValue = criteria.text
      titleOnlyCheck.state = criteria.titleOnly ? .on : .off
      if let idx = collectionIDs.firstIndex(of: criteria.collection) {
        collectionPopup.selectItem(at: idx)
      } else {
        collectionPopup.selectItem(at: 0)
      }
      if let idx = tagIDs.firstIndex(of: criteria.tag) {
        tagPopup.selectItem(at: idx)
      } else {
        tagPopup.selectItem(at: 0)
      }
      descendantsCheck.state = criteria.descendants == true ? .on : .off
      filesOnlyCheck.state = criteria.filesOnly ? .on : .off
      starredCheck.state = criteria.starred ? .on : .off

      fromCheck.state = criteria.start != nil ? .on : .off
      fromPicker.isEnabled = criteria.start != nil
      fromPicker.dateValue = criteria.start ?? Date()

      throughCheck.state = criteria.end != nil ? .on : .off
      throughPicker.isEnabled = criteria.end != nil
      throughPicker.dateValue = criteria.end.map { $0.addingTimeInterval(-1) } ?? Date()

      #if !TASKS
        saveToggle.state = saving ? .on : .off
        nameField.stringValue = record.name
        let showSave = saving || record.revision > 0
        nameField.isHidden = !showSave
        deleteButton.isHidden = record.revision == 0
      #endif
      syncValidation()
    }

    private func syncValidation() {
      let invalid = isInvalid
      validationLabel.isHidden = !invalid
      if invalid {
        validationLabel.stringValue = criteria.rule?.valid == false
          ? "Finish each condition or remove it."
          : "Choose an end date on or after the start date."
      }
      errorLabel.stringValue = library.error ?? ""
      errorLabel.isHidden = library.error == nil

      resetButton.isEnabled = criteria != SearchFilter()
      let isSaving = saving || record.revision > 0
      applyButton.title = isSaving ? "Save" : "Apply"
      applyButton.isEnabled = !invalid
        && (!isSaving || !record.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @objc private func textDidChangeNotification(_ note: Notification) {
      guard let field = note.object as? NSTextField else { return }
      if field === queryField {
        criteria.text = field.stringValue
      }
      #if !TASKS
        if field === nameField {
          record.name = field.stringValue
        }
      #endif
      syncValidation()
    }

    @objc private func queryEdited() {
      criteria.text = queryField.stringValue
      syncValidation()
    }

    @objc private func toggleChanged() {
      criteria.titleOnly = titleOnlyCheck.state == .on
      criteria.descendants = descendantsCheck.state == .on
      criteria.filesOnly = filesOnlyCheck.state == .on
      if library.kind != .journal {
        criteria.starred = starredCheck.state == .on
      }
      syncValidation()
    }

    @objc private func collectionChanged() {
      let idx = collectionPopup.indexOfSelectedItem
      criteria.collection = collectionIDs.indices.contains(idx) ? collectionIDs[idx] : nil
      syncValidation()
    }

    @objc private func tagChanged() {
      let idx = tagPopup.indexOfSelectedItem
      criteria.tag = tagIDs.indices.contains(idx) ? tagIDs[idx] : nil
      syncValidation()
    }

    @objc private func fromToggleChanged() {
      if fromCheck.state == .on {
        if let interval = Calendar.current.dateInterval(of: .day, for: fromPicker.dateValue) {
          criteria.start = interval.start
        }
      } else {
        criteria.start = nil
      }
      fromPicker.isEnabled = criteria.start != nil
      syncValidation()
    }

    @objc private func fromDateChanged() {
      if let interval = Calendar.current.dateInterval(of: .day, for: fromPicker.dateValue) {
        criteria.start = interval.start
      }
      syncValidation()
    }

    @objc private func throughToggleChanged() {
      if throughCheck.state == .on {
        if let interval = Calendar.current.dateInterval(of: .day, for: throughPicker.dateValue) {
          criteria.end = interval.end
        }
      } else {
        criteria.end = nil
      }
      throughPicker.isEnabled = criteria.end != nil
      syncValidation()
    }

    @objc private func throughDateChanged() {
      if let interval = Calendar.current.dateInterval(of: .day, for: throughPicker.dateValue) {
        criteria.end = interval.end
      }
      syncValidation()
    }

    #if !TASKS
      @objc private func saveToggleChanged() {
        saving = saveToggle.state == .on
        syncControls()
      }

      @objc private func deleteTapped() {
        var removed = record
        removed.removed = true
        if library.saveGroup(removed) { closeSheet() }
        else { syncValidation() }
      }
    #endif

    @objc private func resetTapped() {
      criteria = SearchFilter()
      syncControls()
    }

    @objc private func cancelTapped() {
      closeSheet()
    }

    @objc private func applyTapped() {
      guard !isInvalid else { return }
      if saving || record.revision > 0 {
        record.filter = library.kind == .tasks ? criteria.criteriaOnly : criteria
        guard library.saveGroup(record) else {
          syncValidation()
          return
        }
      }
      #if TASKS
        if let tasks = library as? TaskList {
          tasks.applySavedFilter(criteria)
          closeSheet()
          return
        }
      #endif
      library.filter = criteria
      closeSheet()
    }

    private func closeSheet() {
      if let sheet = view.window, let parent = sheet.sheetParent {
        parent.endSheet(sheet)
      } else {
        dismiss(nil)
      }
    }
  }

#elseif os(iOS)
  import UIKit

  @MainActor
  final class SearchFilters<Record: Entity>: UIViewController {
    private let library: Library<Record>
    private var record: CollectionRecord
    private var criteria: SearchFilter
    private var saving: Bool
    private var subscription: AnyCancellable?

    private let stack = UIStackView()
    private let queryField = UITextField()
    private let titleOnlySwitch = UISwitch()
    private let collectionButton = UIButton(type: .system)
    private let tagButton = UIButton(type: .system)
    private let descendantsSwitch = UISwitch()
    private let filesOnlySwitch = UISwitch()
    private let starredSwitch = UISwitch()
    private let fromSwitch = UISwitch()
    private let fromPicker = UIDatePicker()
    private let throughSwitch = UISwitch()
    private let throughPicker = UIDatePicker()
    #if !TASKS
      private let saveSwitch = UISwitch()
      private let nameField = UITextField()
      private let deleteButton = UIButton(type: .system)
    #endif
    private let validationLabel = UILabel()
    private let errorLabel = UILabel()
    private var resetBarButton: UIBarButtonItem!
    private var applyBarButton: UIBarButtonItem!

    init(library: Library<Record>, record: CollectionRecord) {
      self.library = library
      self.record = record
      self.criteria = record.filter ?? SearchFilter()
      #if TASKS
        self.saving = false
      #else
        self.saving = record.revision == 0 && !record.name.isEmpty
      #endif
      super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { nil }

    private var isInvalid: Bool {
      #if TASKS
        if let rule = criteria.rule, !rule.valid { return true }
      #endif
      if let start = criteria.start, let end = criteria.end { return end <= start }
      return false
    }

    override func viewDidLoad() {
      super.viewDidLoad()
      title = String(localized: "Filters")
      view.backgroundColor = HaruColors.surfaceBase
      navigationItem.leftBarButtonItem = UIBarButtonItem(
        barButtonSystemItem: .cancel,
        target: self,
        action: #selector(cancelTapped)
      )
      resetBarButton = UIBarButtonItem(
        title: String(localized: "Reset"),
        style: .plain,
        target: self,
        action: #selector(resetTapped)
      )
      applyBarButton = UIBarButtonItem(
        title: String(localized: "Apply"),
        style: .done,
        target: self,
        action: #selector(applyTapped)
      )
      navigationItem.rightBarButtonItems = [applyBarButton, resetBarButton]

      let scroll = UIScrollView()
      scroll.keyboardDismissMode = .interactive
      scroll.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(scroll)

      stack.axis = .vertical
      stack.spacing = 14
      stack.alignment = .fill
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)

      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),

        stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 16),
        stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 16),
        stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -16),
        stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
        stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -32)
      ])

      buildForm()
      syncControls()

      subscription = library.objectWillChange
        .receive(on: RunLoop.main)
        .sink { [weak self] _ in self?.syncValidation() }
    }

    private func buildForm() {
      queryField.placeholder = "Contains…"
      queryField.borderStyle = .roundedRect
      queryField.font = HaruTypography.input
      queryField.adjustsFontForContentSizeCategory = true
      queryField.clearButtonMode = .whileEditing
      queryField.addTarget(self, action: #selector(queryChanged), for: .editingChanged)
      queryField.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.controlHeight).isActive = true
      stack.addArrangedSubview(queryField)

      stack.addArrangedSubview(switchRow("Title only", control: titleOnlySwitch, action: #selector(toggleChanged)))
      stack.addArrangedSubview(pickerRow(library.kind.groupLabel(library.kind.primary), button: collectionButton))
      stack.addArrangedSubview(pickerRow(library.kind.groupLabel(.tag), button: tagButton))
      stack.addArrangedSubview(switchRow("Include nested groups and \(library.kind.tagPlural)", control: descendantsSwitch, action: #selector(toggleChanged)))
      stack.addArrangedSubview(switchRow("Has attachments", control: filesOnlySwitch, action: #selector(toggleChanged)))
      if library.kind != .journal {
        stack.addArrangedSubview(switchRow("Pinned only", control: starredSwitch, action: #selector(toggleChanged)))
      }

      let hint = UILabel()
      hint.text = "Use quotes for an exact phrase, ㅅㅇ for 서울, or a trailing ~ for a typo, like meetign~."
      hint.font = HaruTypography.supporting
      hint.adjustsFontForContentSizeCategory = true
      hint.textColor = HaruColors.textSecondary
      hint.numberOfLines = 0
      stack.addArrangedSubview(hint)

      let divider = UIView()
      divider.backgroundColor = .separator
      divider.heightAnchor.constraint(equalToConstant: 1.0 / UIScreen.main.scale).isActive = true
      stack.addArrangedSubview(divider)

      let dateHeading = UILabel()
      dateHeading.text = library.kind == .journal ? "Entry date" : "Last modified"
      dateHeading.font = HaruTypography.inlineTitle
      dateHeading.adjustsFontForContentSizeCategory = true
      dateHeading.textColor = HaruColors.textPrimary
      stack.addArrangedSubview(dateHeading)

      stack.addArrangedSubview(dateRow("From", toggle: fromSwitch, picker: fromPicker, toggleAction: #selector(fromToggleChanged), dateAction: #selector(fromDateChanged)))
      stack.addArrangedSubview(dateRow("Through", toggle: throughSwitch, picker: throughPicker, toggleAction: #selector(throughToggleChanged), dateAction: #selector(throughDateChanged)))

      #if TASKS
        let criteriaView = TaskCriteria(criteria: criteria, catalog: library.catalog) { [weak self] updated in
          self?.criteria.rule = updated.rule
          self?.syncValidation()
        }
        stack.addArrangedSubview(criteriaView)
      #else
        if record.revision == 0 {
          stack.addArrangedSubview(switchRow(
            library.kind == .tasks ? "Save as filter" : "Save as a view",
            control: saveSwitch,
            action: #selector(saveToggleChanged)
          ))
        }

        nameField.placeholder = "View name"
        nameField.borderStyle = .roundedRect
        nameField.font = HaruTypography.input
        nameField.adjustsFontForContentSizeCategory = true
        nameField.addTarget(self, action: #selector(nameChanged), for: .editingChanged)
        nameField.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.controlHeight).isActive = true
        stack.addArrangedSubview(nameField)

        var delConfig = UIButton.Configuration.tinted()
        delConfig.title = library.kind == .tasks ? "Delete filter" : "Delete saved search"
        delConfig.baseForegroundColor = HaruColors.destructive
        delConfig.baseBackgroundColor = HaruColors.destructive.withAlphaComponent(0.12)
        deleteButton.configuration = delConfig
        deleteButton.addTarget(self, action: #selector(deleteTapped), for: .touchUpInside)
        deleteButton.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.controlHeight).isActive = true
        stack.addArrangedSubview(deleteButton)
      #endif

      for label in [validationLabel, errorLabel] {
        label.font = HaruTypography.supporting
        label.adjustsFontForContentSizeCategory = true
        label.textColor = HaruColors.validationError
        label.numberOfLines = 0
        stack.addArrangedSubview(label)
      }
    }

    private func switchRow(_ title: String, control: UISwitch, action: Selector) -> UIView {
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = 12
      let label = UILabel()
      label.text = title
      label.font = HaruTypography.body
      label.adjustsFontForContentSizeCategory = true
      label.textColor = HaruColors.textPrimary
      label.numberOfLines = 0
      control.addTarget(self, action: action, for: .valueChanged)
      row.addArrangedSubview(label)
      row.addArrangedSubview(control)
      return row
    }

    private func pickerRow(_ title: String, button: UIButton) -> UIView {
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = 12
      let label = UILabel()
      label.text = title
      label.font = HaruTypography.propertyLabel
      label.adjustsFontForContentSizeCategory = true
      label.textColor = HaruColors.textSecondary
      button.showsMenuAsPrimaryAction = true
      button.contentHorizontalAlignment = .trailing
      row.addArrangedSubview(label)
      row.addArrangedSubview(button)
      return row
    }

    private func dateRow(
      _ title: String,
      toggle: UISwitch,
      picker: UIDatePicker,
      toggleAction: Selector,
      dateAction: Selector
    ) -> UIView {
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = 10
      let label = UILabel()
      label.text = title
      label.font = HaruTypography.propertyLabel
      label.adjustsFontForContentSizeCategory = true
      label.textColor = HaruColors.textSecondary
      toggle.addTarget(self, action: toggleAction, for: .valueChanged)
      picker.datePickerMode = .date
      picker.preferredDatePickerStyle = .compact
      picker.addTarget(self, action: dateAction, for: .valueChanged)
      row.addArrangedSubview(label)
      row.addArrangedSubview(picker)
      row.addArrangedSubview(toggle)
      return row
    }

    private func rebuildMenus() {
      let primaryKind = library.kind.primary
      let collectionTitle = criteria.collection.map { library.catalog.label($0) } ?? "Any"
      collectionButton.setTitle(collectionTitle, for: .normal)
      var collectionActions = [
        UIAction(title: "Any", state: criteria.collection == nil ? .on : .off) { [weak self] _ in
          self?.criteria.collection = nil
          self?.syncControls()
        }
      ]
      for group in library.catalog.groups(primaryKind) {
        let id = group.id
        collectionActions.append(
          UIAction(title: library.catalog.label(id), state: criteria.collection == id ? .on : .off) { [weak self] _ in
            self?.criteria.collection = id
            self?.syncControls()
          }
        )
      }
      collectionButton.menu = UIMenu(children: collectionActions)

      let tagTitle = criteria.tag.map { library.catalog.label($0) } ?? "Any"
      tagButton.setTitle(tagTitle, for: .normal)
      var tagActions = [
        UIAction(title: "Any", state: criteria.tag == nil ? .on : .off) { [weak self] _ in
          self?.criteria.tag = nil
          self?.syncControls()
        }
      ]
      for group in library.catalog.groups(.tag) {
        let id = group.id
        tagActions.append(
          UIAction(title: library.catalog.label(id), state: criteria.tag == id ? .on : .off) { [weak self] _ in
            self?.criteria.tag = id
            self?.syncControls()
          }
        )
      }
      tagButton.menu = UIMenu(children: tagActions)
    }

    private func syncControls() {
      if queryField.markedTextRange == nil && queryField.text != criteria.text {
        queryField.text = criteria.text
      }
      titleOnlySwitch.isOn = criteria.titleOnly
      descendantsSwitch.isOn = criteria.descendants == true
      filesOnlySwitch.isOn = criteria.filesOnly
      starredSwitch.isOn = criteria.starred
      rebuildMenus()

      fromSwitch.isOn = criteria.start != nil
      fromPicker.isHidden = criteria.start == nil
      fromPicker.date = criteria.start ?? Date()

      throughSwitch.isOn = criteria.end != nil
      throughPicker.isHidden = criteria.end == nil
      throughPicker.date = criteria.end.map { $0.addingTimeInterval(-1) } ?? Date()

      #if !TASKS
        saveSwitch.isOn = saving
        if nameField.markedTextRange == nil && nameField.text != record.name {
          nameField.text = record.name
        }
        let showSave = saving || record.revision > 0
        nameField.isHidden = !showSave
        deleteButton.isHidden = record.revision == 0
      #endif
      syncValidation()
    }

    private func syncValidation() {
      let invalid = isInvalid
      validationLabel.isHidden = !invalid
      if invalid {
        validationLabel.text = criteria.rule?.valid == false
          ? "Finish each condition or remove it."
          : "Choose an end date on or after the start date."
      }
      errorLabel.text = library.error
      errorLabel.isHidden = library.error == nil

      resetBarButton.isEnabled = criteria != SearchFilter()
      let isSaving = saving || record.revision > 0
      applyBarButton.title = isSaving ? String(localized: "Save") : String(localized: "Apply")
      applyBarButton.isEnabled = !invalid
        && (!isSaving || !record.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @objc private func queryChanged() {
      guard queryField.markedTextRange == nil else { return }
      criteria.text = queryField.text ?? ""
      syncValidation()
    }

    @objc private func toggleChanged() {
      criteria.titleOnly = titleOnlySwitch.isOn
      criteria.descendants = descendantsSwitch.isOn
      criteria.filesOnly = filesOnlySwitch.isOn
      if library.kind != .journal {
        criteria.starred = starredSwitch.isOn
      }
      syncValidation()
    }

    @objc private func fromToggleChanged() {
      if fromSwitch.isOn {
        if let interval = Calendar.current.dateInterval(of: .day, for: fromPicker.date) {
          criteria.start = interval.start
        }
      } else {
        criteria.start = nil
      }
      fromPicker.isHidden = criteria.start == nil
      syncValidation()
    }

    @objc private func fromDateChanged() {
      if let interval = Calendar.current.dateInterval(of: .day, for: fromPicker.date) {
        criteria.start = interval.start
      }
      syncValidation()
    }

    @objc private func throughToggleChanged() {
      if throughSwitch.isOn {
        if let interval = Calendar.current.dateInterval(of: .day, for: throughPicker.date) {
          criteria.end = interval.end
        }
      } else {
        criteria.end = nil
      }
      throughPicker.isHidden = criteria.end == nil
      syncValidation()
    }

    @objc private func throughDateChanged() {
      if let interval = Calendar.current.dateInterval(of: .day, for: throughPicker.date) {
        criteria.end = interval.end
      }
      syncValidation()
    }

    #if !TASKS
      @objc private func saveToggleChanged() {
        saving = saveSwitch.isOn
        syncControls()
      }

      @objc private func nameChanged() {
        guard nameField.markedTextRange == nil else { return }
        record.name = nameField.text ?? ""
        syncValidation()
      }

      @objc private func deleteTapped() {
        var removed = record
        removed.removed = true
        if library.saveGroup(removed) { dismiss(animated: true) }
        else { syncValidation() }
      }
    #endif

    @objc private func resetTapped() {
      criteria = SearchFilter()
      syncControls()
    }

    @objc private func cancelTapped() {
      dismiss(animated: true)
    }

    @objc private func applyTapped() {
      guard !isInvalid else { return }
      if saving || record.revision > 0 {
        record.filter = library.kind == .tasks ? criteria.criteriaOnly : criteria
        guard library.saveGroup(record) else {
          syncValidation()
          return
        }
      }
      #if TASKS
        if let tasks = library as? TaskList {
          tasks.applySavedFilter(criteria)
          dismiss(animated: true)
          return
        }
      #endif
      library.filter = criteria
      dismiss(animated: true)
    }
  }
#endif
