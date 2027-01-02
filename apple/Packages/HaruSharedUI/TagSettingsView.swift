import Combine
import Foundation

#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

private func resolvedTagNativeColor(_ name: String?) -> HaruColors.Native? {
  guard let name, !name.isEmpty else { return nil }
  return HaruPaletteColor(rawValue: name.lowercased())?.nativeColor
}

#if os(macOS)
  @MainActor
  final class TagSettingsView<Record: Entity>: NSStackView, NSSearchFieldDelegate {
    private let library: Library<Record>
    private let searchField = NSSearchField()
    private let errorLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.destructive)
    private let rowsStack = NSStackView()
    private let countLabel = SettingsUI.label(
      "", font: HaruTypography.input, color: HaruColors.textSecondary, wrapping: false)
    private var cancellable: AnyCancellable?

    init(library: Library<Record>) {
      self.library = library
      super.init(frame: .zero)
      orientation = .vertical
      alignment = .leading
      spacing = 10
      translatesAutoresizingMaskIntoConstraints = false

      let headerRow = NSStackView()
      headerRow.orientation = .horizontal
      headerRow.alignment = .centerY
      headerRow.spacing = 8
      headerRow.translatesAutoresizingMaskIntoConstraints = false

      let subtitle = SettingsUI.label(
        library.kind == .tasks
          ? String(localized: "Organize tasks across your lists.")
          : String(localized: "Group related items with tags."),
        font: HaruTypography.input,
        color: HaruColors.textSecondary
      )
      let newButton = SettingsUI.button(
        String(localized: "New \(library.kind.tagSingular)"),
        systemImage: "plus",
        style: .primary,
        tint: library.kind.stamp
      ) { [weak self] in
        self?.presentEditor(CollectionRecord(kind: .tag, name: ""), merge: false)
      }
      newButton.setContentHuggingPriority(.required, for: .horizontal)

      headerRow.addArrangedSubview(subtitle)
      headerRow.addArrangedSubview(newButton)
      addArrangedSubview(headerRow)
      headerRow.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      searchField.placeholderString = String(localized: "Search \(library.kind.tagPlural)…")
      searchField.delegate = self
      searchField.translatesAutoresizingMaskIntoConstraints = false
      addArrangedSubview(searchField)
      searchField.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      errorLabel.isHidden = true
      addArrangedSubview(errorLabel)
      errorLabel.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      let columnHeader = NSStackView()
      columnHeader.orientation = .horizontal
      columnHeader.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 4, right: 8)
      columnHeader.translatesAutoresizingMaskIntoConstraints = false
      let nameHeader = SettingsUI.label(
        String(localized: "Name"), font: HaruTypography.sectionCaption,
        color: HaruColors.textSecondary, wrapping: false)
      let countHeader = SettingsUI.label(
        countTitle, font: HaruTypography.sectionCaption,
        color: HaruColors.textSecondary, wrapping: false)
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      columnHeader.addArrangedSubview(nameHeader)
      columnHeader.addArrangedSubview(spacer)
      columnHeader.addArrangedSubview(countHeader)
      addArrangedSubview(columnHeader)
      columnHeader.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      let topDivider = SettingsDivider()
      addArrangedSubview(topDivider)
      topDivider.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      rowsStack.orientation = .vertical
      rowsStack.alignment = .leading
      rowsStack.spacing = 2
      rowsStack.translatesAutoresizingMaskIntoConstraints = false
      addArrangedSubview(rowsStack)
      rowsStack.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      let bottomDivider = SettingsDivider()
      addArrangedSubview(bottomDivider)
      bottomDivider.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

      addArrangedSubview(countLabel)

      cancellable = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.reload()
      }
      reload()
    }

    required init?(coder: NSCoder) { nil }

    private var countTitle: String {
      switch library.kind {
      case .tasks: String(localized: "Tasks")
      case .notes: String(localized: "Notes")
      case .journal: String(localized: "Entries")
      }
    }

    private var filteredTags: [CollectionRecord] {
      let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      return library.catalog.groups(.tag, includeArchived: library.kind == .tasks).filter {
        query.isEmpty || library.catalog.label($0.id).localizedCaseInsensitiveContains(query)
      }
    }

    func controlTextDidChange(_ obj: Notification) {
      reload()
    }

    private func reload() {
      let displayed = filteredTags
      errorLabel.stringValue = library.error ?? ""
      errorLabel.isHidden = library.error == nil

      for view in rowsStack.arrangedSubviews {
        rowsStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }

      if displayed.isEmpty {
        let empty = SettingsUI.label(
          searchField.stringValue.isEmpty
            ? String(localized: "No \(library.kind.tagPlural) to show")
            : String(localized: "No matching \(library.kind.tagPlural)"),
          font: HaruTypography.input,
          color: HaruColors.textSecondary
        )
        rowsStack.addArrangedSubview(empty)
      } else {
        for tag in displayed {
          let row = TagRowView(
            name: library.catalog.label(tag.id),
            color: resolvedTagNativeColor(tag.color) ?? HaruColors.secondaryTone(opacity: 0.35),
            retired: tag.retired == true,
            count: library.tagUsageCount(for: tag.id),
            countTitle: countTitle,
            onSelect: { [weak self] in self?.presentEditor(tag, merge: false) },
            contextMenuBuilder: { [weak self] in self?.buildContextMenu(for: tag) }
          )
          rowsStack.addArrangedSubview(row)
          row.widthAnchor.constraint(equalTo: rowsStack.widthAnchor).isActive = true
        }
      }

      let noun = displayed.count == 1 ? library.kind.tagSingular : library.kind.tagPlural
      countLabel.stringValue = "\(displayed.count) \(noun)"
    }

    private func buildContextMenu(for tag: CollectionRecord) -> NSMenu {
      let menu = NSMenu()
      menu.addItem(
        TagMenuItem(title: String(localized: "Edit…")) { [weak self] in
          self?.presentEditor(tag, merge: false)
        })
      #if TASKS
        if !library.catalog.records.contains(where: { $0.parentID == tag.id && $0.removed != true }),
          library.catalog.groups(.tag).contains(where: { $0.id != tag.id })
        {
          menu.addItem(
            TagMenuItem(title: String(localized: "Merge into…")) { [weak self] in
              self?.presentEditor(tag, merge: true)
            })
        }
        if tag.retired == true {
          menu.addItem(
            TagMenuItem(title: String(localized: "Restore label")) { [weak self] in
              var next = tag
              next.retired = nil
              self?.library.saveGroup(next)
            })
        }
      #endif
      menu.addItem(.separator())
      menu.addItem(
        TagMenuItem(title: String(localized: "Delete…")) { [weak self] in
          self?.confirmDelete(tag)
        })
      return menu
    }

    private func confirmDelete(_ tag: CollectionRecord) {
      SettingsUI.confirm(
        from: self,
        title: String(localized: "Delete “\(tag.name)”?", comment: "Delete tag confirmation"),
        message: String(
          localized:
            "This removes the \(library.kind.tagSingular) from all items and saved views. The items themselves are kept."
        ),
        confirmTitle: String(localized: "Delete \(library.kind.tagTitle)"),
        destructive: true
      ) { [weak self] in
        var next = tag
        next.removed = true
        self?.library.saveGroup(next)
      }
    }

    private func presentEditor(_ draft: CollectionRecord, merge: Bool) {
      let editor = TagEditorController(library: library, draft: draft, merge: merge)
      SettingsUI.presentSheet(editor, from: self)
    }
  }

  private final class TagMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(title: String, action: @escaping () -> Void) {
      self.handler = action
      super.init(title: title, action: #selector(invoke), keyEquivalent: "")
      self.target = self
    }
    required init(coder: NSCoder) { fatalError("Programmatic menu item") }
    @objc private func invoke() { handler() }
  }

  private final class TagRowView: NSButton {
    private let onSelect: () -> Void
    private let contextMenuBuilder: () -> NSMenu?
    private var hovered = false
    private var tracking: NSTrackingArea?

    init(
      name: String,
      color: NSColor,
      retired: Bool,
      count: Int,
      countTitle: String,
      onSelect: @escaping () -> Void,
      contextMenuBuilder: @escaping () -> NSMenu?
    ) {
      self.onSelect = onSelect
      self.contextMenuBuilder = contextMenuBuilder
      super.init(frame: .zero)
      isBordered = false
      title = ""
      setAccessibilityLabel("\(name), \(count) \(countTitle)")
      target = self
      action = #selector(clicked)
      wantsLayer = true
      layer?.cornerRadius = HaruMetrics.surfaceRadius
      translatesAutoresizingMaskIntoConstraints = false

      let dot = NSView()
      dot.wantsLayer = true
      dot.layer?.cornerRadius = 4
      dot.layer?.backgroundColor = color.cgColor
      dot.translatesAutoresizingMaskIntoConstraints = false

      let nameField = NSTextField(labelWithString: name)
      nameField.font = HaruTypography.input
      nameField.textColor = HaruColors.textPrimary
      nameField.lineBreakMode = .byTruncatingTail
      nameField.translatesAutoresizingMaskIntoConstraints = false

      let countField = NSTextField(labelWithString: "\(count)")
      countField.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
      countField.textColor = HaruColors.textSecondary
      countField.translatesAutoresizingMaskIntoConstraints = false

      let stack = NSStackView()
      stack.orientation = .horizontal
      stack.alignment = .centerY
      stack.spacing = 10
      stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
      stack.translatesAutoresizingMaskIntoConstraints = false
      stack.addArrangedSubview(dot)
      stack.addArrangedSubview(nameField)
      if retired {
        let inactive = SettingsUI.label(
          String(localized: "Inactive"), font: HaruTypography.supporting,
          color: HaruColors.textSecondary, wrapping: false)
        stack.addArrangedSubview(inactive)
      }
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      stack.addArrangedSubview(spacer)
      stack.addArrangedSubview(countField)

      addSubview(stack)
      NSLayoutConstraint.activate([
        dot.widthAnchor.constraint(equalToConstant: 8),
        dot.heightAnchor.constraint(equalToConstant: 8),
        stack.topAnchor.constraint(equalTo: topAnchor),
        stack.leadingAnchor.constraint(equalTo: leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
      ])
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
        owner: self, userInfo: nil)
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovered = true; updateBg() }
    override func mouseExited(with event: NSEvent) { hovered = false; updateBg() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateBg() }

    private func updateBg() {
      effectiveAppearance.performAsCurrentDrawingAppearance {
        layer?.backgroundColor = (hovered ? HaruColors.surfaceHover : .clear).cgColor
      }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      contextMenuBuilder()
    }

    @objc private func clicked() { onSelect() }
  }

  @MainActor
  private final class TagEditorController<Record: Entity>: NSViewController, NSTextFieldDelegate {
    private let library: Library<Record>
    private var draft: CollectionRecord
    private let merge: Bool

    private let nameField = NSTextField()
    private let destinationPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var destinationIDs: [String?] = [nil]
    private var swatchButtons: [(String, NSButton)] = []
    private let exclusiveSwitch = NSSwitch()
    private let failureLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.destructive)
    private var saveButton: SettingsActionButton!

    init(library: Library<Record>, draft: CollectionRecord, merge: Bool) {
      self.library = library
      self.draft = draft
      self.merge = merge
      super.init(nibName: nil, bundle: nil)
      self.title = editorTitle
    }

    required init?(coder: NSCoder) { nil }

    private var editorTitle: String {
      if merge { return String(localized: "Merge “\(draft.name)”") }
      return (draft.revision == 0 ? "New " : "Edit ") + library.kind.tagSingular
    }

    override func loadView() {
      let root = SettingsSurfaceView(fill: HaruColors.surfaceBase)
      preferredContentSize = CGSize(width: 430, height: merge ? 240 : 380)
      root.frame = NSRect(origin: .zero, size: preferredContentSize)

      let stack = NSStackView()
      stack.orientation = .vertical
      stack.alignment = .leading
      stack.spacing = 16
      stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
      stack.translatesAutoresizingMaskIntoConstraints = false

      let heading = SettingsUI.label(
        editorTitle, font: HaruTypography.inlineTitle, color: HaruColors.textPrimary, wrapping: false)
      stack.addArrangedSubview(heading)

      configureDestinationPopup()
      let destLabel =
        merge ? String(localized: "Merge into") : String(localized: "Parent \(library.kind.tagSingular)")
      let destRow = SettingsRow(title: destLabel, control: destinationPopup)

      if merge {
        stack.addArrangedSubview(destRow)
        destRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true
        let note = SettingsUI.label(
          String(
            localized:
              "This replaces the label on all tasks and saved views. This cannot be undone."),
          font: HaruTypography.supporting,
          color: HaruColors.textSecondary
        )
        stack.addArrangedSubview(note)
        note.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true
      } else {
        nameField.stringValue = draft.name
        nameField.placeholderString = String(localized: "Name")
        nameField.delegate = self
        nameField.translatesAutoresizingMaskIntoConstraints = false
        stack.addArrangedSubview(nameField)
        nameField.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true

        let colorContainer = buildColorPalette()
        stack.addArrangedSubview(colorContainer)
        colorContainer.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true

        stack.addArrangedSubview(destRow)
        destRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true

        #if TASKS
          exclusiveSwitch.state = draft.exclusiveChildren == true ? .on : .off
          exclusiveSwitch.target = self
          exclusiveSwitch.action = #selector(exclusiveChanged)
          let groupRow = SettingsRow(
            title: String(localized: "Allow only one child label per task"),
            control: exclusiveSwitch
          )
          stack.addArrangedSubview(groupRow)
          groupRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true
        #endif
      }

      failureLabel.isHidden = true
      stack.addArrangedSubview(failureLabel)
      failureLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true

      let buttonRow = NSStackView()
      buttonRow.orientation = .horizontal
      buttonRow.spacing = 8
      buttonRow.translatesAutoresizingMaskIntoConstraints = false
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let cancel = SettingsUI.button(String(localized: "Cancel")) { [weak self] in
        guard let self else { return }
        SettingsUI.dismissSheet(from: self)
      }
      cancel.keyEquivalent = "\u{1b}"
      saveButton = SettingsUI.button(
        merge ? String(localized: "Merge") : String(localized: "Done"),
        style: merge ? .destructive : .primary
      ) { [weak self] in
        self?.save()
      }
      saveButton.keyEquivalent = "\r"
      buttonRow.addArrangedSubview(spacer)
      buttonRow.addArrangedSubview(cancel)
      buttonRow.addArrangedSubview(saveButton)
      stack.addArrangedSubview(buttonRow)
      buttonRow.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -48).isActive = true

      root.addSubview(stack)
      NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: root.topAnchor),
        stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor),
      ])

      view = root
      updateSaveEnabled()
    }

    private func buildColorPalette() -> NSView {
      let wrapper = NSStackView()
      wrapper.orientation = .vertical
      wrapper.alignment = .leading
      wrapper.spacing = 6
      wrapper.translatesAutoresizingMaskIntoConstraints = false

      let header = NSStackView()
      header.orientation = .horizontal
      header.alignment = .centerY
      let title = SettingsUI.label(
        String(localized: "Color"), font: HaruTypography.input, color: HaruColors.textPrimary,
        wrapping: false)
      let clearBtn = SettingsUI.button(String(localized: "Clear")) { [weak self] in
        self?.draft.color = nil
        self?.refreshSwatches()
      }
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      header.addArrangedSubview(title)
      header.addArrangedSubview(spacer)
      header.addArrangedSubview(clearBtn)
      wrapper.addArrangedSubview(header)
      header.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true

      let rows = NSStackView()
      rows.orientation = .vertical
      rows.alignment = .leading
      rows.spacing = 6
      let all = HaruPaletteColor.allCases
      let perRow = 8
      for start in stride(from: 0, to: all.count, by: perRow) {
        let row = NSStackView()
        row.orientation = .horizontal
        row.spacing = 8
        for color in all[start..<min(start + perRow, all.count)] {
          let btn = SettingsActionButton(title: "") { [weak self] in
            self?.draft.color = color.rawValue
            self?.refreshSwatches()
          }
          btn.isBordered = false
          btn.wantsLayer = true
          btn.layer?.cornerRadius = 10
          btn.layer?.backgroundColor = color.nativeColor.cgColor
          btn.setAccessibilityLabel(color.localizedName)
          NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 20),
            btn.heightAnchor.constraint(equalToConstant: 20),
          ])
          swatchButtons.append((color.rawValue, btn))
          row.addArrangedSubview(btn)
        }
        rows.addArrangedSubview(row)
      }
      wrapper.addArrangedSubview(rows)
      refreshSwatches()
      return wrapper
    }

    private func refreshSwatches() {
      for (id, button) in swatchButtons {
        let selected = draft.color == id
        button.layer?.borderWidth = selected ? 2 : 0
        button.layer?.borderColor = selected ? HaruColors.textPrimary.cgColor : nil
      }
    }

    private func configureDestinationPopup() {
      destinationPopup.removeAllItems()
      let excluded = library.catalog.descendants(of: draft.id, kind: .tag).union([draft.id])
      destinationIDs = [nil]
      destinationPopup.addItem(
        withTitle: merge ? String(localized: "Choose label") : String(localized: "None"))
      for group in library.catalog.groups(.tag) where !excluded.contains(group.id) {
        destinationIDs.append(group.id)
        destinationPopup.addItem(withTitle: library.catalog.label(group.id))
      }
      let current = merge ? draft.mergedInto : draft.parentID
      if let index = destinationIDs.firstIndex(of: current) {
        destinationPopup.selectItem(at: index)
      }
      destinationPopup.target = self
      destinationPopup.action = #selector(destinationChanged)
    }

    @objc private func destinationChanged() {
      let idx = destinationPopup.indexOfSelectedItem
      guard destinationIDs.indices.contains(idx) else { return }
      if merge {
        draft.mergedInto = destinationIDs[idx]
      } else {
        draft.parentID = destinationIDs[idx]
      }
      updateSaveEnabled()
    }

    @objc private func exclusiveChanged() {
      draft.exclusiveChildren = exclusiveSwitch.state == .on
    }

    func controlTextDidChange(_ obj: Notification) {
      draft.name = nameField.stringValue
      updateSaveEnabled()
    }

    private func updateSaveEnabled() {
      saveButton.isEnabled =
        merge
        ? draft.mergedInto != nil
        : !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
      var next = draft
      next.name = next.name.trimmingCharacters(in: .whitespacesAndNewlines)
      if !merge, next.revision == 0, library.catalog.label(named: next.name) != nil {
        failureLabel.stringValue = String(localized: "That name is already in use.")
        failureLabel.isHidden = false
        return
      }
      if library.saveGroup(next) {
        SettingsUI.dismissSheet(from: self)
      } else {
        failureLabel.stringValue = library.error ?? String(localized: "Couldn’t save changes.")
        failureLabel.isHidden = false
      }
    }
  }
#else
  @MainActor
  final class TagSettingsView<Record: Entity>: UIStackView {
    private let library: Library<Record>
    private let searchField = UITextField()
    private let errorLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.destructive)
    private let rowsStack = UIStackView()
    private let countLabel = SettingsUI.label(
      "", font: HaruTypography.input, color: HaruColors.textSecondary, wrapping: false)
    private var cancellable: AnyCancellable?

    init(library: Library<Record>) {
      self.library = library
      super.init(frame: .zero)
      axis = .vertical
      alignment = .fill
      spacing = 10
      translatesAutoresizingMaskIntoConstraints = false

      let headerRow = UIStackView()
      headerRow.axis = .horizontal
      headerRow.alignment = .center
      headerRow.spacing = 8

      let subtitle = SettingsUI.label(
        library.kind == .tasks
          ? String(localized: "Organize tasks across your lists.")
          : String(localized: "Group related items with tags."),
        font: HaruTypography.input,
        color: HaruColors.textSecondary
      )
      let newButton = SettingsUI.button(
        String(localized: "New \(library.kind.tagSingular)"),
        systemImage: "plus",
        style: .primary,
        tint: library.kind.stamp
      ) { [weak self] in
        self?.presentEditor(CollectionRecord(kind: .tag, name: ""), merge: false)
      }
      newButton.setContentHuggingPriority(.required, for: .horizontal)

      headerRow.addArrangedSubview(subtitle)
      headerRow.addArrangedSubview(newButton)
      addArrangedSubview(headerRow)

      searchField.placeholder = String(localized: "Search \(library.kind.tagPlural)…")
      searchField.borderStyle = .roundedRect
      searchField.clearButtonMode = .whileEditing
      searchField.addTarget(self, action: #selector(searchChanged), for: .editingChanged)
      addArrangedSubview(searchField)

      errorLabel.isHidden = true
      addArrangedSubview(errorLabel)

      let columnHeader = UIStackView()
      columnHeader.axis = .horizontal
      let nameHeader = SettingsUI.label(
        String(localized: "Name"), font: HaruTypography.sectionCaption,
        color: HaruColors.textSecondary, wrapping: false)
      let countHeader = SettingsUI.label(
        countTitle, font: HaruTypography.sectionCaption,
        color: HaruColors.textSecondary, wrapping: false)
      countHeader.textAlignment = .right
      columnHeader.addArrangedSubview(nameHeader)
      columnHeader.addArrangedSubview(countHeader)
      addArrangedSubview(columnHeader)
      addArrangedSubview(SettingsDivider())

      rowsStack.axis = .vertical
      rowsStack.alignment = .fill
      rowsStack.spacing = 4
      addArrangedSubview(rowsStack)

      addArrangedSubview(SettingsDivider())
      addArrangedSubview(countLabel)

      cancellable = library.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
        self?.reload()
      }
      reload()
    }

    required init(coder: NSCoder) { fatalError("Programmatic tag settings") }

    private var countTitle: String {
      switch library.kind {
      case .tasks: String(localized: "Tasks")
      case .notes: String(localized: "Notes")
      case .journal: String(localized: "Entries")
      }
    }

    private var filteredTags: [CollectionRecord] {
      let query = (searchField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      return library.catalog.groups(.tag, includeArchived: library.kind == .tasks).filter {
        query.isEmpty || library.catalog.label($0.id).localizedCaseInsensitiveContains(query)
      }
    }

    @objc private func searchChanged() {
      reload()
    }

    private func reload() {
      let displayed = filteredTags
      errorLabel.text = library.error
      errorLabel.isHidden = library.error == nil

      for view in rowsStack.arrangedSubviews {
        rowsStack.removeArrangedSubview(view)
        view.removeFromSuperview()
      }

      if displayed.isEmpty {
        rowsStack.addArrangedSubview(
          SettingsUI.label(
            (searchField.text ?? "").isEmpty
              ? String(localized: "No \(library.kind.tagPlural) to show")
              : String(localized: "No matching \(library.kind.tagPlural)"),
            font: HaruTypography.input,
            color: HaruColors.textSecondary
          ))
      } else {
        for tag in displayed {
          rowsStack.addArrangedSubview(makeRow(tag))
        }
      }

      let noun = displayed.count == 1 ? library.kind.tagSingular : library.kind.tagPlural
      countLabel.text = "\(displayed.count) \(noun)"
    }

    private func makeRow(_ tag: CollectionRecord) -> UIView {
      let count = library.tagUsageCount(for: tag.id)
      let row = UIStackView()
      row.axis = .horizontal
      row.alignment = .center
      row.spacing = 10
      row.layoutMargins = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
      row.isLayoutMarginsRelativeArrangement = true

      let dot = UIView()
      dot.backgroundColor =
        resolvedTagNativeColor(tag.color) ?? HaruColors.secondaryTone(opacity: 0.35)
      dot.layer.cornerRadius = 4
      dot.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        dot.widthAnchor.constraint(equalToConstant: 8),
        dot.heightAnchor.constraint(equalToConstant: 8),
      ])

      let nameBtn = UIButton(
        configuration: .plain(),
        primaryAction: UIAction(title: library.catalog.label(tag.id)) { [weak self] _ in
          self?.presentEditor(tag, merge: false)
        })
      nameBtn.contentHorizontalAlignment = .leading
      nameBtn.tintColor = HaruColors.textPrimary

      let countLabel = UILabel()
      countLabel.text = "\(count)"
      countLabel.font = .monospacedDigitSystemFont(
        ofSize: UIFont.preferredFont(forTextStyle: .callout).pointSize, weight: .regular)
      countLabel.textColor = HaruColors.textSecondary
      countLabel.setContentHuggingPriority(.required, for: .horizontal)

      var menuActions: [UIAction] = [
        UIAction(title: String(localized: "Edit…"), image: UIImage(systemName: "pencil")) {
          [weak self] _ in
          self?.presentEditor(tag, merge: false)
        }
      ]
      #if TASKS
        if !library.catalog.records.contains(where: { $0.parentID == tag.id && $0.removed != true }),
          library.catalog.groups(.tag).contains(where: { $0.id != tag.id })
        {
          menuActions.append(
            UIAction(
              title: String(localized: "Merge into…"),
              image: UIImage(systemName: "arrow.triangle.merge")
            ) { [weak self] _ in
              self?.presentEditor(tag, merge: true)
            })
        }
        if tag.retired == true {
          menuActions.append(
            UIAction(
              title: String(localized: "Restore label"),
              image: UIImage(systemName: "arrow.uturn.backward")
            ) { [weak self] _ in
              var next = tag
              next.retired = nil
              self?.library.saveGroup(next)
            })
        }
      #endif
      menuActions.append(
        UIAction(
          title: String(localized: "Delete…"), image: UIImage(systemName: "trash"),
          attributes: .destructive
        ) { [weak self] _ in
          self?.confirmDelete(tag)
        })

      let moreBtn = UIButton(configuration: .plain())
      var moreConfig = UIButton.Configuration.plain()
      moreConfig.image = UIImage(systemName: "ellipsis.circle")
      moreConfig.baseForegroundColor = HaruColors.textSecondary
      moreBtn.configuration = moreConfig
      moreBtn.menu = UIMenu(children: menuActions)
      moreBtn.showsMenuAsPrimaryAction = true
      moreBtn.setContentHuggingPriority(.required, for: .horizontal)

      row.addArrangedSubview(dot)
      row.addArrangedSubview(nameBtn)
      if tag.retired == true {
        let inactive = SettingsUI.label(
          String(localized: "Inactive"), font: HaruTypography.supporting,
          color: HaruColors.textSecondary, wrapping: false)
        inactive.setContentHuggingPriority(.required, for: .horizontal)
        row.addArrangedSubview(inactive)
      }
      row.addArrangedSubview(countLabel)
      row.addArrangedSubview(moreBtn)
      return row
    }

    private func confirmDelete(_ tag: CollectionRecord) {
      SettingsUI.confirm(
        from: self,
        title: String(localized: "Delete “\(tag.name)”?", comment: "Delete tag confirmation"),
        message: String(
          localized:
            "This removes the \(library.kind.tagSingular) from all items and saved views. The items themselves are kept."
        ),
        confirmTitle: String(localized: "Delete \(library.kind.tagTitle)"),
        destructive: true
      ) { [weak self] in
        var next = tag
        next.removed = true
        self?.library.saveGroup(next)
      }
    }

    private func presentEditor(_ draft: CollectionRecord, merge: Bool) {
      let editor = TagEditorController(library: library, draft: draft, merge: merge)
      SettingsUI.presentSheet(editor, from: self)
    }
  }

  @MainActor
  private final class TagEditorController<Record: Entity>: UIViewController {
    private let library: Library<Record>
    private var draft: CollectionRecord
    private let merge: Bool

    private let nameField = UITextField()
    private let destinationButton = UIButton(configuration: .tinted())
    private var swatchButtons: [(String, UIButton)] = []
    private let exclusiveSwitch = UISwitch()
    private let failureLabel = SettingsUI.label(
      "", font: HaruTypography.supporting, color: HaruColors.destructive)

    init(library: Library<Record>, draft: CollectionRecord, merge: Bool) {
      self.library = library
      self.draft = draft
      self.merge = merge
      super.init(nibName: nil, bundle: nil)
      self.title =
        merge
        ? String(localized: "Merge “\(draft.name)”")
        : (draft.revision == 0 ? "New " : "Edit ") + library.kind.tagSingular
    }

    required init?(coder: NSCoder) { fatalError("Programmatic tag editor") }

    override func viewDidLoad() {
      super.viewDidLoad()
      view.backgroundColor = HaruColors.surfaceBase
      navigationItem.leftBarButtonItem = UIBarButtonItem(
        systemItem: .cancel,
        primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) }
      )
      navigationItem.rightBarButtonItem = UIBarButtonItem(
        title: merge ? String(localized: "Merge") : String(localized: "Done"),
        primaryAction: UIAction { [weak self] _ in self?.save() }
      )

      let scroll = UIScrollView()
      scroll.translatesAutoresizingMaskIntoConstraints = false
      view.addSubview(scroll)

      let stack = UIStackView()
      stack.axis = .vertical
      stack.alignment = .fill
      stack.spacing = 18
      stack.translatesAutoresizingMaskIntoConstraints = false
      scroll.addSubview(stack)

      destinationButton.showsMenuAsPrimaryAction = true
      rebuildDestinationMenu()
      let destLabel =
        merge
        ? String(localized: "Merge into") : String(localized: "Parent \(library.kind.tagSingular)")

      if merge {
        stack.addArrangedSubview(SettingsRow(title: destLabel, control: destinationButton))
        stack.addArrangedSubview(
          SettingsUI.label(
            String(
              localized:
                "This replaces the label on all tasks and saved views. This cannot be undone."),
            font: HaruTypography.supporting,
            color: HaruColors.textSecondary
          ))
      } else {
        nameField.text = draft.name
        nameField.placeholder = String(localized: "Name")
        nameField.borderStyle = .roundedRect
        nameField.addTarget(self, action: #selector(nameChanged), for: .editingChanged)
        stack.addArrangedSubview(nameField)
        stack.addArrangedSubview(buildColorPalette())
        stack.addArrangedSubview(SettingsRow(title: destLabel, control: destinationButton))
        #if TASKS
          exclusiveSwitch.isOn = draft.exclusiveChildren == true
          exclusiveSwitch.addAction(
            UIAction { [weak self] _ in
              self?.draft.exclusiveChildren = self?.exclusiveSwitch.isOn == true
            }, for: .valueChanged)
          stack.addArrangedSubview(
            SettingsRow(
              title: String(localized: "Allow only one child label per task"),
              control: exclusiveSwitch
            ))
        #endif
      }

      failureLabel.isHidden = true
      stack.addArrangedSubview(failureLabel)

      NSLayoutConstraint.activate([
        scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
        scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
        scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
        stack.leadingAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
        stack.trailingAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
        stack.bottomAnchor.constraint(
          equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -24),
        stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40),
      ])

      updateSaveEnabled()
    }

    private func buildColorPalette() -> UIView {
      let wrapper = UIStackView()
      wrapper.axis = .vertical
      wrapper.spacing = 8

      let clearBtn = SettingsUI.button(String(localized: "Clear")) { [weak self] in
        self?.draft.color = nil
        self?.refreshSwatches()
      }
      wrapper.addArrangedSubview(SettingsRow(title: String(localized: "Color"), control: clearBtn))

      let all = HaruPaletteColor.allCases
      let perRow = 8
      for start in stride(from: 0, to: all.count, by: perRow) {
        let row = UIStackView()
        row.axis = .horizontal
        row.distribution = .equalSpacing
        for color in all[start..<min(start + perRow, all.count)] {
          let btn = UIButton(
            type: .custom,
            primaryAction: UIAction { [weak self] _ in
              self?.draft.color = color.rawValue
              self?.refreshSwatches()
            })
          btn.backgroundColor = color.nativeColor
          btn.layer.cornerRadius = 14
          btn.accessibilityLabel = color.localizedName
          btn.translatesAutoresizingMaskIntoConstraints = false
          NSLayoutConstraint.activate([
            btn.widthAnchor.constraint(equalToConstant: 28),
            btn.heightAnchor.constraint(equalToConstant: 28),
          ])
          swatchButtons.append((color.rawValue, btn))
          row.addArrangedSubview(btn)
        }
        wrapper.addArrangedSubview(row)
      }
      refreshSwatches()
      return wrapper
    }

    private func refreshSwatches() {
      for (id, button) in swatchButtons {
        let selected = draft.color == id
        button.layer.borderWidth = selected ? 2.5 : 0
        button.layer.borderColor = selected ? HaruColors.textPrimary.cgColor : nil
      }
    }

    private func rebuildDestinationMenu() {
      let excluded = library.catalog.descendants(of: draft.id, kind: .tag).union([draft.id])
      let current = merge ? draft.mergedInto : draft.parentID
      let noneTitle = merge ? String(localized: "Choose label") : String(localized: "None")
      var actions: [UIAction] = [
        UIAction(title: noneTitle, state: current == nil ? .on : .off) { [weak self] _ in
          if self?.merge == true { self?.draft.mergedInto = nil } else { self?.draft.parentID = nil }
          self?.rebuildDestinationMenu()
          self?.updateSaveEnabled()
        }
      ]
      for group in library.catalog.groups(.tag) where !excluded.contains(group.id) {
        let title = library.catalog.label(group.id)
        actions.append(
          UIAction(title: title, state: current == group.id ? .on : .off) { [weak self] _ in
            if self?.merge == true {
              self?.draft.mergedInto = group.id
            } else {
              self?.draft.parentID = group.id
            }
            self?.rebuildDestinationMenu()
            self?.updateSaveEnabled()
          })
      }
      destinationButton.menu = UIMenu(children: actions)
      var config = destinationButton.configuration ?? .tinted()
      config.title = current.map { library.catalog.label($0) } ?? noneTitle
      destinationButton.configuration = config
    }

    @objc private func nameChanged() {
      draft.name = nameField.text ?? ""
      updateSaveEnabled()
    }

    private func updateSaveEnabled() {
      navigationItem.rightBarButtonItem?.isEnabled =
        merge
        ? draft.mergedInto != nil
        : !draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func save() {
      var next = draft
      next.name = next.name.trimmingCharacters(in: .whitespacesAndNewlines)
      if !merge, next.revision == 0, library.catalog.label(named: next.name) != nil {
        failureLabel.text = String(localized: "That name is already in use.")
        failureLabel.isHidden = false
        return
      }
      if library.saveGroup(next) {
        dismiss(animated: true)
      } else {
        failureLabel.text = library.error ?? String(localized: "Couldn’t save changes.")
        failureLabel.isHidden = false
      }
    }
  }
#endif
