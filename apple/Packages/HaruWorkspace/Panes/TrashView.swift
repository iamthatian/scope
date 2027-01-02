import Combine
import Foundation
#if os(macOS)
  import AppKit
#else
  import UIKit
#endif

private enum TrashEntry<Record: Entity>: Identifiable {
  case container(CollectionRecord, itemCount: Int)
  case item(Record)

  var id: String {
    switch self {
    case .container(let record, _): "c:" + record.id
    case .item(let row): "i:" + row.id.uuidString
    }
  }

  var deletedAt: Date {
    switch self {
    case .container(let record, _): record.deletedAt ?? .distantPast
    case .item(let row): row.deletedAt ?? row.modified
    }
  }

  var title: String {
    switch self {
    case .container(let record, _): record.name
    case .item(let row): row.name
    }
  }
}

#if os(macOS)

  private final class TrashFlippedView: NSView {
    override var isFlipped: Bool { true }
  }

  private final class TrashActionButton: NSButton {
    var onClick: () -> Void
    init(_ title: String, onClick: @escaping () -> Void) {
      self.onClick = onClick
      super.init(frame: .zero)
      self.title = title
      target = self
      action = #selector(pressed)
    }
    required init?(coder: NSCoder) { fatalError("Programmatic TrashActionButton") }
    @objc private func pressed() { onClick() }
  }

  private final class TrashRowView: NSView {
    var isSelected = false { didSet { updateVisuals() } }
    var tint: NSColor = HaruColors.accent
    var onToggleSelect: (() -> Void)?
    var onActivate: ((NSEvent.ModifierFlags) -> Void)?
    var onRestore: (() -> Void)?
    var onDelete: (() -> Void)?
    var hasSelectionMode = false { didSet { updateVisuals() } }

    private let checkButton = NSButton()
    private let restoreButton = NSButton()
    private let timeLabel = NSTextField(labelWithString: "")
    private var tracking: NSTrackingArea?
    private var hovering = false

    override var isFlipped: Bool { true }

    init(
      title: String,
      subtitle: String?,
      isContainer: Bool,
      location: String?,
      timeText: String?,
      selected: Bool,
      selectionMode: Bool,
      tint: NSColor
    ) {
      self.isSelected = selected
      self.hasSelectionMode = selectionMode
      self.tint = tint
      super.init(frame: .zero)

      let row = NSStackView()
      row.orientation = .horizontal
      row.alignment = .centerY
      row.spacing = 8
      row.translatesAutoresizingMaskIntoConstraints = false
      addSubview(row)
      NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
        row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -22),
        row.topAnchor.constraint(equalTo: topAnchor, constant: 5),
        row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -5),
        heightAnchor.constraint(greaterThanOrEqualToConstant: 34),
      ])

      checkButton.isBordered = false
      checkButton.target = self
      checkButton.action = #selector(toggleCheck)
      checkButton.widthAnchor.constraint(equalToConstant: 24).isActive = true
      checkButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
      row.addArrangedSubview(checkButton)

      if isContainer {
        let folder = NSImageView()
        folder.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)
        folder.contentTintColor = HaruColors.textSecondary
        folder.widthAnchor.constraint(equalToConstant: 18).isActive = true
        row.addArrangedSubview(folder)
      }

      let nameLbl = NSTextField(labelWithString: title)
      nameLbl.font = .systemFont(ofSize: 14, weight: isContainer ? .medium : .regular)
      nameLbl.textColor = HaruColors.textPrimary
      nameLbl.lineBreakMode = .byTruncatingTail
      nameLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      row.addArrangedSubview(nameLbl)

      if let subtitle {
        let subLbl = NSTextField(labelWithString: subtitle)
        subLbl.font = .systemFont(ofSize: 12)
        subLbl.textColor = HaruColors.textSecondary
        subLbl.lineBreakMode = .byTruncatingTail
        row.addArrangedSubview(subLbl)
      }

      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      row.addArrangedSubview(spacer)

      if let location {
        let pill = NSStackView()
        pill.orientation = .horizontal
        pill.spacing = 4
        pill.edgeInsets = NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 7)
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 9
        pill.layer?.backgroundColor = HaruColors.primaryTone(opacity: 0.035).cgColor
        pill.layer?.borderWidth = 0.75
        pill.layer?.borderColor = HaruColors.primaryTone(opacity: 0.09).cgColor
        let locIcon = NSImageView()
        locIcon.image = NSImage(systemSymbolName: "folder", accessibilityDescription: nil)?
          .withSymbolConfiguration(.init(pointSize: 10, weight: .regular))
        locIcon.contentTintColor = HaruColors.textSecondary
        let locLbl = NSTextField(labelWithString: location)
        locLbl.font = .systemFont(ofSize: 11.5, weight: .medium)
        locLbl.textColor = HaruColors.textSecondary
        locLbl.lineBreakMode = .byTruncatingTail
        locLbl.maximumNumberOfLines = 1
        pill.addArrangedSubview(locIcon)
        pill.addArrangedSubview(locLbl)
        pill.widthAnchor.constraint(lessThanOrEqualToConstant: 148).isActive = true
        row.addArrangedSubview(pill)
      }

      restoreButton.title = String(localized: "Restore")
      restoreButton.bezelStyle = .rounded
      restoreButton.controlSize = .small
      restoreButton.target = self
      restoreButton.action = #selector(restoreClicked)
      row.addArrangedSubview(restoreButton)

      timeLabel.stringValue = timeText ?? ""
      timeLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
      timeLabel.textColor = HaruColors.textTertiary
      timeLabel.alignment = .right
      timeLabel.setContentHuggingPriority(.required, for: .horizontal)
      row.addArrangedSubview(timeLabel)

      updateVisuals()
    }

    required init?(coder: NSCoder) { fatalError("Programmatic TrashRowView") }

    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(
        rect: .zero,
        options: [.inVisibleRect, .mouseEnteredAndExited, .activeInKeyWindow],
        owner: self,
        userInfo: nil
      )
      addTrackingArea(area)
      tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
      hovering = true
      updateVisuals()
    }

    override func mouseExited(with event: NSEvent) {
      hovering = false
      updateVisuals()
    }

    override func mouseUp(with event: NSEvent) {
      let point = convert(event.locationInWindow, from: nil)
      guard bounds.contains(point) else { return }
      onActivate?(event.modifierFlags)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
      let menu = NSMenu()
      let restoreItem = NSMenuItem(title: String(localized: "Restore"), action: #selector(restoreClicked), keyEquivalent: "")
      restoreItem.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: nil)
      restoreItem.target = self
      menu.addItem(restoreItem)
      menu.addItem(.separator())
      let deleteItem = NSMenuItem(title: String(localized: "Delete Permanently…"), action: #selector(deleteClicked), keyEquivalent: "")
      deleteItem.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
      deleteItem.target = self
      menu.addItem(deleteItem)
      return menu
    }

    override func draw(_ dirtyRect: NSRect) {
      if isSelected || hovering {
        let rect = bounds.insetBy(dx: 14, dy: 0)
        let color = isSelected ? tint.withAlphaComponent(0.10) : HaruColors.primaryTone(opacity: 0.03)
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: 7, yRadius: 7).fill()
      }
    }

    override func viewDidChangeEffectiveAppearance() {
      super.viewDidChangeEffectiveAppearance()
      needsDisplay = true
    }

    private func updateVisuals() {
      let showCheck = isSelected || hovering
      checkButton.isHidden = !showCheck && !hasSelectionMode
      checkButton.alphaValue = showCheck ? 1 : 0
      checkButton.image = NSImage(
        systemSymbolName: isSelected ? "checkmark.square.fill" : "square",
        accessibilityDescription: nil
      )
      checkButton.contentTintColor = isSelected ? tint : HaruColors.secondaryTone(opacity: 0.6)

      let showRestore = hovering || isSelected
      restoreButton.isHidden = !showRestore
      timeLabel.isHidden = showRestore || timeLabel.stringValue.isEmpty
      needsDisplay = true
    }

    @objc private func toggleCheck() { onToggleSelect?() }
    @objc private func restoreClicked() { onRestore?() }
    @objc private func deleteClicked() { onDelete?() }
  }

  /// Shared native AppKit Trash recovery view used across Tasks, Notes, and Journal.
  final class HaruTrashView<Record: Entity>: NSView, NSTextFieldDelegate {
    private let library: Library<Record>
    private let contentInset: CGFloat
    private let onInspectItem: ((Record) -> Void)?

    private var searchQuery = ""
    private var selectedEntryIDs = Set<String>()
    private var subscription: AnyCancellable?

    private let headerStack = NSStackView()
    private let countLabel = NSTextField(labelWithString: "")
    private let emptyTrashButton = NSButton()
    private let searchField = NSTextField()
    private let clearSearchButton = NSButton()
    private let scrollView = NSScrollView()
    private let listStack = NSStackView()
    private let emptyStateStack = NSStackView()
    private let emptyTitleLabel = NSTextField(labelWithString: "")
    private let emptySubtitleLabel = NSTextField(wrappingLabelWithString: "")
    private let emptyClearButton = NSButton()
    private lazy var selectionBar = FloatingSelectionBarView(tint: library.kind.tint) { [weak self] in
      self?.selectedEntryIDs.removeAll()
      self?.refresh()
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(library: Library<Record>, contentInset: CGFloat = 0, onInspectItem: ((Record) -> Void)? = nil) {
      self.library = library
      self.contentInset = contentInset
      self.onInspectItem = onInspectItem
      super.init(frame: .zero)
      setupViews()
      subscription = library.objectWillChange
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh() }
      refresh()
    }

    convenience init(w: Library<Record>, contentInset: CGFloat = 0, onInspectItem: ((Record) -> Void)? = nil) {
      self.init(library: w, contentInset: contentInset, onInspectItem: onInspectItem)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic HaruTrashView") }

    private var calendar: Calendar { Calendar.current }

    private var allEntries: [TrashEntry<Record>] {
      var list: [TrashEntry<Record>] = library.trashedContainers.map { container in
        .container(container, itemCount: library.trashedItemCount(in: container))
      }
      list.append(contentsOf: library.standaloneTrashedItems.map { .item($0) })
      return list.sorted { $0.deletedAt > $1.deletedAt }
    }

    private func filterEntries(_ entries: [TrashEntry<Record>]) -> [TrashEntry<Record>] {
      let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty else { return entries }
      return entries.filter { entry in
        switch entry {
        case .container(let record, _):
          return record.name.localizedCaseInsensitiveContains(trimmed)
        case .item(let row):
          if row.name.localizedCaseInsensitiveContains(trimmed)
            || row.body.localizedCaseInsensitiveContains(trimmed)
          {
            return true
          }
          if let loc = library.originalLocationName(for: row),
            loc.localizedCaseInsensitiveContains(trimmed)
          {
            return true
          }
          return false
        }
      }
    }

    private func groupedDays(_ entries: [TrashEntry<Record>]) -> [(day: Date, title: String, entries: [TrashEntry<Record>])] {
      let cal = calendar
      let grouped = Dictionary(grouping: entries) { cal.startOfDay(for: $0.deletedAt) }
      return grouped.keys.sorted(by: >).map { day in
        (day, dayTitle(for: day), grouped[day] ?? [])
      }
    }

    private var itemNounSingular: String { library.kind.singular }
    private var itemNounPlural: String {
      library.kind == .journal ? "entries" : "\(library.kind.singular)s"
    }

    private var rootRecoveryLabel: String {
      switch library.kind {
      case .tasks: String(localized: "Inbox")
      case .notes: String(localized: "All Notes")
      case .journal: String(localized: "All Journals")
      }
    }

    private func dayTitle(for day: Date) -> String {
      if calendar.isDateInToday(day) { return String(localized: "Today") }
      if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
      let sameYear = calendar.component(.year, from: day) == calendar.component(.year, from: Date())
      if sameYear {
        return day.formatted(.dateTime.month(.abbreviated).day())
      }
      return day.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private func containerSubtitle(_ record: CollectionRecord, count: Int) -> String {
      let noun = count == 1 ? itemNounSingular : itemNounPlural
      if record.kind == .habit { return String(localized: "Habit") }
      return "\(record.kind.label) · \(count) \(noun)"
    }

    private func setupViews() {
      headerStack.orientation = .vertical
      headerStack.alignment = .leading
      headerStack.spacing = 8
      headerStack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(headerStack)

      let topRow = NSStackView()
      topRow.orientation = .horizontal
      topRow.alignment = .centerY
      countLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
      countLabel.textColor = HaruColors.textSecondary
      let spacer = NSView()
      spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
      emptyTrashButton.title = String(localized: "Empty Trash…")
      emptyTrashButton.bezelStyle = .rounded
      emptyTrashButton.controlSize = .small
      emptyTrashButton.target = self
      emptyTrashButton.action = #selector(confirmEmptyTrash)
      topRow.addArrangedSubview(countLabel)
      topRow.addArrangedSubview(spacer)
      topRow.addArrangedSubview(emptyTrashButton)
      headerStack.addArrangedSubview(topRow)
      topRow.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true

      let hint = NSTextField(labelWithString: String(localized: "Deleted items can be restored to their original location."))
      hint.font = .systemFont(ofSize: 13)
      hint.textColor = HaruColors.textSecondary
      headerStack.addArrangedSubview(hint)

      let searchContainer = NSView()
      searchContainer.wantsLayer = true
      searchContainer.layer?.cornerRadius = 8
      searchContainer.layer?.backgroundColor = HaruColors.primaryTone(opacity: 0.04).cgColor
      searchContainer.layer?.borderWidth = 0.75
      searchContainer.layer?.borderColor = HaruColors.primaryTone(opacity: 0.07).cgColor
      let searchRow = NSStackView()
      searchRow.orientation = .horizontal
      searchRow.alignment = .centerY
      searchRow.spacing = 8
      searchRow.translatesAutoresizingMaskIntoConstraints = false
      searchContainer.addSubview(searchRow)
      NSLayoutConstraint.activate([
        searchRow.leadingAnchor.constraint(equalTo: searchContainer.leadingAnchor, constant: 10),
        searchRow.trailingAnchor.constraint(equalTo: searchContainer.trailingAnchor, constant: -10),
        searchRow.topAnchor.constraint(equalTo: searchContainer.topAnchor, constant: 6),
        searchRow.bottomAnchor.constraint(equalTo: searchContainer.bottomAnchor, constant: -6),
      ])
      let mag = NSImageView()
      mag.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
      mag.contentTintColor = HaruColors.textSecondary
      searchField.placeholderString = String(localized: "Search Trash")
      searchField.isBordered = false
      searchField.drawsBackground = false
      searchField.focusRingType = .none
      searchField.font = .systemFont(ofSize: 13.5)
      searchField.delegate = self
      clearSearchButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: "Clear search"))
      clearSearchButton.isBordered = false
      clearSearchButton.contentTintColor = HaruColors.textSecondary
      clearSearchButton.isHidden = true
      clearSearchButton.target = self
      clearSearchButton.action = #selector(clearSearch)
      searchRow.addArrangedSubview(mag)
      searchRow.addArrangedSubview(searchField)
      searchRow.addArrangedSubview(clearSearchButton)
      headerStack.addArrangedSubview(searchContainer)
      searchContainer.widthAnchor.constraint(equalTo: headerStack.widthAnchor).isActive = true

      scrollView.drawsBackground = false
      scrollView.hasVerticalScroller = true
      scrollView.autohidesScrollers = true
      scrollView.translatesAutoresizingMaskIntoConstraints = false
      let doc = TrashFlippedView()
      doc.translatesAutoresizingMaskIntoConstraints = false
      listStack.orientation = .vertical
      listStack.alignment = .leading
      listStack.spacing = 0
      listStack.translatesAutoresizingMaskIntoConstraints = false
      doc.addSubview(listStack)
      NSLayoutConstraint.activate([
        listStack.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
        listStack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -contentInset),
        listStack.topAnchor.constraint(equalTo: doc.topAnchor),
        listStack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -80),
      ])
      scrollView.documentView = doc
      addSubview(scrollView)

      emptyStateStack.orientation = .vertical
      emptyStateStack.alignment = .centerX
      emptyStateStack.spacing = 6
      emptyStateStack.translatesAutoresizingMaskIntoConstraints = false
      emptyTitleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
      emptyTitleLabel.textColor = HaruColors.textPrimary
      emptySubtitleLabel.font = .systemFont(ofSize: 13)
      emptySubtitleLabel.textColor = HaruColors.textSecondary
      emptySubtitleLabel.alignment = .center
      emptyClearButton.title = String(localized: "Clear search")
      emptyClearButton.isBordered = false
      emptyClearButton.contentTintColor = library.kind.tint
      emptyClearButton.target = self
      emptyClearButton.action = #selector(clearSearch)
      emptyStateStack.addArrangedSubview(emptyTitleLabel)
      emptyStateStack.addArrangedSubview(emptySubtitleLabel)
      emptyStateStack.addArrangedSubview(emptyClearButton)
      addSubview(emptyStateStack)

      selectionBar.translatesAutoresizingMaskIntoConstraints = false
      selectionBar.isHidden = true
      addSubview(selectionBar)

      NSLayoutConstraint.activate([
        headerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 24),
        headerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(24 + contentInset)),
        headerStack.topAnchor.constraint(equalTo: topAnchor, constant: 16),

        scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
        scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
        scrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 12),
        scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        doc.widthAnchor.constraint(equalTo: scrollView.contentView.widthAnchor),

        emptyStateStack.centerXAnchor.constraint(equalTo: centerXAnchor, constant: -contentInset / 2),
        emptyStateStack.centerYAnchor.constraint(equalTo: centerYAnchor),
        emptyStateStack.widthAnchor.constraint(lessThanOrEqualToConstant: 360),

        selectionBar.centerXAnchor.constraint(equalTo: centerXAnchor),
        selectionBar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -18),
        selectionBar.heightAnchor.constraint(equalToConstant: 42),
      ])
    }

    override func cancelOperation(_ sender: Any?) {
      if !selectedEntryIDs.isEmpty {
        selectedEntryIDs.removeAll()
        refresh()
      }
    }

    func controlTextDidChange(_ obj: Notification) {
      searchQuery = searchField.stringValue
      clearSearchButton.isHidden = searchQuery.isEmpty
      refresh()
    }

    @objc private func clearSearch() {
      searchQuery = ""
      searchField.stringValue = ""
      clearSearchButton.isHidden = true
      refresh()
    }

    private func toggleSelection(_ entry: TrashEntry<Record>) {
      if !selectedEntryIDs.insert(entry.id).inserted {
        selectedEntryIDs.remove(entry.id)
      }
      refresh()
    }

    private func requestRestore(_ entries: [TrashEntry<Record>]) {
      var containers: [CollectionRecord] = []
      var rows: [Record] = []
      for entry in entries {
        switch entry {
        case .container(let record, _): containers.append(record)
        case .item(let row): rows.append(row)
        }
      }
      for container in containers {
        _ = library.restoreCollection(container)
      }
      if !rows.isEmpty {
        if library.needsRecoveryLocation(for: rows) {
          promptRecoveryLocation(for: rows)
        } else {
          _ = library.restoreFromTrash(rows)
        }
      }
      for entry in entries { selectedEntryIDs.remove(entry.id) }
      refresh()
    }

    private func promptRecoveryLocation(for rows: [Record]) {
      let alert = NSAlert()
      alert.messageText = String(localized: "Original location no longer exists")
      alert.informativeText = String(localized: "Choose where to restore \(rows.count == 1 ? "this item" : "these items").")
      let groups = library.catalog.groups(library.kind.primary)
      let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 240, height: 26), pullsDown: false)
      popup.addItem(withTitle: rootRecoveryLabel)
      for group in groups { popup.addItem(withTitle: group.name) }
      alert.accessoryView = popup
      alert.addButton(withTitle: String(localized: "Restore"))
      alert.addButton(withTitle: String(localized: "Cancel"))
      let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
        guard let self, response == .alertFirstButtonReturn else { return }
        let idx = popup.indexOfSelectedItem
        let dest = idx == 0 ? "" : groups[idx - 1].id
        _ = self.library.restoreFromTrash(rows, destination: dest)
        self.refresh()
      }
      if let window {
        alert.beginSheetModal(for: window, completionHandler: finish)
      } else {
        finish(alert.runModal())
      }
    }

    private func confirmPurge(_ entries: [TrashEntry<Record>]) {
      guard !entries.isEmpty else { return }
      let alert = NSAlert()
      alert.messageText = entries.count == 1
        ? String(localized: "Permanently delete “\(entries[0].title)”?")
        : String(localized: "Permanently delete \(entries.count) items?")
      alert.informativeText = String(localized: "This cannot be undone.")
      alert.addButton(withTitle: String(localized: "Delete Permanently")).hasDestructiveAction = true
      alert.addButton(withTitle: String(localized: "Cancel"))
      let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
        guard let self, response == .alertFirstButtonReturn else { return }
        self.executePurge(entries)
      }
      if let window {
        alert.beginSheetModal(for: window, completionHandler: finish)
      } else {
        finish(alert.runModal())
      }
    }

    private func executePurge(_ entries: [TrashEntry<Record>]) {
      var containers: [CollectionRecord] = []
      var rows: [Record] = []
      for entry in entries {
        switch entry {
        case .container(let record, _): containers.append(record)
        case .item(let row): rows.append(row)
        }
      }
      for container in containers { _ = library.purgeCollection(container) }
      if !rows.isEmpty { _ = library.purgeFromTrash(rows) }
      for entry in entries { selectedEntryIDs.remove(entry.id) }
      refresh()
    }

    @objc private func confirmEmptyTrash() {
      let affected = library.totalTrashAffectedCount
      let alert = NSAlert()
      alert.messageText = String(localized: "Empty Trash?")
      alert.informativeText = String(
        localized: "This will permanently remove \(affected) \(affected == 1 ? "item" : "items") from Trash. This cannot be undone."
      )
      alert.addButton(
        withTitle: String(localized: "Permanently Delete \(affected) \(affected == 1 ? "Item" : "Items")")
      ).hasDestructiveAction = true
      alert.addButton(withTitle: String(localized: "Cancel"))
      let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
        guard let self, response == .alertFirstButtonReturn else { return }
        _ = self.library.emptyTrash()
        self.selectedEntryIDs.removeAll()
        self.refresh()
      }
      if let window {
        alert.beginSheetModal(for: window, completionHandler: finish)
      } else {
        finish(alert.runModal())
      }
    }

    func refresh() {
      let entries = allEntries
      let filtered = filterEntries(entries)
      let selectedEntries = selectedEntryIDs.isEmpty ? [] : filtered.filter { selectedEntryIDs.contains($0.id) }

      headerStack.isHidden = entries.isEmpty
      countLabel.stringValue = entries.count == 1 ? String(localized: "1 item") : String(localized: "\(entries.count) items")

      if entries.isEmpty {
        scrollView.isHidden = true
        emptyStateStack.isHidden = false
        emptyTitleLabel.stringValue = String(localized: "Trash is empty")
        emptySubtitleLabel.stringValue = String(localized: "Deleted items will appear here until they are permanently removed.")
        emptySubtitleLabel.isHidden = false
        emptyClearButton.isHidden = true
      } else if filtered.isEmpty {
        scrollView.isHidden = true
        emptyStateStack.isHidden = false
        emptyTitleLabel.stringValue = String(localized: "No matching items in Trash")
        emptySubtitleLabel.isHidden = true
        emptyClearButton.isHidden = false
      } else {
        scrollView.isHidden = false
        emptyStateStack.isHidden = true
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }

        for section in groupedDays(filtered) {
          let header = makeSectionHeader(title: section.title, count: section.entries.count)
          listStack.addArrangedSubview(header)
          header.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true

          for entry in section.entries {
            let isSelected = selectedEntryIDs.contains(entry.id)
            let subtitle: String?
            let location: String?
            let isContainer: Bool
            switch entry {
            case .container(let record, let count):
              isContainer = true
              subtitle = containerSubtitle(record, count: count)
              location = nil
            case .item(let row):
              isContainer = false
              subtitle = nil
              location = library.originalLocationName(for: row)
            }
            let timeText = entry.deletedAt != .distantPast
              ? entry.deletedAt.formatted(date: .omitted, time: .shortened)
              : nil

            let rowView = TrashRowView(
              title: entry.title,
              subtitle: subtitle,
              isContainer: isContainer,
              location: location,
              timeText: timeText,
              selected: isSelected,
              selectionMode: !selectedEntryIDs.isEmpty,
              tint: library.kind.tint
            )
            rowView.onToggleSelect = { [weak self] in self?.toggleSelection(entry) }
            rowView.onActivate = { [weak self] mods in
              guard let self else { return }
              if mods.contains(.command) || mods.contains(.shift) || !self.selectedEntryIDs.isEmpty {
                self.toggleSelection(entry)
                return
              }
              if case .item(let row) = entry, let onInspectItem = self.onInspectItem {
                onInspectItem(row)
              } else {
                self.toggleSelection(entry)
              }
            }
            let targets = isSelected && selectedEntries.count > 1 ? selectedEntries : [entry]
            rowView.onRestore = { [weak self] in self?.requestRestore(targets) }
            rowView.onDelete = { [weak self] in self?.confirmPurge(targets) }

            listStack.addArrangedSubview(rowView)
            rowView.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
          }
        }
      }

      if selectedEntries.isEmpty {
        selectionBar.isHidden = true
      } else {
        selectionBar.isHidden = false
        let allSelected = selectedEntries.count >= filtered.count && !filtered.isEmpty
        selectionBar.setCountText(String(localized: "\(selectedEntries.count) selected"))

        let restoreBtn = DesktopButton("arrow.uturn.backward", label: String(localized: "Restore"), tint: library.kind.tint) { [weak self] in
          self?.requestRestore(selectedEntries)
        }
        let moreBtn = DesktopButton("ellipsis", label: String(localized: "More actions"), tint: HaruColors.textPrimary) {}
        moreBtn.run = { [weak self, weak moreBtn] in
          guard let self, let moreBtn else { return }
          moreBtn.presentActions { menu in
            menu.add(allSelected ? String(localized: "Deselect all") : String(localized: "Select all"), "checkmark.square") {
              if allSelected {
                self.selectedEntryIDs.removeAll()
              } else {
                self.selectedEntryIDs = Set(filtered.map(\.id))
              }
              self.refresh()
            }
            menu.separator()
            menu.add(String(localized: "Delete Permanently…"), "trash", destructive: true) {
              self.confirmPurge(selectedEntries)
            }
          }
        }
        selectionBar.setActionViews([restoreBtn, moreBtn])
      }
    }

    private func makeSectionHeader(title: String, count: Int) -> NSView {
      let container = DesktopSurface(HaruColors.primaryTone(opacity: 0.03))
      let row = NSStackView()
      row.orientation = .horizontal
      row.spacing = 7
      row.translatesAutoresizingMaskIntoConstraints = false
      container.addSubview(row)
      let titleLbl = NSTextField(labelWithString: title)
      titleLbl.font = .systemFont(ofSize: 12.5, weight: .semibold)
      titleLbl.textColor = HaruColors.primaryTone(opacity: 0.82)
      let countLbl = NSTextField(labelWithString: "\(count)")
      countLbl.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
      countLbl.textColor = HaruColors.textTertiary
      row.addArrangedSubview(titleLbl)
      row.addArrangedSubview(countLbl)
      NSLayoutConstraint.activate([
        row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 24),
        row.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -24),
        row.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
        row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
      ])
      return container
    }
  }

#else

  /// Shared native UIKit Trash recovery view used across Tasks, Notes, and Journal on iOS.
  final class HaruTrashView<Record: Entity>: UIView {
    private let library: Library<Record>
    private let contentInset: CGFloat
    private let onInspectItem: ((Record) -> Void)?

    private var searchQuery = ""
    private var selectedEntryIDs = Set<String>()
    private var subscription: AnyCancellable?

    private let headerStack = UIStackView()
    private let countLabel = UILabel()
    private let searchField = UISearchTextField()
    private let scrollView = UIScrollView()
    private let listStack = UIStackView()
    private let emptyLabel = UILabel()

    init(library: Library<Record>, contentInset: CGFloat = 0, onInspectItem: ((Record) -> Void)? = nil) {
      self.library = library
      self.contentInset = contentInset
      self.onInspectItem = onInspectItem
      super.init(frame: .zero)
      backgroundColor = HaruColors.surfaceBase
      setupViews()
      subscription = library.objectWillChange
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in self?.refresh() }
      refresh()
    }

    convenience init(w: Library<Record>, contentInset: CGFloat = 0, onInspectItem: ((Record) -> Void)? = nil) {
      self.init(library: w, contentInset: contentInset, onInspectItem: onInspectItem)
    }

    required init?(coder: NSCoder) { fatalError("Programmatic HaruTrashView") }

    private var allEntries: [TrashEntry<Record>] {
      var list: [TrashEntry<Record>] = library.trashedContainers.map { container in
        .container(container, itemCount: library.trashedItemCount(in: container))
      }
      list.append(contentsOf: library.standaloneTrashedItems.map { .item($0) })
      return list.sorted { $0.deletedAt > $1.deletedAt }
    }

    private func setupViews() {
      headerStack.axis = .vertical
      headerStack.spacing = 8
      headerStack.translatesAutoresizingMaskIntoConstraints = false
      addSubview(headerStack)

      let topRow = UIStackView()
      topRow.axis = .horizontal
      countLabel.font = HaruTypography.supporting
      countLabel.textColor = HaruColors.textSecondary
      let emptyBtn = UIButton(type: .system, primaryAction: UIAction(title: String(localized: "Empty Trash…")) { [weak self] _ in
        self?.confirmEmptyTrash()
      })
      topRow.addArrangedSubview(countLabel)
      topRow.addArrangedSubview(UIView())
      topRow.addArrangedSubview(emptyBtn)
      headerStack.addArrangedSubview(topRow)

      searchField.placeholder = String(localized: "Search Trash")
      searchField.addAction(UIAction { [weak self] _ in
        self?.searchQuery = self?.searchField.text ?? ""
        self?.refresh()
      }, for: .editingChanged)
      headerStack.addArrangedSubview(searchField)

      scrollView.keyboardDismissMode = .interactive
      scrollView.translatesAutoresizingMaskIntoConstraints = false
      addSubview(scrollView)

      listStack.axis = .vertical
      listStack.spacing = 4
      listStack.translatesAutoresizingMaskIntoConstraints = false
      scrollView.addSubview(listStack)

      emptyLabel.font = HaruTypography.body
      emptyLabel.textColor = HaruColors.textSecondary
      emptyLabel.textAlignment = .center
      emptyLabel.numberOfLines = 0
      emptyLabel.translatesAutoresizingMaskIntoConstraints = false
      addSubview(emptyLabel)

      NSLayoutConstraint.activate([
        headerStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
        headerStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        headerStack.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 12),

        scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
        scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
        scrollView.topAnchor.constraint(equalTo: headerStack.bottomAnchor, constant: 8),
        scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

        listStack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 16),
        listStack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -16),
        listStack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
        listStack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor, constant: -24),
        listStack.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor, constant: -32),

        emptyLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
        emptyLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
        emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
      ])
    }

    private func ownerController() -> UIViewController? {
      var responder: UIResponder? = next
      while let current = responder {
        if let vc = current as? UIViewController { return vc }
        responder = current.next
      }
      return nil
    }

    private func confirmEmptyTrash() {
      guard let vc = ownerController() else {
        _ = library.emptyTrash()
        refresh()
        return
      }
      let affected = library.totalTrashAffectedCount
      let alert = UIAlertController(
        title: String(localized: "Empty Trash?"),
        message: String(localized: "This will permanently remove \(affected) \(affected == 1 ? "item" : "items") from Trash. This cannot be undone."),
        preferredStyle: .alert
      )
      alert.addAction(UIAlertAction(title: String(localized: "Delete Permanently"), style: .destructive) { [weak self] _ in
        _ = self?.library.emptyTrash()
        self?.selectedEntryIDs.removeAll()
        self?.refresh()
      })
      alert.addAction(UIAlertAction(title: String(localized: "Cancel"), style: .cancel))
      vc.present(alert, animated: true)
    }

    private func restore(_ entry: TrashEntry<Record>) {
      switch entry {
      case .container(let record, _):
        _ = library.restoreCollection(record)
      case .item(let row):
        if library.needsRecoveryLocation(for: [row]) {
          _ = library.restoreFromTrash([row], destination: "")
        } else {
          _ = library.restoreFromTrash([row])
        }
      }
      refresh()
    }

    func refresh() {
      let entries = allEntries
      let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
      let filtered = trimmed.isEmpty ? entries : entries.filter { $0.title.localizedCaseInsensitiveContains(trimmed) }

      headerStack.isHidden = entries.isEmpty
      countLabel.text = entries.count == 1 ? String(localized: "1 item") : String(localized: "\(entries.count) items")

      if entries.isEmpty {
        scrollView.isHidden = true
        emptyLabel.isHidden = false
        emptyLabel.text = String(localized: "Trash is empty")
      } else if filtered.isEmpty {
        scrollView.isHidden = true
        emptyLabel.isHidden = false
        emptyLabel.text = String(localized: "No matching items in Trash")
      } else {
        scrollView.isHidden = false
        emptyLabel.isHidden = true
        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for entry in filtered {
          let row = UIStackView()
          row.axis = .horizontal
          row.alignment = .center
          row.spacing = 8
          let label = UILabel()
          label.text = entry.title
          label.font = HaruTypography.body
          label.textColor = HaruColors.textPrimary
          let restoreBtn = UIButton(type: .system, primaryAction: UIAction(title: String(localized: "Restore")) { [weak self] _ in
            self?.restore(entry)
          })
          restoreBtn.setContentHuggingPriority(.required, for: .horizontal)
          row.addArrangedSubview(label)
          row.addArrangedSubview(restoreBtn)
          row.heightAnchor.constraint(greaterThanOrEqualToConstant: HaruMetrics.minHitTarget).isActive = true
          listStack.addArrangedSubview(row)
        }
      }
    }
  }

#endif
